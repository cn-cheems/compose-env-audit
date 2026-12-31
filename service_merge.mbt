///|
/// How the merged value of a service field is written. Compose applies a
/// directive on a single key only while the merged field is still a map.
priv enum FieldForm {
  Blank(SourceLocation)
  Keyed
  Listed
}

///|
let service_fields : Array[String] = [
  "environment", "env_file", "profiles", "depends_on",
]

///|
fn YamlProject::service(self : YamlProject, name : String) -> Service {
  match self.services.get(name) {
    Some(service) => {
      service.removed = false
      service
    }
    None => {
      let service = { files: [], assignments: [], removed: false, }
      self.services[name] = service
      service
    }
  }
}

///|
fn YamlProject::selection(
  self : YamlProject,
  name : String,
) -> ServiceSelection {
  match self.selections.get(name) {
    Some(selection) => selection
    None => {
      let selection = { profiles: Map([]), dependencies: Map([]), }
      self.selections[name] = selection
      selection
    }
  }
}

///|
/// Compose keeps one entry per path. A repeated path takes the later options
/// and the position of the first occurrence.
fn Service::add_file(self : Service, entry : EnvFile) -> Unit {
  match self.files.search_by(file => file.name == entry.name) {
    Some(index) => self.files[index] = entry
    None => self.files.push(entry)
  }
}

///|
/// Combine the forms of two declarations as Compose does: environments become
/// lists and dependencies become maps.
fn YamlProject::join_form(
  self : YamlProject,
  service : String,
  field : String,
  form : FieldForm,
) -> Unit {
  let id = (service, field)
  self.forms[id] = match (self.forms.get(id), form) {
    (None, _) | (Some(Blank(_)), Blank(_)) => form
    _ if field == "depends_on" => Keyed
    _ => Listed
  }
}

///|
/// Record a declaration and tell whether it has content to read. A blank field
/// keeps the earlier declarations.
fn YamlProject::record(
  self : YamlProject,
  file : String,
  service : String,
  field : String,
  value : YamlField,
) -> Bool {
  let node = value.node
  if node.directive == ResetValue {
    return false
  }
  let form = if node.directive == MergeNormally && node.is_null() {
    Blank(yaml_location(file, value.mark))
  } else if node.shape is Mapping(_) {
    Keyed
  } else {
    Listed
  }
  self.join_form(service, field, form)
  !(form is Blank(_))
}

///|
fn YamlProject::clear_field(
  self : YamlProject,
  service : String,
  field : String,
) -> Unit {
  self.forms.remove((service, field))
  match field {
    "environment" =>
      if self.services.get(service) is Some(value) {
        for binding in value.assignments {
          binding.retained = false
        }
      }
    "env_file" =>
      if self.services.get(service) is Some(value) {
        value.files.clear()
      }
    "profiles" =>
      if self.selections.get(service) is Some(value) {
        value.profiles.clear()
      }
    _ =>
      if self.selections.get(service) is Some(value) {
        value.dependencies.clear()
      }
  }
}

///|
/// Apply the `!reset` and `!override` tags of a declaration to the values
/// merged so far. Removed assignments remain available as load checks.
fn YamlProject::apply_directives(
  self : YamlProject,
  service : String,
  fields : Map[String, YamlField],
) -> Unit {
  for name in service_fields {
    guard fields.get(name) is Some(field) else { continue }
    if field.node.directive != MergeNormally {
      self.clear_field(service, name)
      continue
    }
    guard field.node.shape is Mapping(entries) &&
      self.forms.get((service, name)) is Some(Keyed) else {
      continue
    }
    for key, entry in entries {
      guard entry.node.directive != MergeNormally else { continue }
      if name == "environment" {
        if self.services.get(service) is Some(value) {
          for binding in value.assignments {
            if binding.key == key {
              binding.retained = false
            }
          }
        }
      } else if self.selections.get(service) is Some(value) {
        value.dependencies.remove(key)
      }
    }
  }
}

///|
/// Remove a service as `!reset` does.
fn YamlProject::drop_service(self : YamlProject, name : String) -> Unit {
  for field in service_fields {
    self.clear_field(name, field)
  }
  if self.services.get(name) is Some(service) {
    service.removed = true
  }
  self.selections.remove(name)
}

///|
/// Merge a service resolved within one file into the earlier files.
fn YamlProject::merge_service(
  self : YamlProject,
  name : String,
  draft : YamlProject,
) -> Unit raise InputError {
  let service = self.service(name)
  let selection = self.selection(name)
  let added = draft.service(name)
  service.assignments.append(added.assignments)
  for entry in added.files {
    service.add_file(entry)
  }
  let choices = draft.selection(name)
  for profile, _ in choices.profiles {
    selection.profiles[profile] = true
  }
  for dependency, details in choices.dependencies {
    selection.add_dependency(dependency, details)
  }
  for field in service_fields {
    guard draft.forms.get((name, field)) is Some(form) else { continue }
    if form is Blank(location) && !self.forms.contains((name, field)) {
      raise InputError(
        location.label(),
        "expected a value for " + field + " or an earlier declaration to keep",
      )
    }
    self.join_form(
      name,
      field,
      if field == "depends_on" {
        Keyed
      } else {
        form
      },
    )
  }
}
