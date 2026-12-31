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
  references? : (String, (String, InterpolationDecision) -> Unit),
  required_only~ : Bool = false,
) -> (Map[String, State], Map[String, String]) raise InputError {
  let state : Map[String, State] = Map([])
  let origins : Map[String, String] = Map([])
  for file in spec.files {
    if required_only {
      break
    }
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
    let { key, pointer, binding, retained, } = assignment
    let seen : Map[(String, String), Bool] = Map([])
    let value = match binding {
      Inherit => inventory.host.get(key).unwrap_or(Missing)
      Interpolate(parts) => {
        let missing = (code : String, source_key : String) => {
          let identity = (code, source_key)
          if !seen.contains(identity) {
            seen[identity] = true
            findings.push({ target, service, key, source_key, pointer, code, })
          }
        }
        if required_only {
          evaluate_with_lookup(
            parts,
            name => inventory.host.get(name).unwrap_or(Missing),
            missing,
            required_only=true,
          )
        } else if retained &&
          references is Some((trace_key, record)) &&
          trace_key == key {
          evaluate_with_lookup(
            parts,
            name => inventory.host.get(name).unwrap_or(Missing),
            missing,
            observe=decision => record(pointer, decision),
          )
        } else {
          evaluate(parts, inventory.host, missing)
        }
      }
    }
    guard retained && !required_only else { continue }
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
fn BindingStep::fields(self : BindingStep) -> Map[String, Json] {
  {
    "pointer": Json::string(self.pointer),
    "origin": Json::string(self.origin),
    "source": Json::string(self.source),
    "state": Json::string(self.state),
  }
}

///|
fn BindingTrace::fields(self : BindingTrace) -> Map[String, Json] {
  {
    "version": Json::number(1.0),
    "target": Json::string(self.target),
    "service": Json::string(self.service),
    "key": Json::string(self.key),
    "state": Json::string(self.state),
    "required": Json::boolean(self.required),
  }
}

///|
pub fn BindingTrace::to_json(self : BindingTrace) -> Json {
  let fields = self.fields()
  fields["steps"] = Json::array(
    self.steps.map(step => Json::object(step.fields())),
  )
  fields["findings"] = Json::array(self.findings.map(finding_json))
  Json::object(fields)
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
fn binding_query(
  policy : String,
  target : String,
  service : String,
  key : String,
  yaml~ : Bool = false,
) -> (Target, Bool) raise InputError {
  check_label(target, "query/target")
  check_label(service, "query/service")
  guard valid_key(key) else {
    raise InputError("query/key", "invalid variable name")
  }
  let (targets, shared_required) = parse_policy(policy, yaml~)
  guard targets.get(target) is Some(inventory) else {
    raise InputError("query/target", "target is absent from the policy")
  }
  if !yaml && inventory.services is Some(selected) {
    guard selected.contains(service) else {
      raise InputError(
        "query/service", "service is outside the target's selected services",
      )
    }
  }
  let required = shared_required.get(service).unwrap_or([]).contains(key) ||
    inventory.required.get(service).unwrap_or([]).contains(key)
  (inventory, required)
}

///|
fn binding_service(
  services : Map[String, Service],
  service : String,
) -> Service raise InputError {
  guard deployed(services, service) is Some(spec) else {
    raise InputError(
      "query/service", "service is absent from the Compose document",
    )
  }
  spec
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
  let (inventory, required) = binding_query(policy, target, service, key)
  let spec = binding_service(parse_services(compose, "compose"), service)
  trace_binding(spec, inventory, target, service, key, required)
}

///|
fn trace_binding(
  spec : Service,
  inventory : Target,
  target : String,
  service : String,
  key : String,
  required : Bool,
  references? : (String, (String, InterpolationDecision) -> Unit),
) -> BindingTrace raise InputError {
  let steps = []
  let findings = []
  let (state, origins) = resolve_bindings(
    spec,
    inventory,
    target,
    service,
    findings,
    references?,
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
