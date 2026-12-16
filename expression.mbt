///|
#derive(Eq)
priv enum State {
  Missing
  Empty
  Nonempty
}

///|
priv enum Modifier {
  Plain
  Default(Bool)
  Required(Bool)
  Alternate(Bool)
}

///|
fn Modifier::operator(self : Modifier) -> String {
  match self {
    Plain => "direct"
    Default(false) => "-"
    Default(true) => ":-"
    Required(false) => "?"
    Required(true) => ":?"
    Alternate(false) => "+"
    Alternate(true) => ":+"
  }
}

///|
priv enum InterpolationBranch {
  HostValue
  DefaultOperand
  AlternateOperand
  AlternateSkipped
  RequiredUnavailable
}

///|
priv struct InterpolationDecision {
  name : String
  modifier : Modifier
  input : State
  branch : InterpolationBranch
  depth : Int32
}

///|
priv enum Part {
  Literal
  Variable(String, Modifier, Array[Part])
}

///|
priv struct Cursor {
  chars : Array[Char]
  mut pos : Int32
  pointer : String
}

///|
fn first_char(ch : Char) -> Bool {
  ch == '_' || (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z')
}

///|
fn name_char(ch : Char) -> Bool {
  first_char(ch) || (ch >= '0' && ch <= '9')
}

///|
fn valid_name(name : String) -> Bool {
  let chars = name.iter().to_array()
  !chars.is_empty() && first_char(chars[0]) && chars.iter().all(name_char)
}

///|
fn Cursor::peek(self : Cursor) -> Char {
  self.chars.get(self.pos).unwrap_or('\u{0000}')
}

///|
fn Cursor::name(self : Cursor) -> String {
  let out = StringBuilder()
  while name_char(self.peek()) {
    out.write_char(self.peek())
    self.pos += 1
  }
  out.to_string()
}

///|
fn Cursor::parts(self : Cursor, depth : Int32) -> Array[Part] raise InputError {
  guard depth <= 16 else {
    raise InputError(self.pointer, "interpolation nesting exceeds 16")
  }
  let parts = []
  while self.pos < self.chars.length() {
    let ch = self.peek()
    if ch == '}' && depth > 0 {
      return parts
    }
    self.pos += 1
    if ch != '$' {
      if parts.last() is Some(Literal) {
        continue
      }
      parts.push(Literal)
      continue
    }
    match self.peek() {
      '$' => {
        self.pos += 1
        parts.push(Literal)
      }
      '{' => {
        self.pos += 1
        guard first_char(self.peek()) else {
          raise InputError(
            self.pointer,
            "expected an interpolation variable name",
          )
        }
        let name = self.name()
        let (modifier, operand) = if self.peek() == '}' {
          (Plain, [])
        } else {
          let empty_is_missing = self.peek() == ':'
          if empty_is_missing {
            self.pos += 1
          }
          let modifier = match self.peek() {
            '-' => Default(empty_is_missing)
            '?' => Required(empty_is_missing)
            '+' => Alternate(empty_is_missing)
            _ =>
              raise InputError(
                self.pointer,
                "unsupported interpolation operator",
              )
          }
          self.pos += 1
          (modifier, self.parts(depth + 1))
        }
        guard self.peek() == '}' else {
          raise InputError(self.pointer, "unterminated interpolation")
        }
        self.pos += 1
        parts.push(Variable(name, modifier, operand))
      }
      ch if first_char(ch) => parts.push(Variable(self.name(), Plain, []))
      _ => parts.push(Literal)
    }
  }
  parts
}

///|
fn parse_parts(text : String, pointer : String) -> Array[Part] raise InputError {
  guard text.length() <= 16384 else {
    raise InputError(pointer, "assignment exceeds 16384 code units")
  }
  let parser = { chars: text.iter().to_array(), pos: 0, pointer, }
  parser.parts(0)
}

///|
fn absent(value : State, empty_is_missing : Bool) -> Bool {
  value == Missing || (empty_is_missing && value == Empty)
}

///|
fn evaluate(
  parts : Array[Part],
  host : Map[String, State],
  missing : (String, String) -> Unit,
) -> State {
  evaluate_with_lookup(
    parts,
    name => host.get(name).unwrap_or(Missing),
    missing,
  )
}

///|
fn evaluate_with_lookup(
  parts : Array[Part],
  lookup : (String) -> State,
  missing : (String, String) -> Unit,
  observe? : (InterpolationDecision) -> Unit,
  depth~ : Int32 = 0,
  required_only~ : Bool = false,
) -> State {
  let mut result = Empty
  for part in parts {
    let state = match part {
      Literal => Nonempty
      Variable(name, modifier, operand) => {
        // Compose substitutes nested operands before choosing the value.
        // Skipped values can still contain a fatal required reference.
        if required_only && !(modifier is Required(_)) {
          if !operand.is_empty() {
            let _ = evaluate_with_lookup(
              operand,
              lookup,
              missing,
              observe?,
              depth=depth + 1,
              required_only=true,
            )
          }
          continue
        }
        let value = lookup(name)
        let branch = match modifier {
          Plain => {
            if value == Missing {
              missing("unbound-reference", name)
            }
            HostValue
          }
          Default(empty_is_missing) =>
            if absent(value, empty_is_missing) {
              DefaultOperand
            } else {
              HostValue
            }
          Alternate(empty_is_missing) =>
            if absent(value, empty_is_missing) {
              AlternateSkipped
            } else {
              AlternateOperand
            }
          Required(empty_is_missing) =>
            if absent(value, empty_is_missing) {
              missing("required-reference", name)
              RequiredUnavailable
            } else {
              HostValue
            }
        }
        if observe is Some(record) {
          record({ name, modifier, input: value, branch, depth, })
        }
        let use_operand = branch is DefaultOperand || branch is AlternateOperand
        let nested = if operand.is_empty() {
          Empty
        } else {
          evaluate_with_lookup(
            operand,
            lookup,
            missing,
            observe?,
            depth=depth + 1,
            required_only=!use_operand,
          )
        }
        match branch {
          HostValue => value
          AlternateSkipped | RequiredUnavailable => Empty
          DefaultOperand | AlternateOperand => nested
        }
      }
    }
    if state == Nonempty {
      result = Nonempty
    }
  }
  result
}
