///|
pub(all) suberror InputError {
  InputError(String, String)
}

///|
pub struct Finding {
  target : String
  service : String
  key : String
  source_key : String
  pointer : String
  code : String
}

///|
struct Report {
  candidate : Array[Finding]
  introduced : Array[Finding]
  persisting : Array[Finding]
  resolved : Array[Finding]
}

///|
pub fn Report::passed(self : Report) -> Bool {
  self.candidate.is_empty()
}

///|
pub fn Report::findings(self : Report) -> Array[Finding] {
  self.candidate.copy()
}

///|
pub fn Report::introduced(self : Report) -> Array[Finding] {
  self.introduced.copy()
}

///|
/// Return candidate findings that already existed in the baseline.
pub fn Report::persisting(self : Report) -> Array[Finding] {
  self.persisting.copy()
}

///|
/// Return baseline findings absent from the candidate, with baseline pointers.
pub fn Report::resolved(self : Report) -> Array[Finding] {
  self.resolved.copy()
}

///|
fn finding_fields(f : Finding) -> Map[String, Json] {
  {
    "target": Json::string(f.target),
    "service": Json::string(f.service),
    "key": Json::string(f.key),
    "source_key": Json::string(f.source_key),
    "pointer": Json::string(f.pointer),
    "code": Json::string(f.code),
  }
}

///|
fn finding_json(f : Finding) -> Json {
  Json::object(finding_fields(f))
}

///|
pub fn Report::to_json(self : Report) -> Json {
  Json::object({
    "version": Json::number(1.0),
    "passed": Json::boolean(self.passed()),
    "findings": Json::array(self.candidate.map(finding_json)),
    "introduced": Json::array(self.introduced.map(finding_json)),
  })
}

///|
/// Export the audit delta with pointers from the appropriate revision.
pub fn Report::to_delta_json(self : Report) -> Json {
  Json::object({
    "version": Json::number(2.0),
    "passed": Json::boolean(self.passed()),
    "introduced": Json::array(self.introduced.map(finding_json)),
    "persisting": Json::array(self.persisting.map(finding_json)),
    "resolved": Json::array(self.resolved.map(finding_json)),
  })
}

///|
priv enum Binding {
  Inherit
  Interpolate(Array[Part])
}

///|
priv struct Assignment {
  key : String
  pointer : String
  binding : Binding
  mut retained : Bool
}

///|
/// A service removed by a later layer keeps its declarations. Compose still
/// checks their required references while loading the earlier files.
priv struct Service {
  files : Array[EnvFile]
  assignments : Array[Assignment]
  mut removed : Bool
}

///|
fn deployed(services : Map[String, Service], name : String) -> Service? {
  match services.get(name) {
    Some(service) if !service.removed => Some(service)
    _ => None
  }
}

///|
priv struct EnvFile {
  name : String
  pointer : String
  required : Bool
  raw : Bool
}

///|
priv struct Target {
  host : Map[String, State]
  files : Map[String, Map[String, State]?]
  services : Array[String]?
  profiles : Array[String]
  required : Map[String, Array[String]]
}

///|
const JsonLimit = 1048576

///|
fn parse_input(text : String, label : String) -> Json raise InputError {
  guard text.length() <= JsonLimit else {
    raise InputError(label, "document exceeds 1048576 code units")
  }
  let text = text.strip_prefix("\u{feff}").unwrap_or(text[:])
  // Newer core versions switch parsers at their recursion threshold. Bound
  // the actual container depth before parsing, including ignored metadata.
  let mut depth = 0
  let mut quoted = false
  let mut escaped = false
  for ch in text {
    if escaped {
      escaped = false
    } else if quoted && ch == '\\' {
      escaped = true
    } else if ch == '"' {
      quoted = !quoted
    } else if !quoted {
      match ch {
        '{' | '[' => {
          depth += 1
          guard depth <= 48 else {
            raise InputError(label, "JSON nesting exceeds 48 levels")
          }
        }
        '}' | ']' => depth -= 1
        _ => ()
      }
    }
  }
  @json.parse(text, reject_duplicate_keys=true) catch {
    _ => raise InputError(label, "expected strict JSON with unique keys")
  }
}

///|
fn checked_inventory(value : Json, label : String) -> Json raise InputError {
  guard value.stringify().length() <= JsonLimit else {
    raise InputError(
      label, "generated inventory exceeds 1048576 code units, reduce the number or length of keys",
    )
  }
  value
}

///|
fn object(value : Json, path : String) -> Map[String, Json] raise InputError {
  guard value is Object(row) else {
    raise InputError(path, "expected an object")
  }
  row
}

///|
fn pointer_key(key : String) -> String {
  key.replace_all(old="~", new="~0").replace_all(old="/", new="~1")
}

