///|
priv struct ServiceSelection {
  profiles : Map[String, Bool]
  dependencies : Map[String, ServiceDependency]
}

///|
priv struct ServiceDependency {
  required : Bool?
  has_condition : Bool
  location : SourceLocation
}

///|
fn check_profile_name(name : String, path : String) -> Unit raise InputError {
  guard !name.is_empty() &&
    name.length() <= 128 &&
    name.iter().next() is Some(first) &&
    name_char(first) &&
    first != '_' &&
    name.iter().all(ch => name_char(ch) || ch == '-' || ch == '.') else {
    raise InputError(path, "invalid Compose profile identifier")
  }
}

///|
fn parse_policy_profiles(
  value : Json?,
  path : String,
) -> Array[String] raise InputError {
  guard value is Some(value) else { return [] }
  guard value is Array(items) else {
    raise InputError(path, "expected an array of enabled Compose profiles")
  }
  let profiles : Map[String, Bool] = Map([])
  for item in items {
    guard item is String(name) && !profiles.contains(name) else {
      raise InputError(path, "expected unique profile names")
    }
    if name != "*" {
      check_profile_name(name, path)
    }
    profiles[name] = true
  }
  keys(profiles)
}

///|
fn YamlProject::add_selection(
  self : YamlProject,
  file : String,
  service : String,
  fields : Map[String, YamlField],
) -> Unit raise InputError {
  let selection = self.selection(service)
  if fields.get("profiles") is Some(field) {
    if self.record(file, service, "profiles", field) {
      self.locations["/services/" + service + "/profiles"] = yaml_location(
        file,
        field.mark,
      )
      guard field.node.shape is Sequence(items) else {
        raise InputError(
          yaml_location(file, field.mark).label(),
          "expected a list of service profiles",
        )
      }
      for item in items {
        let path = yaml_location(file, item.mark).label()
        guard item.binding_json(file) is String(name) else {
          raise InputError(path, "expected a service profile name")
        }
        check_profile_name(name, path)
        selection.profiles[name] = true
      }
    }
  }
  guard fields.get("depends_on") is Some(field) else { return }
  guard self.record(file, service, "depends_on", field) else { return }
  match field.node.shape {
    Sequence(items) =>
      for item in items {
        let location = yaml_location(file, item.mark)
        guard item.binding_json(file) is String(name) else {
          raise InputError(
            location.label(),
            "expected a dependency service name",
          )
        }
        check_label(name, location.label())
        selection.add_dependency(name, {
          required: Some(true),
          has_condition: true,
          location,
        })
      }
    Mapping(items) =>
      for name in keys(items) {
        let dependency = items[name]
        let location = yaml_location(file, dependency.mark)
        check_label(name, location.label())
        if dependency.node.directive == ResetValue {
          continue
        }
        let attrs = yaml_object(dependency.node, file)
        let mut required = None
        let mut has_condition = false
        for key in keys(attrs) {
          let attr = attrs[key]
          let path = yaml_location(file, attr.mark).label()
          let value = attr.node.binding_json(file)
          match (key, value) {
            ("required", True) => required = Some(true)
            ("required", False) => required = Some(false)
            ("restart", True | False) => ()
            (
              "condition",
              String(
                "service_started"
                | "service_healthy"
                | "service_completed_successfully",
              ),
            ) => has_condition = true
            ("required" | "restart", _) =>
              raise InputError(path, "expected a Compose dependency boolean")
            ("condition", _) =>
              raise InputError(path, "invalid Compose dependency condition")
            _ => raise InputError(path, "unsupported depends_on attribute")
          }
        }
        selection.add_dependency(name, { required, has_condition, location, })
      }
    Scalar(_, _) =>
      raise InputError(
        yaml_location(file, field.mark).label(),
        "expected a depends_on list or map",
      )
  }
}

///|
/// Merge dependency options attribute by attribute.
fn ServiceSelection::add_dependency(
  self : ServiceSelection,
  name : String,
  later : ServiceDependency,
) -> Unit {
  self.dependencies[name] = match self.dependencies.get(name) {
    None => later
    Some(earlier) =>
      {
        required: match later.required {
          None => earlier.required
          required => required
        },
        has_condition: earlier.has_condition || later.has_condition,
        location: later.location,
      }
  }
}

///|
fn YamlProject::validate_dependency_conditions(
  self : YamlProject,
) -> Unit raise InputError {
  for service in keys(self.selections) {
    let dependencies = self.selections[service].dependencies
    for name in keys(dependencies) {
      let dependency = dependencies[name]
      guard dependency.has_condition else {
        raise InputError(
          dependency.location.label(),
          "depends_on " + name + " requires a condition in long syntax",
        )
      }
    }
  }
}

///|
fn ServiceSelection::enabled(
  self : ServiceSelection,
  profiles : Map[String, Bool],
) -> Bool {
  self.profiles.is_empty() ||
  profiles.contains("*") ||
  self.profiles.keys().any(name => profiles.contains(name))
}

///|
priv enum DependencyVisit {
  Visiting
  Visited
}

///|
priv enum SelectionStep {
  EnterService(String, ServiceDependency?)
  LeaveService(String)
}

///|
fn YamlProject::selected_services(
  self : YamlProject,
  target : String,
  spec : Target,
  validate~ : Bool = true,
) -> Array[String] raise InputError {
  let profiles = Map::from_array(spec.profiles.map(name => (name, true)))
  let roots = match spec.services {
    None =>
      keys(self.selections).filter(name => {
        self.selections[name].enabled(profiles)
      })
    Some(roots) => {
      let to_activate = roots.filter(name => {
        self.selections.get(name) is Some(selection) &&
        !selection.enabled(profiles)
      })
      for name in to_activate {
        for profile, _ in self.selections[name].profiles {
          profiles[profile] = true
        }
      }
      roots
    }
  }
  let reachable : Map[String, DependencyVisit] = Map([])
  let pending = []
  for root in roots {
    pending.push(EnterService(root, None))
    while pending.pop() is Some(step) {
      match step {
        LeaveService(name) => reachable[name] = Visited
        EnterService(name, edge) => {
          let selection = self.selections.get(name)
          if edge is Some(dependency) {
            guard selection is Some(selection) && selection.enabled(profiles) else {
              let absent = selection is None
              if validate && (absent || dependency.required != Some(false)) {
                let reason = if absent {
                  "dependency " + name + " is absent from the Compose stack"
                } else {
                  "required dependency " +
                  name +
                  " is disabled by the active profiles"
                }
                raise InputError(
                  dependency.location.label(),
                  "target " + target + ": " + reason,
                )
              }
              continue
            }
          }
          match reachable.get(name) {
            Some(Visited) => continue
            Some(Visiting) => {
              if validate && edge is Some(dependency) {
                raise InputError(
                  dependency.location.label(),
                  "target " + target + ": depends_on cycle reaches " + name,
                )
              }
              continue
            }
            None => ()
          }
          reachable[name] = Visiting
          pending.push(LeaveService(name))
          if selection is Some(selection) {
            let names = keys(selection.dependencies)
            for index = names.length() - 1; index >= 0; index = index - 1 {
              let child = names[index]
              pending.push(
                EnterService(child, Some(selection.dependencies[child])),
              )
            }
          }
        }
      }
    }
  }
  if validate && spec.services is Some(_) {
    for name in keys(spec.required) {
      guard reachable.contains(name) else {
        raise InputError(
          "policy/targets/" + target + "/required/" + name,
          "service is outside the target's selected services and dependencies",
        )
      }
    }
  }
  keys(reachable)
}
