///|
priv struct EnvFileTrace {
  file : EnvFile
  present : Bool
}

///|
/// A binding trace with YAML source locations and evaluated interpolation choices.
pub struct YamlBindingTrace {
  binding : BindingTrace
  priv project : YamlProject
  priv files : Array[EnvFileTrace]
  priv decisions : Map[String, Array[InterpolationDecision]]
}

///|
fn InterpolationDecision::to_json(self : InterpolationDecision) -> Json {
  let branch = match self.branch {
    HostValue => "host-value"
    DefaultOperand => "default"
    AlternateOperand => "alternate"
    AlternateSkipped => "alternate-skipped"
    RequiredUnavailable => "required-unavailable"
  }
  Json::object({
    "name": Json::string(self.name),
    "operator": Json::string(self.modifier.operator()),
    "input_state": Json::string(state_name(self.input)),
    "branch": Json::string(branch),
    "depth": Json::number(self.depth.to_double()),
  })
}

///|
fn YamlProject::trace_location(self : YamlProject, pointer : String) -> Json {
  self.location(pointer).map(source_json).unwrap_or(Json::null())
}

///|
pub fn YamlBindingTrace::to_json(self : YamlBindingTrace) -> Json {
  let fields = self.binding.fields()
  fields["kind"] = Json::string("yaml-binding-trace")
  let steps = self.binding.steps
  fields["env_files"] = Json::array(
    self.files.map(entry => {
      let file = entry.file
      Json::object({
        "path": Json::string(file.name),
        "pointer": Json::string(file.pointer),
        "required": Json::boolean(file.required),
        "present": Json::boolean(entry.present),
        "location": self.project.trace_location(file.pointer),
      })
    }),
  )
  fields["steps"] = Json::array(
    steps.mapi((index, step) => {
      let row = step.fields()
      row["location"] = self.project.trace_location(step.pointer)
      row["effective"] = Json::boolean(index == steps.length() - 1)
      let references = self.decisions.get(step.pointer).unwrap_or([])
      row["interpolation"] = Json::array(
        references.map(InterpolationDecision::to_json),
      )
      Json::object(row)
    }),
  )
  fields["findings"] = self.project.findings_json(self.binding.findings)
  Json::object(fields)
}

///|
/// Explain one binding in the same ordered YAML stack used for audit.
///
/// ```mbt check
/// test "explain a YAML fallback" {
///   let project = @audit.load_compose_yaml([
///     {
///       file: "base.yaml",
///       text: "services: {app: {environment: {TOKEN: '${TOKEN:-demo}'}}}",
///     },
///   ])
///   let policy = "{\"targets\":{\"prod\":{\"host\":{},\"files\":{}}},\"required\":{}}"
///   let trace = project.explain_binding(
///     policy,
///     target="prod",
///     service="app",
///     key="TOKEN",
///   )
///   assert_eq(trace.binding.state, "nonempty")
/// }
/// ```
pub fn YamlProject::explain_binding(
  self : YamlProject,
  policy : String,
  target~ : String,
  service~ : String,
  key~ : String,
) -> YamlBindingTrace raise InputError {
  let (inventory, required) = binding_query(
    policy,
    target,
    service,
    key,
    yaml=true,
  )
  guard self.selected_services(target, inventory).contains(service) else {
    raise InputError(
      "query/service", "service is outside the target's selected services and dependencies",
    )
  }
  let spec = binding_service(self.services, service)
  let decisions : Map[String, Array[InterpolationDecision]] = Map([])
  let mut decision_count = 0
  let binding = trace_binding(
    spec,
    inventory,
    target,
    service,
    key,
    required,
    references=(
      key,
      (pointer, decision) => {
        decision_count += 1
        if decision_count <= 20000 {
          match decisions.get(pointer) {
            Some(events) => events.push(decision)
            None => decisions[pointer] = [decision]
          }
        }
      },
    ),
  ) catch {
    error => raise self.located_error(error)
  }
  guard decision_count <= 20000 else {
    raise InputError(
      "query/key", "trace exceeds the 20000 interpolation decision limit",
    )
  }
  let files = spec.files.map(file => {
    file,
    present: inventory.files.get(file.name) is Some(Some(_)),
  })
  { project: self, binding, files, decisions, }
}