///|
fn[V] keys(map : Map[String, V]) -> Array[String] {
  let names = map.keys().to_array()
  names.sort_by((a, b) => a.lexical_compare(b))
  names
}

///|
fn check_label(value : String, path : String) -> Unit raise InputError {
  guard !value.is_empty() &&
    value.length() <= 128 &&
    value.iter().all(ch => name_char(ch) || ch == '-' || ch == '.') else {
    raise InputError(path, "invalid service or target identifier")
  }
}

///|
fn parse_assignments(
  value : Json,
  path : String,
) -> Array[Assignment] raise InputError {
  let rows = []
  let seen : Map[String, Bool] = Map([])
  fn add(
    key : String,
    value : Json,
    pointer : String,
  ) -> Unit raise InputError {
    guard valid_key(key) else {
      raise InputError(pointer, "invalid variable name")
    }
    guard !seen.contains(key) else {
      raise InputError(pointer, "duplicate environment assignment")
    }
    seen[key] = true
    let binding = match value {
      Null => Inherit
      String(text) => Interpolate(parse_parts(text, pointer))
      Number(_) | True | False => Interpolate([Literal])
      _ => raise InputError(pointer, "expected string, number, boolean or null")
    }
    rows.push({ key, pointer, binding, retained: true, })
  }
  match value {
    Object(map) =>
      for key in keys(map) {
        add(key, map[key], path + "/" + pointer_key(key))
      }
    Array(list) =>
      for index, row in list {
        let pointer = path + "/" + index.to_string()
        guard row is String(text) else {
          raise InputError(pointer, "expected a variable assignment string")
        }
        match text.split_once("=") {
          Some((key, value)) =>
            add(key.to_owned(), Json::string(value.to_owned()), pointer)
          None => add(text, Json::null(), pointer)
        }
      }
    _ => raise InputError(path, "expected an environment map or list")
  }
  rows
}

///|
fn parse_env_file(value : Json, pointer : String) -> EnvFile raise InputError {
  let (name, required, raw) = match value {
    String(name) => (name, true, false)
    Object(row) => {
      guard keys(row)
        .iter()
        .all(key => key == "path" || key == "required" || key == "format") &&
        row.get("path") is Some(String(name)) else {
        raise InputError(
          pointer, "expected an env-file path with optional required and format",
        )
      }
      let raw = match row.get("format") {
        None => false
        Some(String("raw")) => true
        _ =>
          raise InputError(
            pointer + "/format",
            "only raw format is supported when explicit",
          )
      }
      let required = match row.get("required") {
        None | Some(True) => true
        Some(False) => false
        _ => raise InputError(pointer + "/required", "expected a boolean")
      }
      (name, required, raw)
    }
    _ => raise InputError(pointer, "expected an env-file path or object")
  }
  guard !name.is_empty() && !name.contains("$") else {
    raise InputError(pointer, "expected a nonempty, literal env-file path")
  }
  { name, pointer, required, raw, }
}

///|
fn parse_services(
  text : String,
  label : String,
) -> Map[String, Service] raise InputError {
  let root = object(parse_input(text, label), label)
  guard !root.contains("include") else {
    raise InputError(
      label + "/include",
      "use a single effective Compose document",
    )
  }
  let input = object(
    root.get("services").unwrap_or(Json::null()),
    label + "/services",
  )
  let services = Map([])
  for name in keys(input) {
    check_label(name, label + "/services")
    let path = label + "/services/" + name
    let service = object(input[name], path)
    guard !service.contains("extends") && !service.contains("profiles") else {
      raise InputError(
        path, "extends and profiles require an effective service set",
      )
    }
    let env_file = "/services/" + name + "/env_file"
    let files = match service.get("env_file") {
      None => []
      Some(String(_) as value) => [parse_env_file(value, env_file)]
      Some(Array(files)) =>
        files.mapi((index, file) => {
          parse_env_file(file, env_file + "/" + index.to_string())
        })
      _ =>
        raise InputError(
          path + "/env_file",
          "expected a path or a list of env-file declarations",
        )
    }
    let assignments = match service.get("environment") {
      None => []
      Some(value) =>
        parse_assignments(value, "/services/" + name + "/environment")
    }
    let effective = { files: [], assignments, removed: false, }
    for file in files {
      effective.add_file(file)
    }
    services[name] = effective
  }
  services
}

///|
fn parse_inventory(
  value : Json,
  path : String,
  allow_unset~ : Bool = false,
) -> Map[String, State] raise InputError {
  let row = object(value, path)
  let inventory = Map([])
  for key in keys(row) {
    guard valid_key(key) else {
      raise InputError(path, "invalid inventory variable name")
    }
    inventory[key] = match row[key] {
      String("empty") => Empty
      String("nonempty") => Nonempty
      String("unset") if allow_unset => Missing
      _ =>
        raise InputError(
          path + "/" + key,
          "expected " +
          (if allow_unset {
            "empty, nonempty or unset"
          } else {
            "empty or nonempty"
          }),
        )
    }
  }
  inventory
}

