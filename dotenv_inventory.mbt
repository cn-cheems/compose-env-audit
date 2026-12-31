///|
priv struct DotenvCursor {
  chars : Array[Char]
  mut index : Int32
  mut line : Int32
}

///|
fn DotenvCursor::peek(self : DotenvCursor) -> Char {
  self.chars.get(self.index).unwrap_or('\u{0000}')
}

///|
fn DotenvCursor::advance(self : DotenvCursor) -> Char {
  let ch = self.peek()
  self.index += 1
  if ch == '\n' {
    self.line += 1
  }
  ch
}

///|
fn DotenvCursor::skip_spaces(self : DotenvCursor) -> Unit {
  while self.peek() == ' ' || self.peek() == '\t' {
    let _ = self.advance()
  }
}

///|
fn DotenvCursor::rest_of_line(self : DotenvCursor) -> String {
  let line = StringBuilder()
  while self.index < self.chars.length() && self.peek() != '\n' {
    line.write_char(self.advance())
  }
  line.to_string()
}

///|
fn DotenvCursor::name(self : DotenvCursor) -> String {
  let key = StringBuilder()
  while name_char(self.peek()) || self.peek() is ('.' | '-' | '[' | ']') {
    key.write_char(self.advance())
  }
  key.to_string()
}

///|
fn DotenvCursor::quoted(
  self : DotenvCursor,
  quote : Char,
  location : String,
) -> String raise InputError {
  let value = StringBuilder()
  let _ = self.advance()
  while self.index < self.chars.length() {
    let ch = self.advance()
    if ch == quote {
      self.skip_spaces()
      guard self.index == self.chars.length() ||
        self.peek() == '\n' ||
        self.peek() == '#' else {
        raise InputError(
          location, "expected end of line or comment after quoted value",
        )
      }
      if self.peek() == '#' {
        let _ = self.rest_of_line()
      }
      return value.to_string()
    }
    if ch != '\\' || self.index == self.chars.length() {
      value.write_char(ch)
      continue
    }
    let next = self.advance()
    if next == quote {
      value.write_char(next)
    } else if quote == '"' && next == '$' {
      value.write_string("$$")
    } else if quote == '"' && next == '\\' {
      value.write_char('\\')
    } else {
      // Escape decoding of non-dollar characters cannot change availability.
      value.write_char('\\')
      value.write_char(next)
    }
  }
  raise InputError(location, "unterminated quoted value")
}

///|
fn DotenvCursor::value(
  self : DotenvCursor,
  location : String,
  lookup : (String) -> State,
) -> State raise InputError {
  self.skip_spaces()
  let quote = self.peek()
  if quote == '\'' {
    return if self.quoted(quote, location).is_empty() {
      Empty
    } else {
      Nonempty
    }
  }
  let expression = if quote == '"' {
    self.quoted(quote, location)
  } else {
    let line = self.rest_of_line()
    let value = match line.split_once(" #") {
      Some((head, _)) => head
      None => line[:]
    }
    value.trim_end(chars=" \t").to_owned()
  }
  let mut required_missing = None
  let state = evaluate_with_lookup(parse_parts(expression, location), lookup, (
    code,
    name,
  ) => {
    if code == "required-reference" && required_missing is None {
      required_missing = Some(name)
    }
  })
  if required_missing is Some(name) {
    raise InputError(
      location,
      "required interpolation variable unavailable: " + name,
    )
  }
  state
}

///|
/// Inventory a default-format service env file using redacted lookup states.
/// The external scope has precedence over earlier assignments in the env files.
///
/// ```mbt check
/// test "inventory default env file" {
///   let inventory = @audit.inventory_from_env_file("KEY=${TOKEN:-}\n")
///   assert_eq(inventory.stringify(), "{\"KEY\":\"empty\"}")
/// }
/// ```
pub fn inventory_from_env_file(
  text : String,
  scope~ : String = "{}",
  previous~ : String = "{}",
) -> Json raise InputError {
  let external = parse_inventory(parse_input(scope, "scope"), "scope")
  let prior = parse_inventory(
    parse_input(previous, "previous"),
    "previous",
    allow_unset=true,
  )
  checked_inventory(
    states_json(
      read_default_env(
        text,
        name => external.get(name).unwrap_or(Missing),
        prior,
      ),
    ),
    "env-file",
  )
}

///|
fn read_default_env(
  text : String,
  scope : (String) -> State,
  prior : Map[String, State],
  record? : (String, Int32, State, Array[String]) -> Unit,
  span? : (String, Int32, Int32) -> Unit,
  service~ : Bool = true,
) -> Map[String, State] raise InputError {
  guard text.length() <= 1048576 else {
    raise InputError("env-file", "document exceeds 1048576 code units")
  }
  let source = text.replace_all(old="\r\n", new="\n")
  guard !source.contains("\u{0000}") && !source.contains("\r") else {
    raise InputError(
      "env-file", "NUL and bare carriage returns are unsupported",
    )
  }
  let bindings : Map[String, State] = Map([])
  let source = source.strip_prefix("\u{feff}").unwrap_or(source[:])
  let cursor : DotenvCursor = {
    chars: source.iter().to_array(),
    index: 0,
    line: 1,
  }
  while cursor.index < cursor.chars.length() {
    cursor.skip_spaces()
    if cursor.peek() == '#' {
      let _ = cursor.rest_of_line()
    }
    if cursor.peek() == '\n' {
      let _ = cursor.advance()
      continue
    }
    if cursor.index == cursor.chars.length() {
      break
    }
    let line = cursor.line
    let location = "env-file/line/" + line.to_string()
    let mut key = cursor.name()
    if key == "export" && (cursor.peek() == ' ' || cursor.peek() == '\t') {
      cursor.skip_spaces()
      key = cursor.name()
    }
    guard !key.is_empty() else {
      raise InputError(location, "expected an environment variable name")
    }
    cursor.skip_spaces()
    let reads = []
    let lookup = name => {
      if record is Some(_) {
        reads.push(name)
      }
      match scope(name) {
        Missing =>
          bindings.get(name).unwrap_or(prior.get(name).unwrap_or(Missing))
        state => state
      }
    }
    let state = match cursor.peek() {
      '=' | ':' => {
        let _ = cursor.advance()
        cursor.value(location, lookup)
      }
      '\u{0000}' if service && cursor.index == cursor.chars.length() =>
        raise InputError(
          location, "end the file with a line break so Compose inherits the last name",
        )
      '\n' | '\u{0000}' => lookup(key)
      _ =>
        raise InputError(
          location, "expected an assignment delimiter or end of line",
        )
    }
    if record is Some(save) {
      save(key, line, state, reads)
    }
    if span is Some(note) {
      note(key, line, cursor.line)
    }
    bindings[key] = state
  }
  bindings
}

///|
fn states_json(bindings : Map[String, State]) -> Json {
  let inventory : Map[String, Json] = Map([])
  for name in keys(bindings) {
    inventory[name] = Json::string(
      match bindings[name] {
        Missing => "unset"
        Empty => "empty"
        Nonempty => "nonempty"
      },
    )
  }
  Json::object(inventory)
}
