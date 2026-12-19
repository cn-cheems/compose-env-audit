///|
priv enum Constraint {
  NonEmpty
  Absent
  NoLiteral
  NoDefault
  NoSource(String)
  Exclusive(String)
}

///|
priv struct DeploymentRule {
  id : String
  target : String
  service : String
  key : String
  condition : String?
  warning : Bool
  checks : Array[Constraint]
}

///|
/// A validated set of rules that can be reused with different snapshots.
pub struct RuleSet {
  priv rules : Array[DeploymentRule]
}

///|
fn field_string(
  row : Map[String, Json],
  name : String,
  path : String,
  otherwise? : String,
) -> String raise InputError {
  match row.get(name) {
    Some(String(value)) if !value.is_empty() => value
    None if otherwise is Some(value) => value
    _ => raise InputError(path + "/" + name, "expected nonempty string")
  }
}

///|
fn selector(
  pattern : String,
  path : String,
  variable~ : Bool = false,
) -> Unit raise InputError {
  if pattern == "*" {
    return
  }
  let label = pattern.strip_suffix("*").unwrap_or(pattern[:]).to_owned()
  if variable {
    guard valid_name(label) else {
      raise InputError(path, "expected variable name with optional trailing *")
    }
  } else {
    check_label(label, path)
  }
}

///|
fn applies(pattern : String, name : String) -> Bool {
  match pattern.strip_suffix("*") {
    Some(prefix) => name.has_prefix(prefix)
    None => pattern == name
  }
}

///|
pub fn parse_rules(text : String) -> RuleSet raise InputError {
  let root = object(parse_input(text, "rules"), "rules")
  guard root.length() == 1 &&
    root.get("rules") is Some(Array(items)) &&
    items.length() > 0 &&
    items.length() <= 256 else {
    raise InputError("rules", "expected only rules with 1 to 256 entries")
  }
  let rules = []
  let ids = Map([])
  for i, item in items {
    let path = "rules/" + i.to_string()
    let row = object(item, path)
    let id = field_string(row, "id", path)
    check_label(id, path + "/id")
    guard !ids.contains(id) else { raise InputError(path, "duplicate rule id") }
    ids[id] = true
    let target = field_string(row, "target", path, otherwise="*")
    let service = field_string(row, "service", path, otherwise="*")
    let key = field_string(row, "key", path)
    selector(target, path + "/target")
    selector(service, path + "/service")
    selector(key, path + "/key", variable=true)
    let severity = field_string(row, "severity", path, otherwise="error")
    guard severity == "error" || severity == "warning" else {
      raise InputError(path, "expected error or warning")
    }
    let checks : Array[Constraint] = []
    let mut condition = None
    for name in keys(row) {
      match (name, row[name]) {
        ("id" | "target" | "service" | "key" | "severity", _) => ()
        ("if_nonempty", String(other)) if valid_name(other) =>
          condition = Some(other)
        ("require", String("nonempty")) => checks.push(NonEmpty)
        ("require", String("absent")) => checks.push(Absent)
        ("forbid_literal", True) => checks.push(NoLiteral)
        ("forbid_default", True) => checks.push(NoDefault)
        ("forbid_literal" | "forbid_default", False) => ()
        ("forbid_source", String(source)) if ["environment", "host", "env-file"].contains(
            source,
          ) => checks.push(NoSource(source))
        ("conflicts_with", String(other)) if valid_name(other) && other != key =>
          checks.push(Exclusive(other))
        _ =>
          raise InputError(
            path + "/" + name,
            "unknown field or invalid constraint",
          )
      }
    }
    guard !checks.is_empty() else {
      raise InputError(path, "rule needs at least one constraint")
    }
    rules.push({
      id,
      target,
      service,
      key,
      condition,
      warning: severity == "warning",
      checks,
    })
  }
  { rules, }
}
