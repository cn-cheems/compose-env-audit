///|
/// Position in the original text, before any indentation was adjusted.
priv struct Mark {
  line : Int32
  col : Int32
}

///|
priv struct YamlNode {
  mark : Mark
  shape : YamlShape
  directive : MergeDirective
}

///|
#derive(Eq)
priv enum MergeDirective {
  MergeNormally
  ResetValue
  ReplaceValue
}

///|
#derive(Eq)
priv enum ComposePosition {
  Document
  Services
  Service
  Environment
  EnvironmentKey
  EnvFile
  Extends
  Profiles
  Dependencies
  Dependency
  // Audited content that directives cannot address individually.
  Detail
  // Fields outside the audit. Tags there have no effect on the report.
  Unaudited
}

///|
fn ComposePosition::field(
  self : ComposePosition,
  key : String,
) -> ComposePosition {
  match (self, key) {
    (Document, "services") => Services
    (Services, _) => Service
    (Service, "environment") => Environment
    (Service, "env_file") => EnvFile
    (Service, "extends") => Extends
    (Service, "profiles") => Profiles
    (Service, "depends_on") => Dependencies
    (Environment, _) => EnvironmentKey
    (Dependencies, _) => Dependency
    (Document | Service, "<<") => Detail
    (Document | Service | Unaudited, _) => Unaudited
    _ => Detail
  }
}

///|
fn ComposePosition::accepts_directive(self : ComposePosition) -> Bool {
  !(self is (Document | Detail))
}

///|
priv enum YamlShape {
  // The flag marks plain text whose type is still to be resolved.
  Scalar(String, Bool)
  Sequence(Array[YamlNode])
  Mapping(Map[String, YamlField])
}

///|
priv struct YamlField {
  mark : Mark
  node : YamlNode
}

///|
priv struct YamlEvents {
  events : Array[(@yaml.Event, Mark)]
  indents : Map[Int32, Int32]
  mut documents : Int32
  mut depth : Int32
  mut rejection : String?
}

///|
impl @yaml.MarkedEventReceiver for YamlEvents with fn on_event(
  self,
  event,
  mark,
) {
  let reason = match event {
    StreamStart | StreamEnd | DocumentEnd => return
    DocumentStart => {
      self.documents += 1
      if self.documents == 1 {
        return
      }
      Some("expected a single YAML document")
    }
    Alias(_) => None
    MappingStart(..) | SequenceStart(..) => {
      self.depth += 1
      if self.depth > 48 {
        Some("YAML nesting exceeds 48 levels")
      } else {
        None
      }
    }
    MappingEnd | SequenceEnd => {
      self.depth -= 1
      None
    }
    Scalar(..) => None
  }
  let reason = if self.events.length() >= 131072 {
    Some("YAML exceeds the 131072 event limit")
  } else {
    reason
  }
  if reason is Some(reason) {
    self.rejection = Some(reason)
    raise @yaml.YamlError(mark~, info=reason)
  }
  let shift = self.indents.get(mark.line).unwrap_or(0)
  self.events.push((event, { line: mark.line, col: mark.col - shift, }))
}

///|
priv struct YamlCursor {
  file : String
  lines : Array[StringView]
  events : Array[(@yaml.Event, Mark)]
  mut index : Int32
  anchors : Map[Int32, YamlNode]
  budget : ExpansionBudget
  mut replacing : Bool
}

///|
fn yaml_location(file : String, mark : Mark) -> SourceLocation {
  // The parser's lexer starts each line at column zero.
  { file, line: mark.line, column: mark.col + 1, }
}

///|
fn SourceLocation::label(self : SourceLocation) -> String {
  self.file + ":" + self.line.to_string() + ":" + self.column.to_string()
}

///|
fn YamlCursor::next(self : YamlCursor) -> (@yaml.Event, Mark) raise InputError {
  guard self.events.get(self.index) is Some(event) else {
    raise InputError(self.file, "unexpected end of YAML document")
  }
  self.index += 1
  event
}

///|
let core_schema : String = "tag:yaml.org,2002:"

