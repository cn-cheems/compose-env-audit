///|
let check_yaml_usage : String = "       compose-env-audit check-yaml POLICY.json BASE.yaml [OVERRIDE.yaml ...]"

///|
let explain_yaml_usage : String = "       compose-env-audit explain-yaml POLICY.json TARGET SERVICE KEY BASE.yaml [OVERRIDE.yaml ...]"

///|
async fn run_explain_yaml(
  policy : String,
  target : String,
  service : String,
  key : String,
  paths : ArrayView[String],
) -> Int32 {
  let project = read_yaml_project(paths)
  let trace = project.explain_binding(
    read_file_or_stdin(policy),
    target~,
    service~,
    key~,
  )
  @stdio.stdout.write(trace.to_json().stringify() + "\n")
  0
}

///|
let diff_yaml_usage : String = "       compose-env-audit diff-yaml [--regressions-only] OLD_POLICY.json NEW_POLICY.json --before BASE.yaml [OVERRIDE.yaml ...] --after BASE.yaml [OVERRIDE.yaml ...]"

///|
let review_yaml_usage : String = "       compose-env-audit review-yaml-policy OLD_POLICY.json NEW_POLICY.json --before BASE.yaml [OVERRIDE.yaml ...] --after BASE.yaml [OVERRIDE.yaml ...]"

///|
let plan_usage : String = "       compose-env-audit plan [--host-names] BASE.yaml [OVERRIDE.yaml ...]"

///|
async fn run_plan(
  paths : ArrayView[String],
  names_only~ : Bool = false,
) -> Int32 {
  let plan = read_yaml_project(paths).inventory_plan()
  let output = if names_only { plan.host_names_json() } else { plan.to_json() }
  write_document(output.stringify())
  0
}

///|
async fn read_yaml_project(paths : ArrayView[String]) -> @audit.YamlProject {
  let mut end = 0
  while end < paths.length() && paths[end] != "--library" {
    end += 1
  }
  let libraries = []
  let mut i = end
  while i < paths.length() {
    guard paths[i] == "--library" && paths.get(i + 1) is Some(file) else {
      raise @audit.InputError("arguments", "expected --library FILE")
    }
    libraries.push(@audit.ComposeSource::{ file, text: read_input(file), })
    i += 2
  }
  let paths = paths[:end]
  guard paths.length() >= 1 && paths.length() <= 8 else {
    raise @audit.InputError(
      "arguments", "expected a base YAML path and at most seven overrides",
    )
  }
  let sources = []
  for file in paths {
    sources.push(@audit.ComposeSource::{ file, text: read_input(file), })
  }
  @audit.load_compose_bundle(sources, libraries~)
}

///|
async fn run_check_yaml(policy : String, paths : ArrayView[String]) -> Int32 {
  let project = read_yaml_project(paths)
  let report = project.check(read_file_or_stdin(policy))
  @stdio.stdout.write(
    Json::object({
      "version": Json::number(1.0),
      "kind": Json::string("yaml-snapshot"),
      "passed": Json::boolean(report.passed()),
      "findings": project.findings_json(report.findings()),
    }).stringify() +
    "\n",
  )
  if report.passed() {
    0
  } else {
    1
  }
}

///|
async fn run_diff_yaml(
  old_policy : String,
  new_policy : String,
  paths : ArrayView[String],
  regressions_only~ : Bool = false,
  review_policy~ : Bool = false,
) -> Int32 {
  let mut split = 0
  while split < paths.length() && paths[split] != "--after" {
    split += 1
  }
  guard split > 0 && split + 1 < paths.length() else {
    raise @audit.InputError(
      "arguments", "expected YAML paths on each side of --after",
    )
  }
  let before = read_yaml_project(paths[:split])
  let after = read_yaml_project(paths[split + 1:])
  let old_policy = read_input(old_policy)
  let new_policy = read_input(new_policy)
  if review_policy {
    let report = @audit.review_yaml_policy(
      before,
      after,
      before_policy=old_policy,
      after_policy=new_policy,
    )
    @stdio.stdout.write(report.to_json().stringify() + "\n")
    return if report.passed() { 0 } else { 1 }
  }
  let report = @audit.audit_yaml_transition(
    before,
    after,
    before_policy=old_policy,
    after_policy=new_policy,
  )
  @stdio.stdout.write(
    Json::object({
      "version": Json::number(1.0),
      "kind": Json::string("yaml-delta"),
      "passed": Json::boolean(report.passed()),
      "introduced": after.findings_json(report.introduced()),
      "persisting": after.findings_json(report.persisting()),
      "resolved": before.findings_json(report.resolved()),
    }).stringify() +
    "\n",
  )
  let passed = if regressions_only {
    report.introduced().is_empty()
  } else {
    report.passed()
  }
  if passed {
    0
  } else {
    1
  }
}
