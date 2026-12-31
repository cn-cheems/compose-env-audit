///|
/// A snapshot contains availability only, never the original values.
struct ProjectEnvironment {
  states : Map[String, State]
  history : Map[String, Array[EnvDeclaration]]
  shell : Map[String, State]
}

///|
priv struct EnvDeclaration {
  file : String
  line : Int32
  state : State
  reads : Array[String]
}

///|
fn availability(value : String?) -> State {
  match value {
    None => Missing
    Some("") => Empty
    Some(_) => Nonempty
  }
}

///|
fn state_label(state : State) -> String {
  match state {
    Missing => "unset"
    Empty => "empty"
    Nonempty => "nonempty"
  }
}

///|
/// Resolve explicitly ordered project dotenv sources with shell precedence.
/// Use names for shell-only variables that the caller wants included.
pub fn resolve_project_env(
  sources : Array[ComposeSource],
  lookup~ : (String) -> String?,
  names~ : Array[String] = [],
) -> ProjectEnvironment raise InputError {
  resolve_inputs(sources, lookup, names, None)
}

///|
fn resolve_inputs(
  sources : Array[ComposeSource],
  lookup : (String) -> String?,
  names : Array[String],
  trace : SourceBuilder?,
) -> ProjectEnvironment raise InputError {
  guard sources.length() <= 32 && names.length() <= 4096 else {
    raise InputError(
      "project", "expected at most 32 files and 4096 requested names",
    )
  }
  let shell : Map[String, State] = Map([])
  fn capture(key : String) -> State {
    if shell.get(key) is Some(value) {
      return value
    }
    let state = availability(lookup(key))
    shell[key] = state
    state
  }
  for name in names {
    guard valid_key(name) else {
      raise InputError("project", "invalid requested name")
    }
    let _ = capture(name)
  }
  let history : Map[String, Array[EnvDeclaration]] = Map([])
  let states = Map([])
  let mut units = 0
  for source in sources {
    units += source.text.length()
    guard !source.file.is_empty() && units <= 4194304 else {
      raise InputError(
        "project", "expected named files totaling at most 4194304 code units",
      )
    }
    let fragment = read_default_env(
      source.text,
      capture,
      states,
      service=false,
      span=(key, start, end) => {
        if trace is Some(t) {
          t.span("project", source.file, key, start, end)
        }
      },
      record=(key, line, state, reads) => {
        let _ = capture(key)
        if !history.contains(key) {
          history[key] = []
        }
        history[key].push({ file: source.file, line, state, reads, })
        if trace is Some(t) {
          t.project_entry(source.file, key, line, state, reads)
        }
      },
    ) catch {
      InputError(path, msg) => raise InputError(source.file + "/" + path, msg)
    }
    for key, state in fragment {
      states[key] = state
    }
  }
  guard shell.length() <= 4096 else {
    raise InputError("project", "more than 4096 project variables")
  }
  for key, state in shell {
    if state != Missing {
      states[key] = state
    }
    if states.get(key) == Some(Missing) {
      states.remove(key)
    }
  }
  let _ = checked_inventory(states_json(states), "project")
  { states, history, shell, }
}

///|
pub fn ProjectEnvironment::inventory(self : ProjectEnvironment) -> Json {
  states_json(self.states)
}

///|
/// Assemble with the same shell snapshot and fall back to the supplied lookup
/// for names first encountered in service files.
pub fn ProjectEnvironment::assemble(
  self : ProjectEnvironment,
  project : YamlProject,
  policy : String,
  target~ : String,
  files~ : Map[String, String?],
  lookup~ : (String) -> String?,
) -> String raise InputError {
  project.assemble_policy(policy, target~, files~, lookup=name => {
    if !self.shell.contains(name) {
      return lookup(name)
    }
    match self.states.get(name) {
      Some(Nonempty) => Some("present")
      Some(Empty) => Some("")
      _ => None
    }
  })
}

///|
pub fn ProjectEnvironment::to_json(self : ProjectEnvironment) -> Json {
  let entries = Map([])
  for name in keys(self.shell) {
    let rows = self.history.get(name).unwrap_or([])
    let external = self.shell[name]
    let declarations = rows.mapi((i, row) => {
      Json::object({
        "file": Json::string(row.file),
        "line": Json::number(row.line.to_double()),
        "state": Json::string(state_label(row.state)),
        "reads": Json::array(row.reads.map(Json::string)),
        "shadowed": Json::boolean(external != Missing || i + 1 < rows.length()),
      })
    })
    entries[name] = Json::object({
      "shell": Json::string(state_label(external)),
      "declarations": Json::array(declarations),
    })
  }
  Json::object({
    "inventory": self.inventory(),
    "sources": Json::object(entries),
  })
}