///|
/// Apply an explicit core tag and block chomping before resolving the value.
fn YamlCursor::scalar(
  self : YamlCursor,
  value : String,
  style : @yaml.TScalarStyle,
  tag : @yaml.Tag?,
  mark : Mark,
) -> YamlShape raise InputError {
  // The parser keeps the line break of an empty block scalar at the end of the
  // document. YAML clips it unless the header asks to keep trailing lines.
  let value = if style is (Literal | Folded) &&
    value == "\n" &&
    !self.keeps_line_breaks(mark) {
    ""
  } else {
    value
  }
  guard tag is Some({ handle, suffix, }) && handle == core_schema else {
    return Scalar(value, style is Plain)
  }
  let null = value is ("" | "null" | "Null" | "NULL" | "~")
  match suffix {
    "str" => return Scalar(value, false)
    "null" if null => return Scalar("", true)
    "int" | "float" | "bool" if !null => return Scalar(value, true)
    _ =>
      raise InputError(
        yaml_location(self.file, mark).label(),
        "the value does not match its YAML tag",
      )
  }
}

///|
fn YamlCursor::keeps_line_breaks(self : YamlCursor, mark : Mark) -> Bool {
  guard self.lines.get(mark.line - 1) is Some(line) else { return false }
  // At most an indentation digit and a chomping sign follow the indicator.
  line.iter().drop(mark.col).take(3).any(ch => ch == '+')
}

///|
fn YamlCursor::node(
  self : YamlCursor,
  position : ComposePosition,
) -> YamlNode raise InputError {
  let (event, mark) = self.next()
  if event is Alias(id~) {
    let path = yaml_location(self.file, mark).label()
    guard self.anchors.get(id) is Some(value) else {
      raise InputError(path, "recursive or unknown YAML alias")
    }
    self.budget.visit(value, path, 0)
    return value
  }
  let tag = match event {
    Scalar(tag~, ..) | SequenceStart(tag~, ..) | MappingStart(tag~, ..) => tag
    _ => None
  }
  let directive = match tag {
    None => MergeNormally
    Some({ handle: "!", suffix: "reset", }) if position.accepts_directive() =>
      ResetValue
    Some({ handle: "!", suffix: "override", }) if position.accepts_directive() =>
      ReplaceValue
    Some({ handle, .. }) if handle == core_schema || position == Unaudited =>
      MergeNormally
    Some(_) =>
      raise InputError(
        yaml_location(self.file, mark).label(),
        "unsupported YAML tag at this position",
      )
  }
  let nested = self.replacing
  if directive != MergeNormally {
    guard !nested else {
      raise InputError(
        yaml_location(self.file, mark).label(),
        "Compose ignores directives inside an !override value",
      )
    }
    self.replacing = directive == ReplaceValue
  }
  let shape = match event {
    Scalar(value~, style~, tag~, ..) => self.scalar(value, style, tag, mark)
    SequenceStart(..) => {
      let items = []
      let inner = if position == Unaudited { Unaudited } else { Detail }
      while !(self.events.get(self.index) is Some((SequenceEnd, _))) {
        items.push(self.node(inner))
      }
      self.index += 1
      Sequence(items)
    }
    MappingStart(..) => {
      let fields = Map([])
      while !(self.events.get(self.index) is Some((MappingEnd, _))) {
        let (event, key_mark) = self.next()
        let location = yaml_location(self.file, key_mark).label()
        guard event is Scalar(value=key, tag~, id=0, style~) else {
          raise InputError(location, "expected a scalar mapping key")
        }
        guard tag is None else {
          raise InputError(location, "unsupported YAML tag on a mapping key")
        }
        guard !fields.contains(key) else {
          raise InputError(location, "duplicate YAML key")
        }
        if key == "<<" && !(style is Plain) {
          raise InputError(location, "quoted merge keys are unsupported")
        }
        fields[key] = { mark: key_mark, node: self.node(position.field(key)), }
      }
      self.index += 1
      if fields.get("<<") is Some(merge) {
        fields.remove("<<")
        let path = yaml_location(self.file, merge.mark).label()
        let inputs = match merge.node.shape {
          Sequence(items) => items
          _ => [merge.node]
        }
        for input in inputs {
          guard input.shape is Mapping(defaults) else {
            raise InputError(path, "expected mapping in YAML merge")
          }
          for key, value in defaults {
            if !fields.contains(key) {
              fields[key] = value
            }
          }
        }
      }
      Mapping(fields)
    }
    _ =>
      raise InputError(
        yaml_location(self.file, mark).label(),
        "expected a YAML node",
      )
  }
  self.replacing = nested
  let result : YamlNode = { mark, shape, directive, }
  match event {
    Scalar(id~, ..) | MappingStart(id~, ..) | SequenceStart(id~, ..) if id != 0 =>
      self.anchors[id] = result
    _ => ()
  }
  result
}

