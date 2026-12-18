///|
/// YAML text with a source label for diagnostics. Labels are not read from disk.
pub(all) struct ComposeSource {
  file : String
  text : String
}

///|
/// One-based location in a Compose source file.
pub struct SourceLocation {
  file : String
  line : Int32
  column : Int32
}

///|
pub struct YamlProject {
  priv services : Map[String, Service]
  priv selections : Map[String, ServiceSelection]
  priv locations : Map[String, SourceLocation]
}

///|
fn source_json(location : SourceLocation) -> Json {
  Json::object({
    "file": Json::string(location.file),
    "line": Json::number(location.line.to_double()),
    "column": Json::number(location.column.to_double()),
  })
}

///|
pub fn YamlProject::location(
  self : YamlProject,
  pointer : String,
) -> SourceLocation? {
  self.locations.get(pointer)
}

///|
fn YamlProject::located_error(
  self : YamlProject,
  error : InputError,
  fallback? : SourceLocation,
) -> InputError {
  let InputError(pointer, reason) = error
  let location = match self.locations.get(pointer) {
    Some(location) => Some(location)
    None => fallback
  }
  InputError(location.map(loc => loc.label()).unwrap_or(pointer), reason)
}

///|
fn YamlProject::append_service(
  self : YamlProject,
  file : String,
  layer : Int32,
  name : String,
  service : YamlField,
  depth : Int32,
) -> Unit raise InputError {
  let location = yaml_location(file, service.mark)
  check_label(name, location.label())
  let fields = yaml_object(service.node, file)
  self.add_selection(file, name, fields)
  let service_path = "/services/" + name
  let layer_path = "/layers/" +
    layer.to_string() +
    service_path +
    (if depth == 1 { "" } else { "/extends/" + (depth - 1).to_string() })
  self.locations[service_path + "/environment"] = location
  let effective = match self.services.get(name) {
    Some(value) => value
    None => {
      let value = { files: [], assignments: [], }
      self.services[name] = value
      value
    }
  }
  if fields.get("environment") is Some(field) {
    let path = layer_path + "/environment"
    let fallback = yaml_location(file, field.mark)
    self.locations[path] = fallback
    if field.node.directive != MergeNormally {
      for binding in effective.assignments {
        binding.retained = false
      }
    }
    if field.node.directive != ResetValue {
      let value = self.environment_values(file, path, field.node, effective)
      let bindings = parse_assignments(value, path) catch {
        error => raise self.located_error(error, fallback~)
      }
      effective.assignments.append(bindings)
    }
  }
  if fields.get("env_file") is Some(field) {
    let path = layer_path + "/env_file"
    let fallback = yaml_location(file, field.mark)
    self.locations[path] = fallback
    if field.node.directive != MergeNormally {
      effective.files.clear()
    }
    if field.node.directive == ResetValue {
      return
    }
    let rows = match field.node.shape {
      Scalar(_, _) => [(field.node, path)]
      Sequence(items) =>
        items.mapi((i, item) => (item, path + "/" + i.to_string()))
      Mapping(_) =>
        raise InputError(fallback.label(), "expected an env-file path or list")
    }
    for row in rows {
      let (node, pointer) = row
      let location = yaml_location(file, node.mark)
      self.locations[pointer] = location
      let entry = parse_env_file(node.binding_json(file), pointer) catch {
        error => raise self.located_error(error, fallback=location)
      }
      effective.files.push(entry)
    }
  }
}

///|
fn YamlProject::environment_values(
  self : YamlProject,
  file : String,
  path : String,
  node : YamlNode,
  effective : Service,
) -> Json raise InputError {
  match node.shape {
    Mapping(bindings) => {
      let changed : Map[String, Bool] = Map([])
      let values = Map([])
      for key in keys(bindings) {
        let binding = bindings[key]
        let location = yaml_location(file, binding.mark)
        self.locations[path + "/" + pointer_key(key)] = location
        if binding.node.directive != MergeNormally {
          guard valid_name(key) else {
            raise InputError(location.label(), "invalid variable name")
          }
          changed[key] = true
        }
        if binding.node.directive != ResetValue {
          values[key] = binding.node.binding_json(file)
        }
      }
      if !changed.is_empty() {
        for earlier in effective.assignments {
          if changed.contains(earlier.key) {
            earlier.retained = false
          }
        }
      }
      Json::object(values)
    }
    Sequence(bindings) => {
      for i, binding in bindings {
        self.locations[path + "/" + i.to_string()] = yaml_location(
          file,
          binding.mark,
        )
      }
      node.binding_json(file)
    }
    Scalar(_, _) => node.binding_json(file)
  }
}

