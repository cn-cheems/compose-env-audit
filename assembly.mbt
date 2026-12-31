///|
fn YamlProject::assembly_services(
  self : YamlProject,
  targets : Map[String, Target],
  target : String,
) -> Map[String, Service] raise InputError {
  check_label(target, "target")
  guard targets.get(target) is Some(spec) else {
    raise InputError(
      "policy/targets/" + target,
      "target is absent from the policy",
    )
  }
  let names = self.selected_services(target, spec)
  let selected = Map([])
  for name in names {
    if deployed(self.services, name) is Some(service) {
      selected[name] = service
    }
  }
  selected
}

///|
/// Return the declared env-file paths used by the selected target.
pub fn YamlProject::env_file_paths(
  self : YamlProject,
  policy : String,
  target~ : String,
) -> Array[String] raise InputError {
  let (targets, _) = parse_policy(policy, yaml=true)
  let services = self.assembly_services(targets, target)
  let paths : Map[String, Bool] = Map([])
  for _, service in services {
    for file in service.files {
      paths[file.name] = true
    }
  }
  keys(paths)
}

///|
fn service_scope(
  spec : Service,
  capture : (String) -> State,
) -> Map[String, State] {
  let effective : Map[String, Assignment] = Map([])
  for assignment in spec.assignments {
    if assignment.retained {
      effective[assignment.key] = assignment
    }
  }
  let inline = Map([])
  for key in keys(effective) {
    let assignment = effective[key]
    let state = match assignment.binding {
      Inherit => capture(assignment.key)
      Interpolate(parts) => evaluate_with_lookup(parts, capture, (_, _) => ())
    }
    inline[key] = state
  }
  inline
}

///|
fn YamlProject::file_fragment(
  self : YamlProject,
  file : EnvFile,
  input : String,
  scope : (String) -> State,
  previous : Map[String, State],
  trace : SourceBuilder?,
  service : String,
) -> Map[String, State] raise InputError {
  try {
    if file.raw {
      let raw = read_raw(input, (key, line, state) => {
        if trace is Some(t) {
          t.file_entry(service, file, key, line, state, [])
          t.span("file", file.name, key, line, line)
        }
      })
      parse_inventory(raw, file.name)
    } else {
      match trace {
        None => read_default_env(input, scope, previous)
        Some(t) =>
          read_default_env(
            input,
            scope,
            previous,
            record=(key, line, state, reads) => {
              t.file_entry(service, file, key, line, state, reads)
            },
            span=(key, start, end) => t.span("file", file.name, key, start, end),
          )
      }
    }
  } catch {
    InputError(location, reason) => {
      let declared = self
        .location(file.pointer)
        .map(loc => loc.label())
        .unwrap_or(file.pointer)
      raise InputError(
        declared,
        "env file " + file.name + " at " + location + ": " + reason,
      )
    }
  }
}

///|
/// Assemble a complete redacted inventory for one target. A file entry of
/// `None` records an observed absence. The callback supplies project variables.
///
/// ```mbt check
/// test "assemble the selected target" {
///   let project = @audit.load_compose_yaml([
///     { file: "base.yaml", text: "services: {app: {environment: [TOKEN]}}", },
///   ])
///   let policy = "{\"targets\":{\"prod\":{\"host\":{},\"files\":{}}},\"required\":{\"app\":[\"TOKEN\"]}}"
///   let updated = project.assemble_policy(policy, target="prod", files=Map([]), lookup=_ => {
///     Some("example")
///   })
///   assert_true(project.check(updated).passed())
/// }
/// ```
pub fn YamlProject::assemble_policy(
  self : YamlProject,
  policy : String,
  target~ : String,
  files~ : Map[String, String?],
  lookup~ : (String) -> String?,
) -> String raise InputError {
  self.assemble_inputs(policy, target, files, lookup, None)
}

///|
fn YamlProject::assemble_inputs(
  self : YamlProject,
  policy : String,
  target : String,
  files : Map[String, String?],
  lookup : (String) -> String?,
  trace : SourceBuilder?,
) -> String raise InputError {
  let root = object(parse_input(policy, "policy"), "policy")
  let (targets, _) = parse_policy_object(root, yaml=true)
  let services = self.assembly_services(targets, target)
  let plan = build_inventory_plan(
    self.services,
    self.locations,
    selected=services,
  ) catch {
    error => raise self.located_error(error)
  }
  let host : Map[String, State] = Map([])
  fn capture(name : String) -> State {
    if host.get(name) is Some(state) {
      return state
    }
    let state = match lookup(name) {
      None => Missing
      Some(value) if value.is_empty() => Empty
      Some(_) => Nonempty
    }
    host[name] = state
    state
  }
  for name in plan.names {
    let _ = capture(name)
  }
  let results : Map[String, Json] = Map([])
  let origins : Map[String, String] = Map([])
  if trace is Some(t) {
    for name in keys(self.services) {
      if !services.contains(name) {
        t.load_checks(name, self.services[name])
      }
    }
  }
  let mut replay_units = 0
  for service in keys(services) {
    let spec = services[service]
    if spec.files.is_empty() && trace is None {
      continue
    }
    let inline = match trace {
      Some(t) => t.inline_entries(service, spec)
      None => service_scope(spec, capture)
    }
    let scope = name => {
      match capture(name) {
        Missing => inline.get(name).unwrap_or(Missing)
        state => state
      }
    }
    let previous : Map[String, State] = Map([])
    for file in spec.files {
      guard files.get(file.name) is Some(content) else {
        raise self.located_error(
          InputError(file.pointer, "env file input is missing for " + file.name),
        )
      }
      let inventory = match content {
        None => Json::null()
        Some(content) => {
          if trace is Some(_) {
            replay_units += content.length()
            guard replay_units <= 4194304 else {
              raise InputError(
                "inputs/files", "expanded service files exceed 4194304 code units",
              )
            }
          }
          let fragment = self.file_fragment(
            file, content, scope, previous, trace, service,
          )
          for key, state in fragment {
            previous[key] = state
          }
          states_json(fragment)
        }
      }
      if results.get(file.name) is Some(existing) {
        guard existing == inventory else {
          raise self.located_error(
            InputError(
              file.pointer,
              "env file " +
              file.name +
              " resolves differently across declarations (previous service " +
              origins[file.name] +
              ", current service " +
              service +
              ")",
            ),
          )
        }
      } else {
        results[file.name] = inventory
        origins[file.name] = service
      }
    }
  }
  let available : Map[String, State] = Map([])
  for name, state in host {
    if state != Missing {
      available[name] = state
    }
  }
  let rows = object(root["targets"], "policy/targets")
  let row = object(rows[target], "policy/targets/" + target)
  row["host"] = states_json(available)
  row["files"] = Json::object(results)
  let output = Json::object(root).stringify()
  guard output.length() <= JsonLimit else {
    raise InputError("policy", "updated policy exceeds 1048576 code units")
  }
  output
}