///|
/// Collect parser events. The parser requires the lines of a flow collection to
/// be indented past the surrounding block. Compose does not, and a closing
/// bracket is commonly aligned with its key. Indentation is insignificant inside
/// flow collections, so move only the reported line and parse again.
fn collect_events(
  source : ComposeSource,
  text : String,
) -> Array[(@yaml.Event, Mark)] raise InputError {
  let indents : Map[Int32, Int32] = Map([])
  let mut lines : Array[String] = []
  let mut text = text
  let mut work = 0
  while true {
    let collected : YamlEvents = {
      events: [],
      indents,
      documents: 0,
      depth: 0,
      rejection: None,
    }
    work += text.length()
    @yaml.Parser(text[:], lenient_quoted_scalar_indentation=true).load(
      collected, true,
    ) catch {
      @yaml.YamlError(mark~, info~) => {
        let flow_layout = info == "invalid indentation" &&
          collected.rejection is None &&
          !indents.contains(mark.line)
        if flow_layout && work <= 16777216 {
          if lines.is_empty() {
            lines = text.split("\n").map(line => line.to_owned()).to_array()
          }
          let mut width = 1
          for event in collected.events {
            width = width.max(event.1.col + 1)
          }
          indents[mark.line] = width
          lines[mark.line - 1] = " ".repeat(width) + lines[mark.line - 1]
          text = lines.join("\n")
          continue
        }
        let shift = indents.get(mark.line).unwrap_or(0)
        raise InputError(
          yaml_location(source.file, { line: mark.line, col: mark.col - shift, }).label(),
          collected.rejection.unwrap_or(
            if flow_layout {
              "indent the lines of this flow collection past its key"
            } else {
              "invalid YAML syntax"
            },
          ),
        )
      }
    }
    return collected.events
  }
  []
}

///|
fn read_compose_yaml(source : ComposeSource) -> YamlNode raise InputError {
  guard !source.file.is_empty() && source.text.length() <= 1048576 else {
    raise InputError(
      source.file,
      "expected a named YAML file of at most 1048576 code units",
    )
  }
  let text = source.text
    .strip_prefix("\u{feff}")
    .unwrap_or(source.text[:])
    .to_owned()
  let events = collect_events(source, text)
  if events.is_empty() {
    // An empty or comment-only override contributes no declarations.
    return {
      mark: { line: 1, col: 0, },
      shape: Mapping(Map([])),
      directive: MergeNormally,
    }
  }
  let cursor : YamlCursor = {
    file: source.file,
    lines: text.split("\n").to_array(),
    events,
    index: 0,
    anchors: Map([]),
    budget: new_budget(),
    replacing: false,
  }
  let root = cursor.node(Document)
  new_budget().visit(root, source.file, 0, allow_tags=true)
  root
}

///|
fn yaml_object(
  node : YamlNode,
  file : String,
) -> Map[String, YamlField] raise InputError {
  guard node.shape is Mapping(fields) else {
    raise InputError(
      yaml_location(file, node.mark).label(),
      "expected a YAML mapping",
    )
  }
  fields
}

///|
fn YamlNode::binding_json(
  self : YamlNode,
  file : String,
) -> Json raise InputError {
  match self.shape {
    Scalar(value, true) =>
      // Compose resolves only the YAML core spellings. Other case
      // combinations remain literal strings, including in file paths.
      match value {
        "" | "null" | "Null" | "NULL" | "~" => Json::null()
        "true" | "True" | "TRUE" => Json::boolean(true)
        "false" | "False" | "FALSE" => Json::boolean(false)
        _ => plain_binding_json(value, file, self.mark)
      }
    Scalar(value, _) => Json::string(value)
    Sequence(items) => Json::array(items.map(item => item.binding_json(file)))
    Mapping(fields) => {
      let values = Map([])
      for key, field in fields {
        values[key] = field.node.binding_json(file)
      }
      Json::object(values)
    }
  }
}

