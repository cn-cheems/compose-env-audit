///|
/// Immutable baseline for repeated comparisons of effective inventories.
pub struct AuditBaseline {
  priv project : YamlProject
  priv graph : DependencyGraph
  priv targets : Map[String, Target]
  priv required : Map[String, Array[String]]
  priv results : Map[String, Map[String, Array[Finding]]]
}

///|
pub fn YamlProject::baseline(
  self : YamlProject,
  policy : String,
) -> AuditBaseline raise InputError {
  let (targets, required) = parse_policy(policy, yaml=true)
  let results = Map([])
  for target in keys(targets) {
    results[target] = Map([])
  }
  for finding in self.check_targets(targets, required) {
    let row = results[finding.target]
    if !row.contains(finding.service) {
      row[finding.service] = []
    }
    row[finding.service].push(finding)
  }
  { project: self, graph: self.dependency_graph(), targets, required, results, }
}

///|
pub struct Recheck {
  report : SnapshotReport
  reused : Int32
  evaluated : Int32
}

///|
/// Reuse service results only within the same loaded project and unchanged
/// selection and requirements. File inputs here are already resolved states.
pub fn AuditBaseline::recheck(
  self : AuditBaseline,
  policy : String,
  verify~ : Bool = false,
) -> Recheck raise InputError {
  let (targets, required) = parse_policy(policy, yaml=true)
  let eligible = Map([])
  if required == self.required {
    for target, current in targets {
      if self.targets.get(target) is Some(old) &&
        old.services == current.services &&
        old.profiles == current.profiles &&
        old.required == current.required {
        eligible[target] = self.graph.invalidated(old, current)
      }
    }
  }
  let mut reused = 0
  let mut evaluated = 0
  let findings = check_snapshot(
    self.project.services,
    targets,
    required,
    select=(target, spec) => self.project.selected_services(target, spec),
    reuse=(target, name) => {
      if eligible.get(target) is Some(dirty) && !dirty.contains(name) {
        reused += 1
        Some(self.results[target].get(name).unwrap_or([]))
      } else {
        evaluated += 1
        None
      }
    },
  ) catch {
    error => raise self.project.located_error(error)
  }
  let report : SnapshotReport = { findings, }
  if verify && report.to_json() != self.project.check(policy).to_json() {
    raise InputError(
      "recheck", "incremental findings disagree with full evaluation",
    )
  }
  { report, reused, evaluated, }
}
