///|
/// Facts about the winning declaration. No scalar text is stored.
priv struct EffectiveBinding {
  state : State
  origin : String
  sources : Array[String]
  pointer : String
  fallback : Bool
  literal : Bool
  has_default : Bool
}

///|
fn absent_binding(service : String) -> EffectiveBinding {
  {
    state: Missing,
    origin: "absent",
    sources: [],
    pointer: "/services/" + service + "/environment",
    fallback: false,
    literal: false,
    has_default: false,
  }
}

///|
fn EffectiveBinding::json(
  self : EffectiveBinding,
  project : YamlProject,
) -> Json {
  Json::object({
    "state": Json::string(state_name(self.state)),
    "origin": Json::string(self.origin),
    "sources": Json::array(self.sources.map(Json::string)),
    "pointer": Json::string(self.pointer),
    "location": project
    .location(self.pointer)
    .map(source_json)
    .unwrap_or(Json::null()),
    "used_default": Json::boolean(self.fallback),
    "literal": Json::boolean(self.literal),
    "has_default": Json::boolean(self.has_default),
  })
}

///|
priv struct ExpressionFacts {
  mut literal : Bool
  mut has_default : Bool
  mut fallback : Bool
  names : Map[String, Bool]
}

///|
/// Walk the selected value path. Error text is never part of a value.
fn ExpressionFacts::scan(
  self : ExpressionFacts,
  parts : Array[Part],
  host : Map[String, State],
  active : Bool,
) -> Unit {
  for part in parts {
    match part {
      Literal => if active { self.literal = true }
      Variable(name, modifier, operand) => {
        if active {
          self.names[name] = true
        }
        let state = host.get(name).unwrap_or(Missing)
        match modifier {
          Default(blank) => {
            self.has_default = true
            let take = active && absent(state, blank)
            if take {
              self.fallback = true
            }
            self.scan(operand, host, take)
          }
          Alternate(blank) =>
            self.scan(operand, host, active && !absent(state, blank))
          _ => ()
        }
      }
    }
  }
}

///|
priv struct Deployment {
  targets : Map[String, Target]
  required : Map[String, Array[String]]
  rows : Map[String, Map[String, Map[String, EffectiveBinding]]]
  findings : Array[Finding]
}

///|
fn YamlProject::deployment(
  self : YamlProject,
  policy : String,
) -> Deployment raise InputError {
  let (targets, required) = parse_policy(policy, yaml=true)
  let findings = self.check_targets(targets, required)
  let rows = Map([])
  let mut total = 0
  for target in keys(targets) {
    let spec = targets[target]
    let services = Map([])
    for service in self.selected_services(target, spec) {
      guard deployed(self.services, service) is Some(model) else { continue }
      let cells : Map[String, EffectiveBinding] = Map([])
      let _ = resolve_bindings(model, spec, target, service, [], observe=(
        key,
        state,
        pointer,
        origin,
        source,
      ) => {
        cells[key] = {
          state,
          pointer,
          origin,
          sources: if source == "" {
            []
          } else {
            [source]
          },
          fallback: false,
          literal: false,
          has_default: false,
        }
      })
      for entry in model.assignments {
        if entry.retained &&
          entry.binding is Interpolate(parts) &&
          cells.get(entry.key) is Some(cell) &&
          cell.pointer == entry.pointer {
          let facts : ExpressionFacts = {
            literal: false,
            has_default: false,
            fallback: false,
            names: Map([]),
          }
          facts.scan(parts, spec.host, true)
          cells[entry.key] = {
            ..cell,
            sources: keys(facts.names),
            fallback: facts.fallback,
            literal: facts.literal,
            has_default: facts.has_default,
          }
        }
      }
      for
        key in required.get(service).unwrap_or([]) +
        spec.required.get(service).unwrap_or([]) {
        if !cells.contains(key) {
          cells[key] = absent_binding(service)
        }
      }
      total += cells.length() + 1
      guard total <= 100000 else {
        raise InputError(
          "deployment", "more than 100000 service and binding entries",
        )
      }
      services[service] = cells
    }
    rows[target] = services
  }
  { targets, required, rows, findings, }
}
