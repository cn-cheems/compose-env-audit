///|
let acceptance_policy =
  #|{"targets":{"prod":{"host":{"PRESENT":"nonempty","BLANK":"empty"},"files":{}}},"required":{"api":["TOKEN"]}}

///|
test "unused operands enforce required inputs without changing the winning state" {
  let base =
    #|{"services":{"api":{"environment":{"TOKEN":"ok"}}}}
  for
    expression in [
      "${PRESENT:-${MISSING:?private}}", "${PRESENT-${MISSING?private}}", "x${OFF:+${MISSING:?private}}",
      "x${OFF+${MISSING?private}}", "${PRESENT:?${MISSING:?private}}", "${PRESENT:-${DEEP:+${MISSING:?private}}}",
    ] {
    let candidate = base.replace(old="ok", new=expression)
    let delta = @audit.audit(base, candidate, acceptance_policy)
    assert_eq(delta.introduced().map(f => (f.code, f.source_key, f.pointer)), [
      ("required-reference", "MISSING", "/services/api/environment/TOKEN"),
    ])
    assert_false(delta.to_json().stringify().contains("private"))
    let trace = @audit.explain_binding(
      candidate,
      acceptance_policy,
      target="prod",
      service="api",
      key="TOKEN",
    )
    assert_eq(trace.state, "nonempty")
    assert_eq(trace.findings().length(), 1)
    let fixed = candidate.replace(old="MISSING", new="PRESENT")
    assert_true(@audit.audit_snapshot(fixed, acceptance_policy).passed())
  }
  for
    expression in [
      "${PRESENT:-${BLANK?message}}", "${PRESENT:-$UNUSED}", "$${MISSING:?literal}",
    ] {
    assert_true(
      @audit.audit_snapshot(
        base.replace(old="ok", new=expression),
        acceptance_policy,
      ).passed(),
    )
  }
  let blank = base.replace(old="ok", new="${PRESENT:-${BLANK:?message}}")
  assert_eq(
    @audit.audit_snapshot(blank, acceptance_policy).findings()[0].source_key,
    "BLANK",
  )
}

///|
test "inactive YAML services validate interpolation before filtering deployment files" {
  let yaml =
    #|services:
    #|  api: {environment: {TOKEN: ok}}
    #|  job:
    #|    profiles: [ops]
    #|    env_file: private.env
    #|    environment:
    #|      SECRET: '${SWITCH:+${CREDENTIAL:?hidden}}'
    #|      REMINDER: '${PRESENT:?${ALERT:?hidden}}'
    #|      PASSTHROUGH: null
    #|      OPTIONAL: '$UNSET'
  let project = options_project(yaml)
  let baseline = options_project("services: {api: {environment: {TOKEN: ok}}}")
  let policy =
    #|{"targets":{"prod":{"host":{"PRESENT":"nonempty"},"files":{}}},"required":{"api":["TOKEN"],"job":["PASSTHROUGH"]}}
  let explicit = policy.replace(
    old="\"host\":",
    new="\"services\":[\"api\"],\"host\":",
  )
  for rules in [policy, explicit] {
    let issues = project.check(rules).findings()
    assert_eq(issues.map(f => (f.service, f.source_key)), [
      ("job", "ALERT"),
      ("job", "CREDENTIAL"),
    ])
    assert_eq(project.location(issues[0].pointer).unwrap().line, 8)
    assert_eq(project.env_file_paths(rules, target="prod"), [])
    let review = @audit.review_yaml_policy(
      baseline,
      project,
      before_policy=rules,
      after_policy=rules,
    )
    assert_false(review.passed())
    assert_false(review.to_json().stringify().contains("hidden"))
    let names = []
    let assembled = project.assemble_policy(
      rules,
      target="prod",
      files=Map([]),
      lookup=name => {
        names.push(name)
        Some("private")
      },
    )
    assert_eq(names, ["ALERT", "CREDENTIAL", "PRESENT"])
    assert_true(project.check(assembled).passed())
    assert_false(assembled.contains("private"))
  }
  let plan = project.inventory_plan().to_json().stringify()
  assert_true(
    plan.contains("\"name\":\"CREDENTIAL\",\"operator\":\":?\",\"when\":[]"),
  )
  assert_true(plan.contains("\"ALERT\""))
}

///|
test "booleans are nonempty only in the environment mapping" {
  for raw in ["true", "false", "0", "\"false\""] {
    let source = "{\"services\":{\"api\":{\"environment\":{\"TOKEN\":" +
      raw +
      "}}}}"
    assert_true(@audit.audit_snapshot(source, acceptance_policy).passed())
    let project = options_project(
      "services: {api: {environment: {TOKEN: " + raw + "}}}",
    )
    assert_true(project.check(acceptance_policy).passed())
  }
  for
    invalid in [
      "{\"environment\":[true]}", "{\"env_file\":[false]}", "{\"environment\":{\"TOKEN\":[]}}",
    ] {
    try
      @audit.audit_snapshot(
        "{\"services\":{\"api\":" + invalid + "}}",
        acceptance_policy,
      )
    catch {
      @audit.InputError(path, _) => assert_true(path.contains("/services/api/"))
    } noraise {
      _ => fail("accepted invalid type outside the environment mapping")
    }
  }
  try
    @audit.set_inventory(acceptance_policy, "{\"TOKEN\":true}", target="prod")
  catch {
    @audit.InputError(path, _) => assert_eq(path, "inventory/TOKEN")
  } noraise {
    _ => fail("inventory states must remain strings")
  }
}

///|
test "JSON depth counts containers independently of the core parser" {
  let base =
    #|{"services":{"api":{"environment":{"TOKEN":"ok"}}},"x-meta":META}
  let escaped =
    #|{"quoted":"\\\"[[[{{{","empty":[]}
  for depth in [47, 48, 49, 256] {
    let extra = depth - 1
    let nested = "[".repeat(extra) + "]".repeat(extra)
    let objects = "{\"x\":".repeat(extra) + "0" + "}".repeat(extra)
    let mixed = "[".repeat(extra - 2) + escaped + "]".repeat(extra - 2)
    for value in [nested, objects, mixed] {
      let source = base.replace(old="META", new=value)
      if depth <= 48 {
        assert_true(@audit.audit_snapshot(source, acceptance_policy).passed())
        assert_true(
          @audit.plan_inventory(source).host_names_json().stringify() == "[]",
        )
      } else {
        try @audit.audit_snapshot(source, acceptance_policy) catch {
          @audit.InputError(_, reason) =>
            assert_true(reason.contains("48 levels"))
        } noraise {
          _ => fail("metadata exceeded the document depth limit")
        }
        try @audit.plan_inventory(source) catch {
          @audit.InputError(_, reason) =>
            assert_true(reason.contains("48 levels"))
        } noraise {
          _ => fail("planning bypassed the document depth limit")
        }
      }
    }
  }
  assert_true(
    @audit.audit_snapshot(
      base.replace(old="META", new=escaped),
      acceptance_policy,
    ).passed(),
  )
}

///|
test "expanded redacted inventories fail before returning an unusable document" {
  let raw = Array::makei(56000, i => "K" + i.to_string() + "=x\n").join("")
  for
    read in [
      @audit.inventory_from_raw_env,
      text => @audit.inventory_from_env_file(text),
    ] {
    try read(raw) catch {
      @audit.InputError(_, reason) =>
        assert_true(reason.contains("generated inventory exceeds"))
    } noraise {
      _ => fail("oversized inventory was returned")
    }
    assert_eq(read("K=x").stringify(), "{\"K\":\"nonempty\"}")
  }
}