///|
/// Load a base file and ordered override files for service-level environment
/// auditing. Retain earlier declarations for per-file interpolation and trace.
///
/// ```mbt check
/// test "load a Compose YAML service" {
///   let project = @audit.load_compose_yaml([
///     {
///       file: "compose.yaml",
///       text: "services: {web: {environment: {PORT: '8080'}}}",
///     },
///   ])
///   assert_eq(
///     project.location("/layers/0/services/web/environment/PORT").unwrap().line,
///     1,
///   )
/// }
/// ```
pub fn load_compose_yaml(
  sources : Array[ComposeSource],
) -> YamlProject raise InputError {
  load_compose_bundle(sources, libraries=[])
}

///|
/// Resolve extends against explicit source labels, without filesystem access.
pub fn load_compose_bundle(
  sources : Array[ComposeSource],
  libraries~ : Array[ComposeSource],
) -> YamlProject raise InputError {
  guard libraries.length() <= 32 else {
    raise InputError("compose", "too many libraries")
  }
  guard sources.length() >= 1 && sources.length() <= 8 else {
    raise InputError(
      "compose", "expected a base YAML file and at most seven overrides",
    )
  }
  let project : YamlProject = {
    services: Map([]),
    selections: Map([]),
    locations: Map([]),
  }
  let seen : Map[String, Bool] = Map([])
  let mut units = 0
  let inheritance : Inheritance = { documents: Map([]), budget: new_budget(), }
  for layer, source in sources + libraries {
    guard !seen.contains(source.file) else {
      raise InputError(
        source.file,
        "duplicate source label in the Compose stack",
      )
    }
    seen[source.file] = true
    let root = yaml_object(read_compose_yaml(source), source.file)
    units += source.text.length()
    guard units <= 4194304 else {
      raise InputError(source.file, "Compose stack exceeds 4194304 code units")
    }
    if root.get("include") is Some(field) {
      raise InputError(
        yaml_location(source.file, field.mark).label(),
        "include is outside the YAML audit profile",
      )
    }
    if root.get("services") is Some(field) {
      let services = yaml_object(field.node, source.file)
      inheritance.documents[source.file] = services
    } else if layer == 0 {
      raise InputError(
        source.file,
        "the base Compose document must declare services",
      )
    }
  }
  for layer, source in sources {
    if inheritance.documents.get(source.file) is Some(services) {
      for name in keys(services) {
        inheritance.append(project, source.file, layer, name, services[name], [
          (source.file, name),
        ])
      }
    }
  }
  project.validate_dependency_conditions()
  project
}

///|
/// Evaluate a YAML stack against a deployment policy.
pub fn YamlProject::check(
  self : YamlProject,
  policy : String,
) -> SnapshotReport raise InputError {
  let (targets, required) = parse_policy(policy, yaml=true)
  let findings = self.check_targets(targets, required)
  { findings, }
}

///|
fn YamlProject::check_targets(
  self : YamlProject,
  targets : Map[String, Target],
  required : Map[String, Array[String]],
) -> Array[Finding] raise InputError {
  check_snapshot(self.services, targets, required, select=(target, spec) => {
    self.selected_services(target, spec)
  }) catch {
    error => raise self.located_error(error)
  }
}

///|
/// Compare ordered YAML stacks with their respective deployment policies.
pub fn audit_yaml_transition(
  before : YamlProject,
  after : YamlProject,
  before_policy~ : String,
  after_policy~ : String,
) -> Report raise InputError {
  compare_snapshots(
    before.check(before_policy).findings,
    after.check(after_policy).findings,
  )
}

///|
/// Add source locations and declaration history from this revision to findings.
/// Use the baseline project for resolved findings and the candidate for others.
pub fn YamlProject::findings_json(
  self : YamlProject,
  findings : Array[Finding],
) -> Json {
  let histories : Map[String, Map[String, Array[SourceLocation]]] = Map([])
  for service, spec in self.services {
    let by_key : Map[String, Array[SourceLocation]] = Map([])
    for binding in spec.assignments {
      if self.location(binding.pointer) is Some(location) {
        match by_key.get(binding.key) {
          Some(history) => history.push(location)
          None => by_key[binding.key] = [location]
        }
      }
    }
    histories[service] = by_key
  }
  Json::array(
    findings.map(finding => {
      let row = finding_fields(finding)
      row["location"] = self
        .location(finding.pointer)
        .map(source_json)
        .unwrap_or(Json::null())
      let declarations = histories
        .get(finding.service)
        .bind(keys => keys.get(finding.key))
        .unwrap_or([])
      row["declarations"] = Json::array(declarations.map(source_json))
      Json::object(row)
    }),
  )
}
