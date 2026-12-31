///|
/// YAML audit results verified against both the candidate and baseline rules.
struct YamlPolicyReview {
  before : YamlProject
  after : YamlProject
  delta : Report
  changes : Array[Finding]
  replay_introduced : Array[Finding]
  replay_unavailable : Array[Finding]
  resolved : Array[Finding]
  unverified : Array[Finding]
}

///|
/// The PR gate allows pre-existing findings and blocks policy weakening,
/// regressions and unavailable baseline checks.
pub fn YamlPolicyReview::passed(self : YamlPolicyReview) -> Bool {
  self.delta.introduced.is_empty() &&
  self.changes.is_empty() &&
  self.replay_introduced.is_empty() &&
  self.replay_unavailable.is_empty()
}

///|
pub fn YamlPolicyReview::to_json(self : YamlPolicyReview) -> Json {
  Json::object({
    "version": Json::number(1.0),
    "kind": Json::string("yaml-policy-review"),
    "passed": Json::boolean(self.passed()),
    "introduced": self.after.findings_json(self.delta.introduced()),
    "persisting": self.after.findings_json(self.delta.persisting()),
    "resolved": self.before.findings_json(self.resolved),
    "unverified_resolved": self.before.findings_json(self.unverified),
    "policy_changes": Json::array(self.changes.map(finding_json)),
    "baseline_introduced": self.after.findings_json(self.replay_introduced),
    "baseline_unavailable": self.after.findings_json(self.replay_unavailable),
  })
}

///|
fn note_policy_removals(
  changes : Array[Finding],
  target : String,
  earlier : Target,
  candidate : Target,
  earlier_required : Map[String, Array[String]],
  candidate_required : Map[String, Array[String]],
  before : YamlProject,
) -> Unit raise InputError {
  let covered = Map::from_array(
    before.selected_services(target, earlier).map(name => (name, true)),
  )
  if earlier.services is None {
    for name, required in earlier_required {
      if deployed(before.services, name) is None && !required.is_empty() {
        covered[name] = true
      }
    }
  }
  let candidate_scope = Map::from_array(
    before
    .selected_services(target, candidate, validate=false)
    .map(name => (name, true)),
  )
  let root = "/targets/" + pointer_key(target)
  let scope_field = if earlier.services != candidate.services {
    "/services"
  } else {
    "/profiles"
  }
  for service in keys(covered) {
    if !candidate_scope.contains(service) &&
      (
        candidate.services is Some(_) ||
        deployed(before.services, service) is Some(_)
      ) {
      changes.push({
        target,
        service,
        key: "",
        source_key: "",
        code: "service-removed-from-policy",
        pointer: root + scope_field,
      })
    }
    let earlier_keys = earlier_required.get(service).unwrap_or([])
    let candidate_keys = Map::from_array(
      candidate_required.get(service).unwrap_or([]).map(key => (key, true)),
    )
    let local_keys = Map::from_array(
      earlier.required.get(service).unwrap_or([]).map(key => (key, true)),
    )
    for key in earlier_keys {
      if !candidate_keys.contains(key) {
        let scope = if local_keys.contains(key) { root } else { "" }
        changes.push({
          target,
          service,
          key,
          source_key: "",
          code: "required-key-removed",
          pointer: scope + "/required/" + pointer_key(service),
        })
      }
    }
  }
}

///|
fn unavailable_baseline_inputs(
  earlier : YamlProject,
  project : YamlProject,
  target : String,
  inventory : Target,
) -> Array[Finding] raise InputError {
  let missing = []
  let services = project.selected_services(target, inventory)
  let active = Map::from_array(services.map(name => (name, true)))
  for name in earlier.selected_services(target, inventory) {
    if deployed(earlier.services, name) is Some(_) &&
      deployed(project.services, name) is None {
      missing.push({
        target,
        service: name,
        key: "",
        source_key: "",
        pointer: "/services/" + name,
        code: "baseline-service-removed",
      })
    } else if deployed(project.services, name) is Some(_) &&
      !active.contains(name) {
      let profile_pointer = "/services/" + name + "/profiles"
      let pointer = if project.locations.contains(profile_pointer) {
        profile_pointer
      } else {
        "/services/" + name + "/environment"
      }
      missing.push({
        target,
        service: name,
        key: "",
        source_key: "",
        pointer,
        code: "baseline-service-out-of-scope",
      })
    }
  }
  for name in services {
    if deployed(project.services, name) is Some(service) {
      for file in service.files {
        if !inventory.files.contains(file.name) {
          missing.push({
            target,
            service: name,
            key: file.name,
            source_key: "",
            pointer: file.pointer,
            code: "baseline-env-file-inventory-missing",
          })
        }
      }
    }
  }
  missing
}

