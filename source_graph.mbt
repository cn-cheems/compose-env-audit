///|
priv struct SourceNode {
  scope : String
  service : String
  origin : String
  line : Int32
  key : String
  state : State
  reads : Array[Int32]
}

///|
priv struct SourceBuilder {
  nodes : Array[SourceNode]
  shell : Map[String, Int32]
  project : Map[String, Int32]
  inline : Map[(String, String), Int32]
  prior : Map[(String, String), Int32]
  spans : Map[(String, String, String), (Int32, Int32)]
}

///|
fn SourceBuilder::add(
  self : SourceBuilder,
  scope : String,
  service : String,
  origin : String,
  line : Int32,
  key : String,
  state : State,
  reads : Array[Int32],
) -> Int32 {
  let id = self.nodes.length()
  self.nodes.push({ scope, service, origin, line, key, state, reads, })
  id
}

///|
fn SourceBuilder::span(
  self : SourceBuilder,
  scope : String,
  file : String,
  key : String,
  start : Int32,
  end : Int32,
) -> Unit {
  self.spans[(scope, file, key)] = (start, end)
}

// Bind each read before installing the new declaration. Even self-references
// point backwards to an earlier declaration or an absent input.

///|
fn SourceBuilder::resolve(
  self : SourceBuilder,
  key : String,
  service~ : String = "",
) -> Int32 {
  if self.shell.get(key) is Some(i) && self.nodes[i].state != Missing {
    return i
  }
  let project = self.project.get(key)
  if project is Some(i) && self.nodes[i].state != Missing {
    return i
  }
  if service != "" {
    if self.inline.get((service, key)) is Some(i) &&
      self.nodes[i].state != Missing {
      return i
    }
    if self.prior.get((service, key)) is Some(i) {
      return i
    }
  }
  if project is Some(i) {
    return i
  }
  if self.shell.get(key) is Some(i) {
    return i
  }
  let i = self.add("shell", "", "", 0, key, Missing, [])
  self.shell[key] = i
  i
}

///|
fn SourceBuilder::project_entry(
  self : SourceBuilder,
  file : String,
  key : String,
  line : Int32,
  state : State,
  reads : Array[String],
) -> Unit {
  let deps = reads.map(name => self.resolve(name))
  self.project[key] = self.add("project", "", file, line, key, state, deps)
}

///|
/// Evaluate each declaration in its own right. Only retained declarations
/// participate in the service scope used when expanding subsequent files.
fn SourceBuilder::inline_entries(
  self : SourceBuilder,
  service : String,
  spec : Service,
) -> Map[String, State] {
  let inline = Map([])
  for a in spec.assignments {
    let deps = []
    fn read(name : String) -> State {
      let id = self.resolve(name)
      deps.push(id)
      self.nodes[id].state
    }
    let value = match a.binding {
      Inherit => read(a.key)
      Interpolate(parts) => evaluate_with_lookup(parts, read, (_, _) => ())
    }
    let id = self.add("inline", service, a.pointer, 0, a.key, value, deps)
    if a.retained {
      self.inline[(service, a.key)] = id
      inline[a.key] = value
    }
  }
  inline
}

///|
/// An inactive service never supplies container values. Trace each mandatory
/// read separately, using the same traversal as the snapshot load checks.
fn SourceBuilder::load_checks(
  self : SourceBuilder,
  service : String,
  spec : Service,
) -> Unit {
  for a in spec.assignments {
    if a.binding is Interpolate(parts) {
      let _ = evaluate_with_lookup(
        parts,
        name => {
          let id = self.resolve(name)
          let state = self.nodes[id].state
          let _ = self.add("load-check", service, a.pointer, 0, a.key, state, [
            id,
          ])
          state
        },
        (_, _) => (),
        required_only=true,
      )
    }
  }
}

///|
fn SourceBuilder::file_entry(
  self : SourceBuilder,
  service : String,
  file : EnvFile,
  key : String,
  line : Int32,
  state : State,
  reads : Array[String],
) -> Unit {
  let deps = reads.map(name => self.resolve(name, service~))
  self.prior[(service, key)] = self.add(
    "file",
    service,
    file.name,
    line,
    key,
    state,
    deps,
  )
}

