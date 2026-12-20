///|
pub struct RuleReport {
  priv ok : Bool
  priv document : Json
}

///|
pub fn RuleReport::passed(self : RuleReport) -> Bool {
  self.ok
}

///|
pub fn RuleReport::to_json(self : RuleReport) -> Json {
  self.document
}

///|
fn nonempty(cells : Map[String, EffectiveBinding], key : String) -> Bool {
  cells.get(key) is Some({ state: Nonempty, .. })
}

///|
fn Constraint::violation(
  self : Constraint,
  cell : EffectiveBinding,
  cells : Map[String, EffectiveBinding],
) -> String? {
  match self {
    NonEmpty if cell.state != Nonempty => Some("require-nonempty")
    Absent if cell.state != Missing => Some("require-absent")
    NoLiteral if cell.literal => Some("literal-value")
    NoDefault if cell.has_default => Some("default-declared")
    NoSource(origin) if cell.origin == origin => Some("forbidden-source")
    Exclusive(other) if cell.state == Nonempty && nonempty(cells, other) =>
      Some("mutually-exclusive")
    _ => None
  }
}

///|
priv struct Obligations {
  must : Map[String, String]
  banned : Map[String, String]
  excludes : Array[(String, String, String)]
  sources : Map[String, Map[String, Bool]]
}

///|
fn Obligations::validate(
  self : Obligations,
  path : String,
) -> Unit raise InputError {
  for key in keys(self.must) {
    if self.banned.get(key) is Some(id) {
      raise InputError(
        path + "/" + key,
        "conflicting requirements: " + self.must[key] + " and " + id,
      )
    }
    if self.sources.get(key) is Some(origins) && origins.length() == 3 {
      raise InputError(path + "/" + key, "required key has no permitted source")
    }
  }
  for pair in self.excludes {
    let (left, right, id) = pair
    if self.must.contains(left) && self.must.contains(right) {
      raise InputError(
        path,
        "rule " +
        id +
        " excludes two required bindings: " +
        left +
        " and " +
        right,
      )
    }
  }
}

///|
pub fn YamlProject::check_rules(
  self : YamlProject,
  policy : String,
  rules : RuleSet,
) -> RuleReport raise InputError {
  let deployment = self.deployment(policy)
  let mut ok = deployment.findings.is_empty()
  let violations = []
  let matched = Map([])
  let mut work = 0
  for target in keys(deployment.rows) {
    let services = deployment.rows[target]
    let required = merge_requirements(
      deployment.required,
      deployment.targets[target].required,
    )
    for service in keys(services) {
      let cells = services[service]
      let obligations : Obligations = {
        must: Map([]),
        banned: Map([]),
        excludes: [],
        sources: Map([]),
      }
      for key in required.get(service).unwrap_or([]) {
        obligations.must[key] = "policy"
      }
      let names = keys(cells)
      for rule in rules.rules {
        if !applies(rule.target, target) || !applies(rule.service, service) {
          continue
        }
        let wildcard = rule.key.has_suffix("*")
        work += if wildcard { names.length() + 1 } else { 1 }
        guard work <= 2000000 else {
          raise InputError("rules", "more than 2000000 selector checks")
        }
        let candidates = if wildcard {
          names.filter(name => applies(rule.key, name))
        } else {
          [rule.key]
        }
        for key in candidates {
          matched[rule.id] = true
          if rule.condition is Some(other) && !nonempty(cells, other) {
            continue
          }
          let cell = cells.get(key).unwrap_or(absent_binding(service))
          for check in rule.checks {
            if check is Exclusive(peer) && peer == key {
              continue
            }
            if !rule.warning {
              match check {
                NonEmpty => obligations.must[key] = rule.id
                Absent => obligations.banned[key] = rule.id
                Exclusive(other) =>
                  obligations.excludes.push((key, other, rule.id))
                NoSource(source) => {
                  if !obligations.sources.contains(key) {
                    obligations.sources[key] = Map([])
                  }
                  obligations.sources[key][source] = true
                }
                _ => ()
              }
            }
            if check.violation(cell, cells) is Some(code) {
              guard violations.length() < 20000 else {
                raise InputError("rules", "over 20000 violations")
              }
              if !rule.warning {
                ok = false
              }
              violations.push(
                Json::object({
                  "rule": Json::string(rule.id),
                  "code": Json::string(code),
                  "severity": Json::string(
                    if rule.warning {
                      "warning"
                    } else {
                      "error"
                    },
                  ),
                  "target": Json::string(target),
                  "service": Json::string(service),
                  "key": Json::string(key),
                  "binding": cell.json(self),
                }),
              )
            }
          }
        }
      }
      obligations.validate("rules/" + target + "/" + service)
    }
  }
  for rule in rules.rules {
    guard matched.contains(rule.id) else {
      raise InputError(
        "rules/" + rule.id,
        "selector matches no deployed binding or service",
      )
    }
  }
  {
    ok,
    document: Json::object({
      "kind": Json::string("rule-check"),
      "version": Json::number(1.0),
      "passed": Json::boolean(ok),
      "violations": Json::array(violations),
      "findings": self.findings_json(deployment.findings),
    }),
  }
}
