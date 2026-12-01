///|
fn resolve_bindings(
  spec : Service,
  inventory : Target,
  target : String,
  service : String,
  findings : Array[Finding],
  observe~ : (String, State, String, String, String) -> Unit = (_, _, _, _, _) => {
    ()
  },
) -> (Map[String, State], Map[String, String]) raise InputError {
  let state : Map[String, State] = Map([])
  let origins : Map[String, String] = Map([])
  for file in spec.files {
    guard inventory.files.get(file.name) is Some(entry) else {
      raise InputError(
        file.pointer,
        "missing env-file inventory for target " + target,
      )
    }
    guard entry is Some(file_inventory) else {
      if file.required {
        findings.push({
          target,
          service,
          key: "",
          source_key: file.name,
          pointer: file.pointer,
          code: "missing-required-env-file",
        })
      }
      continue
    }
    for key, value in file_inventory {
      state[key] = value
      origins[key] = file.pointer
      observe(key, value, file.pointer, "env-file", file.name)
    }
  }
  for assignment in spec.assignments {
    let { key, pointer, binding, } = assignment
    let seen : Map[(String, String), Bool] = Map([])
    let value = match binding {
      Inherit => inventory.host.get(key).unwrap_or(Missing)
      Interpolate(parts) =>
        evaluate(parts, inventory.host, (code, source_key) => {
          let identity = (code, source_key)
          if !seen.contains(identity) {
            seen[identity] = true
            findings.push({ target, service, key, source_key, pointer, code, })
          }
        })
    }
    state[key] = value
    origins[key] = pointer
    match binding {
      Inherit => observe(key, value, pointer, "host", key)
      Interpolate(_) => observe(key, value, pointer, "environment", "")
    }
  }
  (state, origins)
}

///|
fn required_finding(
  target : String,
  service : String,
  key : String,
  pointer : String,
  state : State,
) -> Finding? {
  let code = match state {
    Nonempty => return None
    Empty => "empty-container-binding"
    Missing => "missing-container-binding"
  }
  Some({ target, service, key, pointer, source_key: "", code, })
}

///|
/// A declaration affecting one key, recorded in increasing precedence.
/// The source name is an env-file path, a host key, or empty for inline values.
pub struct BindingStep {
  pointer : String
  origin : String
  source : String
  state : String
}

///|
pub struct BindingTrace {
  target : String
  service : String
  key : String
  state : String
  required : Bool
  priv steps : Array[BindingStep]
  priv findings : Array[Finding]
}

///|
pub fn BindingTrace::steps(self : BindingTrace) -> Array[BindingStep] {
  self.steps.copy()
}

///|
pub fn BindingTrace::findings(self : BindingTrace) -> Array[Finding] {
  self.findings.copy()
}

///|
pub fn BindingTrace::to_json(self : BindingTrace) -> Json {
  Json::object({
    "version": Json::number(1.0),
    "target": Json::string(self.target),
    "service": Json::string(self.service),
    "key": Json::string(self.key),
    "state": Json::string(self.state),
    "required": Json::boolean(self.required),
    "steps": Json::array(
      self.steps.map(step => {
        Json::object({
          "pointer": Json::string(step.pointer),
          "origin": Json::string(step.origin),
          "source": Json::string(step.source),
          "state": Json::string(step.state),
        })
      }),
    ),
    "findings": Json::array(self.findings.map(finding_json)),
  })
}

///|
fn state_name(state : State) -> String {
  match state {
    Missing => "missing"
    Empty => "empty"
    Nonempty => "nonempty"
  }
}

///|
/// Trace one container key using the same precedence as the audit.
///
/// ```mbt check
/// test "trace an inherited variable" {
///   let compose = "{\"services\":{\"api\":{\"environment\":[\"TOKEN\"]}}}"
///   let policy = "{\"targets\":{\"prod\":{\"host\":{\"TOKEN\":\"nonempty\"},\"files\":{}}},\"required\":{}}"
///   let trace = @audit.explain_binding(
///     compose,
///     policy,
///     target="prod",
///     service="api",
///     key="TOKEN",
///   )
///   assert_eq(trace.steps()[0].origin, "host")
/// }
/// ```
pub fn explain_binding(
  compose : String,
  policy : String,
  target~ : String,
  service~ : String,
  key~ : String,
) -> BindingTrace raise InputError {
  check_label(target, "query/target")
  check_label(service, "query/service")
  guard valid_name(key) else {
    raise InputError("query/key", "invalid variable name")
  }
  let (targets, shared_required) = parse_policy(policy)
  guard targets.get(target) is Some(inventory) else {
    raise InputError("query/target", "target is absent from the policy")
  }
  if inventory.services is Some(selected) {
    guard selected.contains(service) else {
      raise InputError(
        "query/service", "service is outside the target's selected services",
      )
    }
  }
  let services = parse_services(compose, "compose")
  guard services.get(service) is Some(spec) else {
    raise InputError(
      "query/service", "service is absent from the Compose document",
    )
  }
  let required = shared_required.get(service).unwrap_or([]).contains(key) ||
    inventory.required.get(service).unwrap_or([]).contains(key)
  let steps = []
  let findings = []
  let (state, origins) = resolve_bindings(
    spec,
    inventory,
    target,
    service,
    findings,
    observe=(name, value, pointer, origin, source) => {
      if name == key {
        steps.push({ pointer, origin, source, state: state_name(value), })
      }
    },
  )
  let state = state.get(key).unwrap_or(Missing)
  if required {
    let pointer = origins
      .get(key)
      .unwrap_or("/services/" + service + "/environment")
    if required_finding(target, service, key, pointer, state) is Some(finding) {
      findings.push(finding)
    }
  }
  {
    target,
    service,
    key,
    state: state_name(state),
    required,
    steps,
    findings: findings.filter(f => {
      f.key == key || f.code == "missing-required-env-file"
    }),
  }
}