///|
fn SourceBuilder::document(self : SourceBuilder, target : String) -> Json {
  let rows = []
  for id, n in self.nodes {
    let k = (n.service, n.key)
    let effective = match n.scope {
      "inline" => self.inline.get(k) == Some(id)
      "file" => !self.inline.contains(k) && self.prior.get(k) == Some(id)
      _ => false
    }
    rows.push(
      Json::object({
        "id": Json::number(id.to_double()),
        "scope": Json::string(n.scope),
        "service": Json::string(n.service),
        "origin": Json::string(n.origin),
        "line": Json::number(n.line.to_double()),
        "key": Json::string(n.key),
        "state": Json::string(state_name(n.state)),
        "effective": Json::boolean(effective),
        "reads": Json::array(n.reads.map(i => Json::number(i.to_double()))),
      }),
    )
  }
  Json::object({ "target": Json::string(target), "nodes": Json::array(rows) })
}

///|
priv struct SourceInputs {
  shell : Map[String, State]
  project : Array[ComposeSource]
  files : Map[String, String?]
}

///|
fn source_inputs(text : String) -> SourceInputs raise InputError {
  let row = object(parse_input(text, "inputs"), "inputs")
  guard row.length() == 3 &&
    row.get("shell") is Some(shell) &&
    row.get("project") is Some(Array(sources)) &&
    row.get("files") is Some(Object(files)) else {
    raise InputError(
      "inputs", "expected exactly shell (inventory), project (array) and files (object)",
    )
  }
  let shell = parse_inventory(shell, "inputs/shell")
  let project = []
  let names = Map([])
  for value in sources {
    let entry = object(value, "inputs/project")
    let file = field_string(entry, "file", "inputs/project")
    guard file.length() <= 512 &&
      file.iter().all(ch => ch >= ' ' && ch != '\u{7f}') else {
      raise InputError(
        "inputs/project/file", "expected up to 512 code units without ASCII controls",
      )
    }
    guard !names.contains(file) &&
      entry.length() == 2 &&
      entry.get("text") is Some(String(text)) else {
      raise InputError("inputs/project", "expected unique file and text string")
    }
    names[file] = true
    project.push(ComposeSource::{ file, text, })
  }
  let contents = Map([])
  for file in keys(files) {
    contents[file] = match files[file] {
      Null => None
      String(text) => Some(text)
      _ => raise InputError("inputs/files", "expected text or null")
    }
  }
  { shell, project, files: contents, }
}

///|
fn placeholder(state : State) -> String? {
  match state {
    Missing => None
    Empty => Some("")
    Nonempty => Some("present")
  }
}

///|
fn YamlProject::replay(
  self : YamlProject,
  policy : String,
  target : String,
  inputs : SourceInputs,
) -> (String, SourceBuilder) raise InputError {
  let graph : SourceBuilder = {
    nodes: [],
    shell: Map([]),
    project: Map([]),
    inline: Map([]),
    prior: Map([]),
    spans: Map([]),
  }
  let names = keys(inputs.shell)
  for key in names {
    graph.shell[key] = graph.add("shell", "", "", 0, key, inputs.shell[key], [])
  }
  let env = resolve_inputs(
    inputs.project,
    key => placeholder(inputs.shell.get(key).unwrap_or(Missing)),
    names,
    Some(graph),
  )
  let paths = self.env_file_paths(policy, target~)
  guard paths.length() == inputs.files.length() &&
    paths.iter().all(p => inputs.files.contains(p)) else {
    raise InputError(
      "inputs/files", "provide exactly the selected env_file paths (null for absent files)",
    )
  }
  let assembled = self.assemble_inputs(
    policy,
    target,
    inputs.files,
    key => placeholder(env.states.get(key).unwrap_or(Missing)),
    Some(graph),
  )
  guard graph.nodes.length() <= 20000 else {
    raise InputError("inputs", "more than 20000 source nodes")
  }
  (assembled, graph)
}

///|
/// Resolve the actual declaration reads in an explicit, offline input snapshot.
pub fn YamlProject::source_graph(
  self : YamlProject,
  policy : String,
  target~ : String,
  inputs~ : String,
) -> Json raise InputError {
  let (_, graph) = self.replay(policy, target, source_inputs(inputs))
  graph.document(target)
}
