// Preserve every unaffected line and its original line number. The parser
// supplies the full extent, including continuation lines of quoted values.

///|
fn rewrite_source(
  text : String,
  span : (Int32, Int32),
  replacement : String,
) -> String {
  let lines = text.split("\n").map(s => s.to_owned()).to_array()
  let (first, last) = span
  for i in (first - 1)..<last {
    lines[i] = ""
  }
  lines[first - 1] = replacement
  lines.join("\n")
}

///|
fn SourceInputs::apply_fault(
  self : SourceInputs,
  graph : SourceBuilder,
  scenario : String,
) -> Unit raise InputError {
  let row = object(parse_input(scenario, "scenario"), "scenario")
  let scope = field_string(row, "scope", "scenario")
  let op = field_string(row, "op", "scenario")
  let file = if scope == "shell" {
    ""
  } else {
    field_string(row, "file", "scenario")
  }
  if op == "remove-file" {
    guard row.length() == 3 && (scope == "project" || scope == "file") else {
      raise InputError(
        "scenario", "remove-file requires scope project or file and a file name",
      )
    }
    if scope == "file" && self.files.get(file) is Some(Some(_)) {
      self.files[file] = None
      return
    }
    if scope == "project" {
      for i, s in self.project {
        if s.file == file {
          self.project.remove(i) |> ignore
          return
        }
      }
    }
    raise InputError("scenario/file", "file is absent")
  }
  let key = field_string(row, "key", "scenario")
  guard op == "empty" || op == "unset" else {
    raise InputError("scenario/op", "expected unset, empty or remove-file")
  }
  if scope == "shell" {
    guard row.length() == 3 && self.shell.get(key) is Some(state) else {
      raise InputError(
        "scenario", "expected only scope, op and an existing shell key",
      )
    }
    if op == "empty" {
      guard state != Empty else {
        raise InputError("scenario/key", "already empty")
      }
      self.shell[key] = Empty
    } else {
      self.shell.remove(key)
    }
    return
  }
  guard row.length() == 4 && graph.spans.get((scope, file, key)) is Some(span) else {
    raise InputError(
      "scenario", "expected only scope, op, file and an existing declaration key",
    )
  }
  let replacement = if op == "empty" { key + "=" } else { "" }
  if scope == "file" && self.files.get(file) is Some(Some(text)) {
    self.files[file] = Some(rewrite_source(text, span, replacement))
    return
  }
  for i, s in self.project {
    if scope == "project" && s.file == file {
      self.project[i] = {
        file,
        text: rewrite_source(s.text, span, replacement),
      }
      return
    }
  }
  raise InputError("scenario/file", "unknown source")
}

///|
/// Change one input in memory and resolve the full deployment again.
/// The two graphs have independent node identifiers.
pub fn YamlProject::simulate_sources(
  self : YamlProject,
  policy : String,
  target~ : String,
  inputs~ : String,
  scenario~ : String,
  rules? : RuleSet,
) -> Simulation raise InputError {
  let sources = source_inputs(inputs)
  let (base, before) = self.replay(policy, target, sources)
  sources.apply_fault(before, scenario)
  let (candidate, after) = self.replay(policy, target, sources)
  let result = self.compare_simulation(base, candidate, rules)
  let fields = object(result.document, "simulation")
  fields["kind"] = Json::string("source-simulation")
  fields["graph_before"] = before.document(target)
  fields["graph_after"] = after.document(target)
  let affected = Map([])
  if fields.get("changes") is Some(Array(changes)) {
    for change in changes {
      let row = object(change, "changes")
      affected[field_string(row, "service", "changes")] = true
    }
  }
  fields["changed_services"] = Json::array(keys(affected).map(Json::string))
  result
}
