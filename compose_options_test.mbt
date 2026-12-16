///|
fn options_project(
  base : String,
  overlay~ : String = "",
) -> @audit.YamlProject raise @audit.InputError {
  let sources : Array[@audit.ComposeSource] = [
    { file: "base.yaml", text: base, },
  ]
  if !overlay.is_empty() {
    sources.push({ file: "deploy.yaml", text: overlay, })
  }
  @audit.load_compose_yaml(sources)
}

///|
test "Compose directives remove bindings but still check prior interpolation" {
  let base =
    #|services:
    #|  app:
    #|    environment:
    #|      SECRET: ${AUDIT_SOURCE:?supply it}
    #|      FALLBACK: inline
    #|      INHERITED: null
    #|    env_file: old.env
    #|  worker:
    #|    environment: {LEGACY: before}
    #|    env_file: worker-old.env
  let overlay =
    #|services:
    #|  app:
    #|    environment:
    #|      SECRET: !reset ${IGNORED:?ignored}
    #|      FALLBACK: !reset null
    #|      INHERITED: !reset null
    #|      NEW: !override now
    #|    env_file: !override [current.env]
    #|  worker:
    #|    environment: !reset {'${IGNORED}': '${IGNORED:?ignored}'}
    #|    env_file: !reset [unread.env]
  let project = options_project(base, overlay~)
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{"current.env":{"FALLBACK":"nonempty"}}}},"required":{"app":["FALLBACK","INHERITED","NEW","SECRET"],"worker":["LEGACY"]}}
  assert_eq(project.env_file_paths(policy, target="prod"), ["current.env"])
  let report = project.check(policy)
  assert_eq(report.findings().map(f => (f.service, f.key, f.code)), [
    ("app", "SECRET", "required-reference"),
    ("app", "INHERITED", "missing-container-binding"),
    ("app", "SECRET", "missing-container-binding"),
    ("worker", "LEGACY", "missing-container-binding"),
  ])
  let trace = project.explain_binding(
    policy,
    target="prod",
    service="app",
    key="FALLBACK",
  )
  assert_eq(trace.binding.steps()[0].origin, "env-file")
  assert_eq(trace.binding.steps().length(), 1)
  let plan = project.inventory_plan().to_json().stringify()
  assert_true(plan.contains("AUDIT_SOURCE"))
  assert_false(plan.contains("IGNORED"))
  assert_false(plan.contains("INHERITED"))
  assert_false(plan.contains("old.env"))
  let json = project.findings_json(report.findings()).stringify()
  assert_eq(@json.parse(json).stringify(), json)
  assert_eq(
    project.findings_json(project.check(policy).findings()).stringify(),
    json,
  )
}

///|
test "Compose field override replaces the whole environment across representations" {
  let project = options_project(
    "services: {app: {environment: [SAME=old, LEGACY=old]}}",
    overlay="services: {app: {environment: !override {SAME: '', NEW: now}}}",
  )
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{"app":["LEGACY","NEW","SAME"]}}
  assert_eq(project.check(policy).findings().map(f => (f.key, f.code)), [
    ("LEGACY", "missing-container-binding"),
    ("SAME", "empty-container-binding"),
  ])
}

///|
let option_profiles =
  #|services:
  #|  app: {depends_on: [db], env_file: app.env}
  #|  db: {env_file: db.env}
  #|  job:
  #|    profiles: [ops]
  #|    depends_on:
  #|      app: {condition: service_healthy, restart: true}
  #|      helper: {condition: service_started}
  #|      optional: {condition: service_started, required: false}
  #|  helper: {profiles: [ops], env_file: helper.env}
  #|  unrelated: {profiles: [ops], env_file: unrelated.env}
  #|  metrics: {profiles: [metrics], env_file: metrics.env}
  #|  optional: {profiles: [x]}