///|
fn parse_requirements(
  value : Json,
  path : String,
) -> Map[String, Array[String]] raise InputError {
  let required = Map([])
  let requirements = object(value, path)
  for name in keys(requirements) {
    check_label(name, path)
    let service_path = path + "/" + name
    guard requirements[name] is Array(list) else {
      raise InputError(service_path, "expected variable names")
    }
    let unique : Map[String, Bool] = Map([])
    for item in list {
      guard item is String(key) && valid_key(key) && !unique.contains(key) else {
        raise InputError(service_path, "expected unique variable names")
      }
      unique[key] = true
    }
    required[name] = keys(unique)
  }
  required
}

///|
fn parse_policy(
  text : String,
  yaml~ : Bool = false,
) -> (Map[String, Target], Map[String, Array[String]]) raise InputError {
  parse_policy_object(object(parse_input(text, "policy"), "policy"), yaml~)
}

///|
fn parse_policy_object(
  root : Map[String, Json],
  yaml~ : Bool = false,
) -> (Map[String, Target], Map[String, Array[String]]) raise InputError {
  guard root.length() == 2 &&
    root.contains("targets") &&
    root.contains("required") else {
    raise InputError("policy", "expected exactly targets and required")
  }
  let input = object(root["targets"], "policy/targets")
  guard input.length() > 0 && input.length() <= 32 else {
    raise InputError("policy/targets", "expected 1 to 32 targets")
  }
  let targets = Map([])
  for name in keys(input) {
    check_label(name, "policy/targets")
    let path = "policy/targets/" + name
    let row = object(input[name], path)
    guard row.contains("host") &&
      row.contains("files") &&
      row
      .keys()
      .all(key => {
        key == "host" ||
        key == "files" ||
        key == "services" ||
        key == "required" ||
        (yaml && key == "profiles")
      }) else {
      raise InputError(
        path,
        if yaml {
          "expected host, files, optional services, profiles and required"
        } else {
          "expected host, files, optional services and optional required"
        },
      )
    }
    let file_rows = object(row["files"], path + "/files")
    let files = Map([])
    for file in keys(file_rows) {
      files[file] = match file_rows[file] {
        Null => None
        value =>
          Some(
            parse_inventory(
              value,
              path + "/files/" + pointer_key(file),
              allow_unset=true,
            ),
          )
      }
    }
    let services = match row.get("services") {
      None => None
      Some(Array(values)) => {
        let selected : Map[String, Bool] = Map([])
        for value in values {
          guard value is String(service) && !selected.contains(service) else {
            raise InputError(
              path + "/services",
              "expected unique service names",
            )
          }
          check_label(service, path + "/services")
          selected[service] = true
        }
        Some(keys(selected))
      }
      _ =>
        raise InputError(
          path + "/services",
          "expected an array of service names",
        )
    }
    let required = match row.get("required") {
      None => Map([])
      Some(value) => parse_requirements(value, path + "/required")
    }
    if !yaml && services is Some(selected) {
      for service in keys(required) {
        guard selected.contains(service) else {
          raise InputError(
            path + "/required/" + service,
            "service is outside the target's selected services",
          )
        }
      }
    }
    targets[name] = {
      host: parse_inventory(row["host"], path + "/host"),
      files,
      services,
      profiles: parse_policy_profiles(row.get("profiles"), path + "/profiles"),
      required,
    }
  }
  (targets, parse_requirements(root["required"], "policy/required"))
}

///|
fn merge_requirements(
  shared : Map[String, Array[String]],
  target_required : Map[String, Array[String]],
) -> Map[String, Array[String]] {
  if target_required.is_empty() {
    return shared
  }
  let merged = Map::from_array(shared.iter().to_array())
  for service, additional in target_required {
    let unique : Map[String, Bool] = Map([])
    for key in shared.get(service).unwrap_or([]) {
      unique[key] = true
    }
    for key in additional {
      unique[key] = true
    }
    merged[service] = keys(unique)
  }
  merged
}

