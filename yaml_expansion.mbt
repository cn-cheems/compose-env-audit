///|
priv struct ExpansionBudget {
  mut nodes : Int32
  mut units : Int32
}

///|
fn new_budget() -> ExpansionBudget {
  { nodes: 0, units: 0, }
}

///|
/// Bound logical expansion, including shared nodes reached along different paths.
fn ExpansionBudget::visit(
  self : ExpansionBudget,
  node : YamlNode,
  path : String,
  depth : Int32,
  allow_tags~ : Bool = false,
) -> Unit raise InputError {
  self.nodes += 1
  if !allow_tags && node.directive != MergeNormally {
    raise InputError(path, "aliases cannot relocate Compose directives")
  }
  guard depth <= 48 && self.nodes <= 131072 else {
    raise InputError(path, "expanded YAML exceeds depth 48 or 131072 nodes")
  }
  match node.shape {
    Scalar(value, _) => self.units += value.length()
    Sequence(items) =>
      for item in items {
        self.visit(item, path, depth + 1, allow_tags~)
      }
    Mapping(fields) =>
      for key, value in fields {
        self.units += key.length()
        self.visit(value.node, path, depth + 1, allow_tags~)
      }
  }
  guard self.units <= 4194304 else {
    raise InputError(path, "expanded YAML exceeds 4194304 code units")
  }
}

///|
/// Whether an audited field, or one of its entries, carries a directive.
fn has_directives(fields : Map[String, YamlField]) -> Bool {
  service_fields.any(name => {
    guard fields.get(name) is Some({ node, .. }) else { return false }
    node.directive != MergeNormally ||
    (
      node.shape is Mapping(entries) &&
      entries.values().any(entry => entry.node.directive != MergeNormally)
    )
  })
}

///|
priv struct Inheritance {
  documents : Map[String, Map[String, YamlField]]
  budget : ExpansionBudget
}

///|
/// Resolve a service within its file, then merge it into the earlier files.
/// Directives of the service apply to both. Directives of a parent apply only
/// to what that parent inherits.
fn Inheritance::merge(
  self : Inheritance,
  project : YamlProject,
  file : String,
  layer : Int32,
  name : String,
  service : YamlField,
) -> Unit raise InputError {
  match service.node.directive {
    ResetValue => {
      project.drop_service(name)
      return
    }
    ReplaceValue => project.drop_service(name)
    MergeNormally =>
      if service.node.is_null() && deployed(project.services, name) is Some(_) {
        return
      }
  }
  let draft : YamlProject = {
    services: Map([]),
    selections: Map([]),
    locations: project.locations,
    forms: Map([]),
  }
  self.append(draft, file, layer, name, service, [(file, name)])
  project.apply_directives(name, yaml_object(service.node, file))
  project.merge_service(name, draft)
}

///|
fn Inheritance::append(
  self : Inheritance,
  project : YamlProject,
  file : String,
  layer : Int32,
  name : String,
  service : YamlField,
  chain : Array[(String, String)],
  loaded~ : Bool = false,
) -> Unit raise InputError {
  if chain.length() > 1 && service.node.is_null() {
    // A parent left blank in an override contributes nothing.
    return
  }
  let fields = yaml_object(service.node, file)
  let path = yaml_location(file, service.mark).label()
  self.budget.visit(service.node, path, 0, allow_tags=true)
  if chain[0].0 != file &&
    (
      file.contains("/") ||
      file.contains("\\") ||
      chain[0].0.contains("/") ||
      chain[0].0.contains("\\")
    ) &&
    fields.contains("env_file") {
    raise InputError(path, "use sibling file labels for inherited env_file")
  }
  if fields.get("extends") is Some(ext) && ext.node.directive != ResetValue {
    let location = yaml_location(file, ext.mark).label()
    guard chain.length() == 1 || loaded || !has_directives(fields) else {
      raise InputError(
        location, "Compose applies the directives of an intermediate parent unpredictably",
      )
    }
    guard chain.length() < 32 else {
      raise InputError(location, "extends chain exceeds 32 services")
    }
    let (source, parent) = match ext.node.shape {
      Scalar(value, _) => (file, value)
      Mapping(opts) => {
        for key in keys(opts) {
          guard key == "file" || key == "service" else {
            raise InputError(location, "unknown extends option")
          }
        }
        guard opts.get("service") is Some(entry) &&
          entry.node.shape is Scalar(value, _) else {
          raise InputError(location, "expected extends.service")
        }
        let source = match opts.get("file") {
          None => file
          Some(field) => {
            guard field.node.shape is Scalar(label, _) && !label.contains("$") else {
              raise InputError(location, "expected literal extends.file")
            }
            label
          }
        }
        (source, value)
      }
      _ => raise InputError(location, "invalid extends")
    }
    guard !chain.contains((source, parent)) else {
      raise InputError(
        location,
        "cyclic extends through " + source + "/" + parent,
      )
    }
    guard self.documents.get(source) is Some(available) else {
      raise InputError(location, "supply extends.file via --library " + source)
    }
    guard available.get(parent) is Some(base) &&
      base.node.directive != ResetValue else {
      raise InputError(location, "missing parent service " + parent)
    }
    chain.push((source, parent))
    self.append(
      project,
      source,
      layer,
      name,
      base,
      chain,
      loaded=ext.node.shape is Mapping(opts) && opts.contains("file"),
    )
    let _ = chain.pop()
    project.apply_directives(name, fields)
  }
  project.append_service(file, layer, name, service, chain.length())
}
