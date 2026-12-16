///|
/// Host names, their conditional uses, and service env-file declarations.
pub struct InventoryPlan {
  priv names : Array[String]
  priv references : Array[PlanReference]
  priv env_files : Array[PlanFile]
}

///|
priv struct PlanReference {
  name : String
  operator : String
  guards : Array[(String, String)]
  service : String
  key : String
  pointer : String
  location : SourceLocation?
}

///|
priv struct PlanFile {
  service : String
  file : EnvFile
  location : SourceLocation?
}

///|
fn PlanReference::to_json(self : PlanReference) -> Json {
  Json::object({
    "name": Json::string(self.name),
    "operator": Json::string(self.operator),
    "when": Json::array(
      self.guards.map(condition => {
        let (name, state) = condition
        Json::object({
          "name": Json::string(name),
          "state": Json::string(state),
        })
      }),
    ),
    "service": Json::string(self.service),
    "key": Json::string(self.key),
    "pointer": Json::string(self.pointer),
    "location": self.location.map(source_json).unwrap_or(Json::null()),
  })
}

///|
fn PlanFile::to_json(self : PlanFile) -> Json {
  Json::object({
    "service": Json::string(self.service),
    "path": Json::string(self.file.name),
    "required": Json::boolean(self.file.required),
    "format": Json::string(if self.file.raw { "raw" } else { "default" }),
    "pointer": Json::string(self.file.pointer),
    "location": self.location.map(source_json).unwrap_or(Json::null()),
  })
}

///|
/// Return the JSON array accepted by the host inventory adapter.
pub fn InventoryPlan::host_names_json(self : InventoryPlan) -> Json {
  Json::array(self.names.map(Json::string))
}

///|
pub fn InventoryPlan::to_json(self : InventoryPlan) -> Json {
  Json::object({
    "version": Json::number(1.0),
    "host_names": self.host_names_json(),
    "references": Json::array(self.references.map(PlanReference::to_json)),
    "env_files": Json::array(self.env_files.map(PlanFile::to_json)),
  })
}

///|
priv struct PlanBuilder {
  names : Map[String, Bool]
  references : Array[PlanReference]
  files : Array[PlanFile]
  locations : Map[String, SourceLocation]
}

///|
fn PlanBuilder::add_reference(
  self : PlanBuilder,
  service : String,
  assignment : Assignment,
  name : String,
  operator : String,
  guards : Array[(String, String)],
) -> Unit raise InputError {
  guard self.references.length() < 20000 else {
    raise InputError(
      assignment.pointer,
      "inventory plan exceeds 20000 host references",
    )
  }
  guard name.length() <= 256 else {
    raise InputError(
      assignment.pointer,
      "host variable name exceeds the 256 code unit capture limit",
    )
  }
  self.names[name] = true
  guard self.names.length() <= 4096 else {
    raise InputError(
      assignment.pointer,
      "inventory plan exceeds 4096 distinct host names",
    )
  }
  self.references.push({
    name,
    operator,
    guards: guards.copy(),
    service,
    key: assignment.key,
    pointer: assignment.pointer,
    location: self.locations.get(assignment.pointer),
  })
}

///|
fn PlanBuilder::walk_expression(
  self : PlanBuilder,
  service : String,
  assignment : Assignment,
  parts : Array[Part],
  guards : Array[(String, String)],
  required_only~ : Bool = false,
) -> Unit raise InputError {
  for part in parts {
    if part is Variable(name, modifier, operand) {
      let branch = match modifier {
        Plain | Required(_) => None
        Default(false) => Some("unset")
        Default(true) => Some("unset-or-empty")
        Alternate(false) => Some("set")
        Alternate(true) => Some("nonempty")
      }
      if modifier is Required(_) {
        // A fatal check applies even if its surrounding value is unused.
        self.add_reference(service, assignment, name, modifier.operator(), [])
      } else if !required_only {
        self.add_reference(
          service,
          assignment,
          name,
          modifier.operator(),
          guards,
        )
      }
      if operand.is_empty() {
        continue
      }
      if required_only || modifier is Required(_) {
        self.walk_expression(
          service,
          assignment,
          operand,
          [],
          required_only=true,
        )
      } else if branch is Some(condition) {
        guards.push((name, condition))
        self.walk_expression(service, assignment, operand, guards)
        let _ = guards.pop()
      }
    }
  }
}

///|
fn build_inventory_plan(
  services : Map[String, Service],
  locations : Map[String, SourceLocation],
  selected? : Map[String, Service],
) -> InventoryPlan raise InputError {
  let builder : PlanBuilder = {
    names: Map([]),
    references: [],
    files: [],
    locations,
  }
  for service in keys(services) {
    let spec = services[service]
    if selected is Some(active) && !active.contains(service) {
      for assignment in spec.assignments {
        if assignment.binding is Interpolate(parts) {
          builder.walk_expression(
            service,
            assignment,
            parts,
            [],
            required_only=true,
          )
        }
      }
      continue
    }
    let winners : Map[String, String] = Map([])
    for assignment in spec.assignments {
      if assignment.retained {
        winners[assignment.key] = assignment.pointer
      }
    }
    for assignment in spec.assignments {
      match assignment.binding {
        Inherit if winners.get(assignment.key) == Some(assignment.pointer) =>
          builder.add_reference(
            service,
            assignment,
            assignment.key,
            "inherit",
            [],
          )
        Inherit => ()
        Interpolate(parts) =>
          builder.walk_expression(service, assignment, parts, [])
      }
    }
    for file in spec.files {
      guard builder.files.length() < 20000 else {
        raise InputError(
          file.pointer,
          "inventory plan exceeds 20000 env-file declarations",
        )
      }
      builder.files.push({
        service,
        file,
        location: locations.get(file.pointer),
      })
    }
  }
  let plan = {
    names: keys(builder.names),
    references: builder.references,
    env_files: builder.files,
  }
  guard plan.host_names_json().stringify().length() <= JsonLimit else {
    raise InputError(
      "host-names", "generated names exceed the host inventory document limit",
    )
  }
  plan
}

///|
/// Discover host names from a Compose-shaped JSON document.
///
/// ```mbt check
/// test "plan captures nested fallback names" {
///   let source = "{\"services\":{\"db\":{\"environment\":{\"DB\":\"${PRIMARY:-${FALLBACK}}\"}}}}"
///   let plan = @audit.plan_inventory(source)
///   assert_eq(plan.host_names_json().stringify(), "[\"FALLBACK\",\"PRIMARY\"]")
/// }
/// ```
pub fn plan_inventory(compose : String) -> InventoryPlan raise InputError {
  build_inventory_plan(parse_services(compose, "compose"), Map([]))
}

///|
/// Discover names and files in the stack, retaining source locations.
pub fn YamlProject::inventory_plan(
  self : YamlProject,
) -> InventoryPlan raise InputError {
  build_inventory_plan(self.services, self.locations) catch {
    error => raise self.located_error(error)
  }
}