///|
fn check_snapshot(
  services : Map[String, Service],
  targets : Map[String, Target],
  required : Map[String, Array[String]],
  select? : (String, Target) -> Array[String] raise InputError,
  reuse? : (String, String) -> Array[Finding]?,
) -> Array[Finding] raise InputError {
  let findings = []
  for target in keys(targets) {
    let inventory = targets[target]
    let required = merge_requirements(required, inventory.required)
    let selected = match select {
      Some(select) => select(target, inventory)
      None => inventory.services.unwrap_or(keys(services))
    }
    // Compose interpolates the complete YAML model before profile selection.
    if select is Some(_) {
      let active = Map::from_array(selected.map(name => (name, true)))
      for name in keys(services) {
        if !active.contains(name) {
          if reuse is Some(fetch) && fetch(target, name) is Some(cached) {
            findings.append(cached)
            continue
          }
          let _ = resolve_bindings(
            services[name],
            inventory,
            target,
            name,
            findings,
            required_only=true,
          )
        }
      }
    }
    for service in selected {
      let root = "/services/" + service
      guard deployed(services, service) is Some(spec) else {
        if services.get(service) is Some(earlier) {
          let _ = resolve_bindings(
            earlier,
            inventory,
            target,
            service,
            findings,
            required_only=true,
          )
        }
        findings.push({
          target,
          service,
          key: "",
          source_key: "",
          pointer: root,
          code: "missing-service",
        })
        continue
      }
      if reuse is Some(fetch) && fetch(target, service) is Some(cached) {
        findings.append(cached)
        continue
      }
      let (state, origins) = resolve_bindings(
        spec, inventory, target, service, findings,
      )
      for key in required.get(service).unwrap_or([]) {
        let pointer = origins.get(key).unwrap_or(root + "/environment")
        if required_finding(
            target,
            service,
            key,
            pointer,
            state.get(key).unwrap_or(Missing),
          )
          is Some(finding) {
          findings.push(finding)
        }
      }
    }
    for service in keys(required) {
      if inventory.services is None && deployed(services, service) is None {
        for key in required[service] {
          findings.push({
            target,
            service,
            key,
            pointer: "/services/" + service,
            source_key: "",
            code: "missing-service",
          })
        }
      }
    }
  }
  guard findings.length() <= 20000 else {
    raise InputError("/services", "audit exceeds the 20000 finding limit")
  }
  findings
}

///|
/// Evaluate both Compose documents against the same deployment inventories.
/// The gate fails on all candidate findings, including pre-existing ones.
pub fn audit(
  before : String,
  after : String,
  policy : String,
) -> Report raise InputError {
  let (targets, required) = parse_policy(policy)
  let previous = check_snapshot(
    parse_services(before, "before"),
    targets,
    required,
  )
  let candidate = check_snapshot(
    parse_services(after, "after"),
    targets,
    required,
  )
  compare_snapshots(previous, candidate)
}

///|
fn evaluate_snapshot(
  text : String,
  policy : String,
  stage : String,
) -> Array[Finding] raise InputError {
  let services = parse_services(text, stage)
  try {
    let (targets, required) = parse_policy(policy)
    check_snapshot(services, targets, required)
  } catch {
    InputError(location, reason) => {
      let prefix = if location.has_prefix("/") { stage } else { stage + "/" }
      raise InputError(prefix + location, reason)
    }
  }
}

///|
/// Evaluate each Compose revision against its own deployment inventory.
/// Match findings by target, service, keys and reason across the two snapshots.
pub fn audit_transition(
  before : String,
  after : String,
  before_policy~ : String,
  after_policy~ : String,
) -> Report raise InputError {
  let previous = evaluate_snapshot(before, before_policy, "before")
  let candidate = evaluate_snapshot(after, after_policy, "after")
  compare_snapshots(previous, candidate)
}

///|
fn finding_identity(finding : Finding) -> String {
  // A list item's position can change without changing the unmet requirement.
  Json::array([
    Json::string(finding.target),
    Json::string(finding.service),
    Json::string(finding.key),
    Json::string(finding.source_key),
    Json::string(finding.code),
  ]).stringify()
}

///|
fn compare_snapshots(
  previous : Array[Finding],
  candidate : Array[Finding],
) -> Report {
  // Match identical locations first, then consume moved occurrences once.
  // A second declaration of an existing issue must still fail regression gates.
  let prior = previous.map(finding_identity)
  let current = candidate.map(finding_identity)
  let used = Array::make(previous.length(), false)
  let matched = Array::make(candidate.length(), false)
  for exact in [true, false] {
    let pool : Map[(String, String), Array[Int32]] = Map([])
    for i = previous.length() - 1; i >= 0; i = i - 1 {
      if used[i] {
        continue
      }
      let key = (prior[i], if exact { previous[i].pointer } else { "" })
      if !pool.contains(key) {
        pool[key] = []
      }
      pool[key].push(i)
    }
    for i, finding in candidate {
      if matched[i] {
        continue
      }
      let key = (current[i], if exact { finding.pointer } else { "" })
      if pool.get(key) is Some(indices) && indices.pop() is Some(index) {
        used[index] = true
        matched[i] = true
      }
    }
  }
  let introduced = []
  let persisting = []
  let resolved = []
  for i, finding in candidate {
    if matched[i] {
      persisting.push(finding)
    } else {
      introduced.push(finding)
    }
  }
  for i, finding in previous {
    if !used[i] {
      resolved.push(finding)
    }
  }
  { candidate, introduced, persisting, resolved, }
}
