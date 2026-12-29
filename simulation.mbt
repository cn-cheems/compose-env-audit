///|
/// Compare a hypothetical effective inventory against an immutable policy.
pub struct Simulation {
  delta : Report
  priv ok : Bool
  priv document : Json
}

///|
pub fn Simulation::passed(self : Simulation) -> Bool {
  self.ok
}

///|
pub fn Simulation::to_json(self : Simulation) -> Json {
  self.document
}

///|
/// Apply changes to a newly parsed policy only. Fail atomically for unknown
/// names, duplicate writes and no-op requests rather than inventing inputs.
fn fault_policy(policy : String, scenario : String) -> String raise InputError {
  let root = object(parse_input(policy, "policy"), "policy")
  let targets = object(root["targets"], "targets")
  guard parse_input(scenario, "scenario") is Array(items) &&
    items.length() > 0 &&
    items.length() <= 256 else {
    raise InputError("scenario", "expected 1 to 256 fault operations")
  }
  let touched = Map([])
  for i, item in items {
    let path = "scenario/" + i.to_string()
    let row = object(item, path)
    let target = field_string(row, "target", path)
    let operation = field_string(row, "op", path)
    guard targets.get(target) is Some(Object(entry)) else {
      raise InputError(path + "/target", "unknown deployment target")
    }
    guard row.length() == 3 else {
      raise InputError(path, "expected target, op and exactly one input name")
    }
    let file = operation == "remove-file"
    let field = if file { "files" } else { "host" }
    let name = field_string(row, if file { "file" } else { "name" }, path)
    guard !touched.contains((target, field, name)) else {
      raise InputError(path, "duplicate fault on the same input")
    }
    touched[(target, field, name)] = true
    let values = object(entry[field], path)
    guard values.get(name) is Some(value) && value != Json::null() else {
      raise InputError(path, "input is unknown or already absent")
    }
    match operation {
      "unset" => values.remove(name)
      "empty" => {
        guard value != Json::string("empty") else {
          raise InputError(path, "variable already empty")
        }
        values[name] = Json::string("empty")
      }
      "remove-file" => values[name] = Json::null()
      _ =>
        raise InputError(path + "/op", "expected unset, empty or remove-file")
    }
  }
  Json::object(root).stringify()
}

///|
fn compare_bindings(
  project : YamlProject,
  before : Deployment,
  after : Deployment,
) -> Array[Json] raise InputError {
  let changes = []
  for target in keys(before.rows) {
    for service in keys(before.rows[target]) {
      let left = before.rows[target][service]
      let right = after.rows[target][service]
      let names = Map([])
      for key, _ in left {
        names[key] = true
      }
      for key, _ in right {
        names[key] = true
      }
      for key in keys(names) {
        let old = left.get(key).unwrap_or(absent_binding(service))
        let current = right.get(key).unwrap_or(absent_binding(service))
        let dimensions = old.differences(current)
        if dimensions.is_empty() {
          continue
        }
        guard changes.length() < 20000 else {
          raise InputError("simulation", "over 20000 changed bindings")
        }
        changes.push(
          Json::object({
            "target": Json::string(target),
            "service": Json::string(service),
            "key": Json::string(key),
            "dimensions": Json::array(dimensions.map(Json::string)),
            "before": old.json(project),
            "after": current.json(project),
          }),
        )
      }
    }
  }
  changes
}

///|
/// Run a batch of simultaneous faults on an effective inventory. This does
/// not read the host or reconstruct dotenv files from availability metadata.
pub fn YamlProject::simulate(
  self : YamlProject,
  policy : String,
  scenario : String,
  rules? : RuleSet,
) -> Simulation raise InputError {
  self.compare_simulation(policy, fault_policy(policy, scenario), rules)
}

///|
fn YamlProject::compare_simulation(
  self : YamlProject,
  policy : String,
  candidate : String,
  rules : RuleSet?,
) -> Simulation raise InputError {
  let before = self.deployment(policy)
  let after = self.deployment(candidate)
  let delta = compare_snapshots(before.findings, after.findings)
  let fields : Map[String, Json] = {
    "kind": Json::string("fault-simulation"),
    "version": Json::number(1.0),
    "changes": Json::array(compare_bindings(self, before, after)),
    "introduced": self.findings_json(delta.introduced()),
    "persisting": self.findings_json(delta.persisting()),
    "resolved": self.findings_json(delta.resolved()),
  }
  let ok = match rules {
    Some(set) => {
      let original = self.check_rules(policy, set)
      let result = self.check_rules(candidate, set)
      fields["rules_before"] = original.to_json()
      fields["rules_after"] = result.to_json()
      result.passed()
    }
    None => delta.passed()
  }
  fields["passed"] = Json::boolean(ok)
  { ok, document: Json::object(fields), delta, }
}