///|
/// Whether the shape is an unset field, as in a key with nothing after it.
fn YamlNode::is_null(self : YamlNode) -> Bool {
  self.shape is Scalar("" | "null" | "Null" | "NULL" | "~", true)
}

///|
/// Read one or two digits. Return the number and the next position.
fn short_number(chars : Array[Char], start : Int32) -> (Int32, Int32)? {
  let mut value = 0
  let mut index = start
  while index < start + 2 &&
        chars.get(index) is Some(ch) &&
        ch >= '0' &&
        ch <= '9' {
    value = value * 10 + (ch.to_int() - '0'.to_int())
    index += 1
  }
  if index == start {
    None
  } else {
    Some((value, index))
  }
}

///|
/// Recognize the timestamps that Compose decodes from plain scalars and then
/// refuses as environment values: a calendar date, optionally followed by a
/// time. A `T` separator requires a zone, a space excludes one.
fn is_yaml_date(text : String) -> Bool {
  let chars = text.iter().to_array()
  guard chars.length() >= 8 &&
    chars.length() <= 64 &&
    chars[:4].iter().all(ch => ch >= '0' && ch <= '9') &&
    chars[4] == '-' &&
    short_number(chars, 5) is Some((month, dash)) &&
    chars.get(dash) == Some('-') &&
    short_number(chars, dash + 1) is Some((day, index)) else {
    return false
  }
  let mut year = 0
  for ch in chars[:4] {
    year = year * 10 + (ch.to_int() - '0'.to_int())
  }
  let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
  let days = match month {
    2 => if leap { 29 } else { 28 }
    4 | 6 | 9 | 11 => 30
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
    _ => return false
  }
  guard day >= 1 && day <= days else { return false }
  guard chars.get(index) is Some(separator) else { return true }
  guard (separator == 'T' || separator == 't' || separator == ' ') &&
    short_number(chars, index + 1) is Some((hour, colon)) &&
    chars.get(colon) == Some(':') &&
    short_number(chars, colon + 1) is Some((minute, second_colon)) &&
    chars.get(second_colon) == Some(':') &&
    short_number(chars, second_colon + 1) is Some((second, tail)) &&
    hour < 24 &&
    minute < 60 &&
    second < 60 else {
    return false
  }
  let mut end = tail
  if chars.get(end) == Some('.') {
    end += 1
    let digits = end
    while chars.get(end) is Some(ch) && ch >= '0' && ch <= '9' {
      end += 1
    }
    guard end > digits else { return false }
  }
  if separator == ' ' {
    return end == chars.length()
  }
  match chars[end:] {
    ['Z'] => true
    ['+' | '-', '0'..<='9', '0'..<='9', ':', '0'..<='9', '0'..<='9'] => true
    _ => false
  }
}

///|
fn plain_binding_json(
  value : String,
  file : String,
  mark : Mark,
) -> Json raise InputError {
  if is_yaml_date(value) {
    raise InputError(
      yaml_location(file, mark).label(),
      "Compose rejects unquoted dates, quote the value",
    )
  }
  // Reuse the parser's number resolution for the audited scalar types. File
  // paths must remain strings, while numeric environment values are available.
  if value.iter().next() is Some(first) &&
    (
      (first >= '0' && first <= '9') ||
      first == '+' ||
      first == '-' ||
      first == '.'
    ) {
    let parsed = @yaml.Yaml::load_from_string(value[:]) catch { _ => [] }
    match parsed[:] {
      [Integer(number)] => return Json::number(number.to_double())
      [Real(number, ..)] if number.is_finite() => return Json::number(number)
      [Real(_, ..)] =>
        raise InputError(
          yaml_location(file, mark).label(),
          "non-finite YAML numbers are outside the audit profile",
        )
      _ => ()
    }
  }
  Json::string(value)
}