///|
test "profiles and dependency closure drive paths assembly check and explain" {
  let project = options_project(option_profiles)
  let default_policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{}}
  let ops_policy =
    #|{"targets":{"prod":{"host":{},"files":{},"profiles":["ops"]}},"required":{}}
  let explicit =
    #|{"targets":{"prod":{"host":{},"files":{},"services":["job"],"required":{"db":["TOKEN"]}}},"required":{}}
  let all_policy =
    #|{"targets":{"prod":{"host":{},"files":{},"profiles":["*"]}},"required":{}}
  assert_eq(project.env_file_paths(default_policy, target="prod"), [
    "app.env", "db.env",
  ])
  assert_eq(project.env_file_paths(ops_policy, target="prod"), [
    "app.env", "db.env", "helper.env", "unrelated.env",
  ])
  assert_eq(project.env_file_paths(explicit, target="prod"), [
    "app.env", "db.env", "helper.env",
  ])
  assert_eq(project.env_file_paths(all_policy, target="prod"), [
    "app.env", "db.env", "helper.env", "metrics.env", "unrelated.env",
  ])
  let assembled = project.assemble_policy(
    explicit,
    target="prod",
    files={
      "app.env": Some(""),
      "db.env": Some("TOKEN=example"),
      "helper.env": Some(""),
    },
    lookup=_ => None,
  )
  assert_true(project.check(assembled).passed())
  assert_false(assembled.contains("example"))
  let trace = project.explain_binding(
    assembled,
    target="prod",
    service="db",
    key="TOKEN",
  )
  assert_eq(trace.binding.state, "nonempty")
  assert_true(trace.binding.required)
  try
    project.explain_binding(
      assembled,
      target="prod",
      service="unrelated",
      key="TOKEN",
    )
  catch {
    @audit.InputError(path, _) => assert_eq(path, "query/service")
  } noraise {
    _ =>
      fail(
        "a profile peer outside the selected dependency closure was accepted",
      )
  }
}

///|
test "dependency constraints use the merged stack and locate unavailable and cyclic edges" {
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{}}
  let base = "services: {app: {depends_on: [db]}, db: {profiles: [ops]}}"
  for
    (project, expected, file) in [
      (options_project(base), "disabled by the active profiles", "base.yaml:"),
      (
        options_project("services: {app: {depends_on: [db]}}"),
        "absent from the Compose stack",
        "base.yaml:",
      ),
      (
        options_project(
          "services: {app: {depends_on: {db: {condition: service_started, required: false}}}}",
        ),
        "absent from the Compose stack",
        "base.yaml:",
      ),
      (
        options_project(
          "services: {app: {depends_on: [db]}, db: {}}",
          overlay="services: {db: {depends_on: [app]}}",
        ),
        "depends_on cycle",
        "deploy.yaml:",
      ),
    ] {
    try project.check(policy) catch {
      @audit.InputError(location, reason) => {
        assert_true(location.has_prefix(file))
        assert_true(reason.contains(expected))
      }
    } noraise {
      _ => fail("invalid dependency graph was accepted")
    }
  }
  let optional = options_project(
    base,
    overlay="services: {app: {depends_on: {db: {required: false}}}}",
  )
  assert_true(optional.check(policy).passed())
  let retained_optional = options_project(
    "services: {app: {depends_on: {db: {condition: service_started, required: false}}}, db: {profiles: [ops]}}",
    overlay="services: {app: {depends_on: {db: {restart: true}}}}",
  )
  assert_true(retained_optional.check(policy).passed())
}

///|
test "policy review blocks removing profile coverage" {
  let project = options_project(
    "services: {job: {profiles: [ops], environment: {TOKEN: example}}}",
  )
  let before =
    #|{"targets":{"prod":{"host":{},"files":{},"profiles":["ops"]}},"required":{"job":["TOKEN"]}}
  let after =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{"job":["TOKEN"]}}
  let report = @audit.review_yaml_policy(
    project,
    project,
    before_policy=before,
    after_policy=after,
  )
  assert_false(report.passed())
  let json = report.to_json().stringify()
  assert_true(json.contains("service-removed-from-policy"))
  assert_true(json.contains("/targets/prod/profiles"))
}

///|
test "baseline replay cannot resolve a finding by moving its service behind a profile" {
  let before = options_project("services: {job: {environment: {TOKEN: ''}}}")
  let after = options_project(
    "services: {job: {profiles: [ops], environment: {TOKEN: ''}}}",
  )
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{"job":["TOKEN"]}}
  let review = @audit.review_yaml_policy(
    before,
    after,
    before_policy=policy,
    after_policy=policy,
  )
  assert_false(review.passed())
  let json = review.to_json().stringify()
  assert_true(json.contains("baseline-service-out-of-scope"))
  assert_true(json.contains("\"resolved\":[],\"unverified_resolved\":[{"))
}