///|
fn required_binding_issue(finding : Finding) -> Bool {
  finding.code == "empty-container-binding" ||
  finding.code == "missing-container-binding"
}

///|
fn review_resolutions(
  candidates : Array[Finding],
  effective : Array[Finding],
  replay : Array[Finding],
  checked : Map[String, Bool],
) -> (Array[Finding], Array[Finding]) {
  let replay_ids = Map::from_array(
    replay.map(finding => (finding_identity(finding), true)),
  )
  let broken_bindings : Map[(String, String, String), Bool] = Map([])
  let missing_services : Map[(String, String), Bool] = Map([])
  for finding in effective + replay {
    if required_binding_issue(finding) {
      broken_bindings[(finding.target, finding.service, finding.key)] = true
    }
    if finding.code == "missing-service" {
      missing_services[(finding.target, finding.service)] = true
    }
  }
  let resolved = []
  let unverified = []
  for finding in candidates {
    let binding = (finding.target, finding.service, finding.key)
    if !checked.contains(finding.target) ||
      replay_ids.contains(finding_identity(finding)) ||
      missing_services.contains((finding.target, finding.service)) ||
      (required_binding_issue(finding) && broken_bindings.contains(binding)) {
      unverified.push(finding)
    } else {
      resolved.push(finding)
    }
  }
  (resolved, unverified)
}

///|
/// Audit policy weakening and replay the baseline service scope and requirements
/// using candidate Compose declarations and candidate inventory states.
///
/// ```mbt check
/// test "report a removed environment requirement" {
///   let yaml = @audit.load_compose_yaml([
///     { file: "base.yaml", text: "services: {app: {}}", },
///   ])
///   let old = "{\"targets\":{\"prod\":{\"host\":{},\"files\":{}}},\"required\":{\"app\":[\"TOKEN\"]}}"
///   let new_policy = "{\"targets\":{\"prod\":{\"host\":{},\"files\":{}}},\"required\":{}}"
///   assert_false(
///     @audit.review_yaml_policy(
///       yaml,
///       yaml,
///       before_policy=old,
///       after_policy=new_policy,
///     ).passed(),
///   )
/// }
/// ```
pub fn review_yaml_policy(
  before : YamlProject,
  after : YamlProject,
  before_policy~ : String,
  after_policy~ : String,
) -> YamlPolicyReview raise InputError {
  let (old_targets, old_shared) = parse_policy(before_policy, yaml=true) catch {
    InputError(path, reason) => raise InputError("before/" + path, reason)
  }
  let (new_targets, new_shared) = parse_policy(after_policy, yaml=true) catch {
    InputError(path, reason) => raise InputError("after/" + path, reason)
  }
  let old_findings = before.check_targets(old_targets, old_shared)
  let new_findings = after.check_targets(new_targets, new_shared)
  let delta = compare_snapshots(old_findings, new_findings)
  let changes = []
  let replay_unavailable = []
  let replay_findings = []
  let replay_checked : Map[String, Bool] = Map([])
  for target in keys(old_targets) {
    let earlier = old_targets[target]
    guard new_targets.get(target) is Some(candidate) else {
      changes.push({
        target,
        service: "",
        key: "",
        source_key: "",
        pointer: "/targets/" + pointer_key(target),
        code: "target-removed",
      })
      continue
    }
    let earlier_required = merge_requirements(old_shared, earlier.required)
    let candidate_required = merge_requirements(new_shared, candidate.required)
    note_policy_removals(
      changes, target, earlier, candidate, earlier_required, candidate_required,
      before,
    )
    let replay = { ..earlier, host: candidate.host, files: candidate.files, }
    let missing = unavailable_baseline_inputs(before, after, target, replay)
    if !missing.is_empty() {
      replay_unavailable.append(missing)
      continue
    }
    let checked = after.check_targets(
      Map::from_array([(target, replay)]),
      old_shared,
    )
    replay_findings.append(checked)
    replay_checked[target] = true
  }
  guard changes.length() <= 20000 &&
    replay_unavailable.length() + replay_findings.length() <= 20000 else {
    raise InputError("policy-review", "report exceeds the 20000 item limit")
  }
  let replay_introduced = compare_snapshots(
      old_findings + delta.introduced,
      replay_findings,
    ).introduced
  let (resolved, unverified) = review_resolutions(
    delta.resolved,
    new_findings,
    replay_findings,
    replay_checked,
  )
  {
    before,
    after,
    delta,
    changes,
    replay_introduced,
    replay_unavailable,
    resolved,
    unverified,
  }
}
