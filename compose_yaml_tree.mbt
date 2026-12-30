///|
priv struct YamlNode {
  mark : @yaml.Marker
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
  Other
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
    (Environment, _) => EnvironmentKey
    _ => Other
  }
}

///|
priv enum YamlShape {
  Scalar(String, @yaml.TScalarStyle)
  Sequence(Array[YamlNode])
  Mapping(Map[String, YamlField])
}

///|
priv struct YamlField {
  mark : @yaml.Marker
  node : YamlNode
}

///|
priv struct YamlEvents {
  events : Array[(@yaml.Event, @yaml.Marker)]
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
  self.events.push((event, mark))
}

///|
priv struct YamlCursor {
  file : String
  events : Array[(@yaml.Event, @yaml.Marker)]
  mut index : Int32
  anchors : Map[Int32, YamlNode]
  budget : ExpansionBudget
}

///|
fn yaml_location(file : String, mark : @yaml.Marker) -> SourceLocation {
  // The parser's lexer starts each line at column zero.
  { file, line: mark.line, column: mark.col + 1, }
}

///|
fn SourceLocation::label(self : SourceLocation) -> String {
  self.file + ":" + self.line.to_string() + ":" + self.column.to_string()
}

///|
fn YamlCursor::next(
  self : YamlCursor,
) -> (@yaml.Event, @yaml.Marker) raise InputError {
  guard self.events.get(self.index) is Some(event) else {
    raise InputError(self.file, "unexpected end of YAML document")
  }
  self.index += 1
  event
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
    Some(tag) if tag.handle == "!" &&
      (
        position == Environment ||
        position == EnvironmentKey ||
        position == EnvFile
      ) =>
      match tag.suffix {
        "reset" => ResetValue
        "override" => ReplaceValue
        _ =>
          raise InputError(
            yaml_location(self.file, mark).label(),
            "unsupported YAML tag",
          )
      }
    Some(_) =>
      raise InputError(
        yaml_location(self.file, mark).label(),
        "unsupported YAML tag at this position",
      )
  }
  let shape = match event {
    Scalar(value~, style~, ..) => Scalar(value, style)
    SequenceStart(..) => {
      let items = []
      while !(self.events.get(self.index) is Some((SequenceEnd, _))) {
        items.push(self.node(Other))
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
  let result : YamlNode = { mark, shape, directive, }
  match event {
    Scalar(id~, ..) | MappingStart(id~, ..) | SequenceStart(id~, ..) if id != 0 =>
      self.anchors[id] = result
    _ => ()
  }
  result
}

///|
fn read_compose_yaml(source : ComposeSource) -> YamlNode raise InputError {
  guard !source.file.is_empty() && source.text.length() <= 1048576 else {
    raise InputError(
      source.file,
      "expected a named YAML file of at most 1048576 code units",
    )
  }
  let collected : YamlEvents = {
    events: [],
    documents: 0,
    depth: 0,
    rejection: None,
  }
  @yaml.Parser(source.text[:]).load(collected, true) catch {
    @yaml.YamlError(mark~, ..) =>
      raise InputError(
        yaml_location(source.file, mark).label(),
        collected.rejection.unwrap_or("invalid YAML syntax"),
      )
  }
  let cursor : YamlCursor = {
    file: source.file,
    events: collected.events,
    index: 0,
    anchors: Map([]),
    budget: new_budget(),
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
    Scalar(value, Plain) =>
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
fn plain_binding_json(
  value : String,
  file : String,
  mark : @yaml.Marker,
) -> Json raise InputError {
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
