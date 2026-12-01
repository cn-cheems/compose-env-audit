///|
let two_targets : String =
  #|{"targets":{"prod":{"host":{"DB_OLD":"nonempty","OVERRIDE":"empty"},"files":{"base.env":{"DB":"nonempty"}}},"stage":{"host":{"DB_NEW":"nonempty"},"files":{"base.env":{"DB":"nonempty"}}}},"required":{"api":["DB"]}}

///|
test "target requirements extend shared requirements without duplicate findings" {
  let compose =
    #|{"services":{"api":{"environment":{"DB":"ok"}}}}
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{},"services":["api"],"required":{"api":["TOKEN","SHARED"]}},"stage":{"host":{},"files":{}}},"required":{"api":["DB","SHARED"]}}
  let findings = @audit.audit(compose, compose, policy).findings()
  assert_eq(findings.map(f => (f.target, f.key)), [
    ("prod", "SHARED"),
    ("prod", "TOKEN"),
    ("stage", "SHARED"),
  ])
  let malformed = policy.replace_all(
    old="\"services\":[\"api\"]",
    new="\"services\":[]",
  )
  try @audit.audit(compose, compose, malformed) catch {
    @audit.InputError(location, _) =>
      assert_eq(location, "policy/targets/prod/required/api")
  } noraise {
    _ =>
      fail(
        "target-specific requirement outside its service selection was accepted",
      )
  }
  let without_service =
    #|{"services":{}}
  let unscoped = policy.replace_all(old="\"services\":[\"api\"],", new="")
  let missing = @audit.audit(compose, without_service, unscoped)
  assert_eq(missing.introduced().map(f => (f.target, f.key)), [
    ("prod", "DB"),
    ("prod", "SHARED"),
    ("prod", "TOKEN"),
    ("stage", "DB"),
    ("stage", "SHARED"),
  ])
}

///|
test "production alone misses the renamed variable and diagnostics omit values" {
  let before =
    #|{"services":{"api":{"environment":{"DB":"sensitive-example"}}}}
  let after =
    #|{"services":{"api":{"environment":{"DB":"${DB_NEW:?sensitive-message}"}}}}
  let report = @audit.audit(before, after, two_targets)
  assert_false(report.passed())
  let findings = report.introduced()
  assert_eq(findings.length(), 2)
  assert_eq(findings[0].source_key, "DB_NEW")
  assert_eq(findings[0].target, "prod")
  assert_eq(findings[0].pointer, "/services/api/environment/DB")
  assert_eq(findings[0].code, "required-reference")
  assert_false(report.to_json().stringify().contains("sensitive"))
}

///|
test "missing injection, override precedence and explicit defaults" {
  let before =
    #|{"services":{"api":{"env_file":"base.env"}}}
  let empty =
    #|{"services":{"api":{"env_file":["base.env"],"environment":["DB=${OVERRIDE-default}"]}}}
  let fallback =
    #|{"services":{"api":{"env_file":"base.env","environment":{"DB":"${OVERRIDE:-${DB_NEW:-local}}"}}}}
  let bypass =
    #|{"services":{"api":{"environment":{"UNRELATED":"$DB_OLD"}}}}
  assert_true(@audit.audit(before, fallback, two_targets).passed())
  let report = @audit.audit(before, empty, two_targets)
  assert_eq(report.findings().length(), 1)
  assert_eq(report.findings()[0].code, "empty-container-binding")
  let omitted = @audit.audit(before, bypass, two_targets)
  assert_true(
    omitted.findings().any(f => f.code == "missing-container-binding"),
  )
}

///|
test "null pass-through masks env files and escaped dollars are literal" {
  let inherited =
    #|{"services":{"api":{"env_file":"base.env","environment":{"DB":null}}}}
  let escaped =
    #|{"services":{"api":{"environment":["DB=$${DO_NOT_LOOK_UP}"]}}}
  let blocked = @audit.audit(inherited, inherited, two_targets)
  assert_eq(blocked.findings().length(), 2)
  assert_eq(blocked.introduced().length(), 0)
  assert_true(@audit.audit(inherited, escaped, two_targets).passed())
}

///|
test "invalid and unsupported input is rejected and subsequent audits recover" {
  let valid =
    #|{"services":{"api":{"environment":{"DB":"ok"}}}}
  for
    invalid in [
      "{", "{\"services\":{},\"services\":{}}", "{\"include\":[],\"services\":{}}",
      "{\"services\":{\"api\":{\"profiles\":[\"x\"]}}}", "{\"services\":{\"api\":{\"environment\":[\"DB=x\",\"DB=y\"]}}}",
      "{\"services\":{\"api\":{\"env_file\":\"missing.env\"}}}", "{\"services\":{\"api\":{\"environment\":{\"DB\":\"${X:unknown}\"}}}}",
    ] {
    try @audit.audit(valid, invalid, two_targets) catch {
      @audit.InputError(_, _) => ()
    } noraise {
      _ => fail("invalid projection was accepted")
    }
  }
  assert_true(@audit.audit(valid, valid, two_targets).passed())
}

///|
test "canonical map ordering and JSON report serialization round trip" {
  let a =
    #|{"services":{"api":{"environment":{"DB":"$UNSET","OTHER":"$MISSING"}}}}
  let b =
    #|{"services":{"api":{"environment":{"OTHER":"$MISSING","DB":"$UNSET"}}}}
  let first = @audit.audit(a, a, two_targets).to_json().stringify()
  let second = @audit.audit(a, b, two_targets).to_json().stringify()
  assert_eq(first, second)
  assert_eq(@json.parse(first).stringify(), first)
}

///|
test "later env files override earlier ones and retain their source pointer" {
  let before =
    #|{"services":{"api":{"env_file":"first.env"}}}
  let after =
    #|{"services":{"api":{"env_file":["first.env","second.env"]}}}
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{"first.env":{"DB":"nonempty"},"second.env":{"DB":"empty"}}}},"required":{"api":["DB"]}}
  let findings = @audit.audit(before, after, policy).introduced()
  assert_eq(findings.length(), 1)
  assert_eq(findings[0].pointer, "/services/api/env_file/1")
}

///|
test "assignment size and interpolation depth fail closed" {
  let start = "{\"services\":{\"api\":{\"environment\":{\"DB\":\""
  let end = "\"}}}}"
  let boundary = start + "a".repeat(16384) + end
  assert_true(@audit.audit(boundary, boundary, two_targets).passed())
  for
    invalid in [
      start + "a".repeat(16385) + end,
      start + "${A:-".repeat(17) + "value" + "}".repeat(17) + end,
    ] {
    try @audit.audit(boundary, invalid, two_targets) catch {
      @audit.InputError(_, _) => ()
    } noraise {
      _ => fail("input over the documented limit was accepted")
    }
  }
}

///|
test "targets can select disjoint sets of services" {
  let compose =
    #|{"services":{"api":{"environment":{"URL":"$PUBLIC_URL"}},"debug":{"env_file":"debug.env"}}}
  let policy =
    #|{"targets":{"prod":{"host":{"PUBLIC_URL":"nonempty"},"files":{},"services":["api"]},"dev":{"host":{},"files":{"debug.env":{"TOKEN":"nonempty"}},"services":["debug"]}},"required":{"api":["URL"],"debug":["TOKEN"]}}
  assert_true(@audit.audit(compose, compose, policy).passed())
  let removed =
    #|{"services":{"debug":{"env_file":"debug.env"}}}
  let findings = @audit.audit(compose, removed, policy).introduced()
  assert_eq(findings.length(), 1)
  assert_eq(findings[0].target, "prod")
  assert_eq(findings[0].code, "missing-service")
  let duplicate = policy.replace_all(
    old="\"services\":[\"api\"]",
    new="\"services\":[\"api\",\"api\"]",
  )
  try @audit.audit(compose, compose, duplicate) catch {
    @audit.InputError(_, _) => ()
  } noraise {
    _ => fail("duplicate service selection was accepted")
  }
}

///|
test "env file inventories distinguish absent, empty and explicitly unset" {
  let before =
    #|{"services":{"api":{"env_file":"default.env"}}}
  let after =
    #|{"services":{"api":{"env_file":["default.env",{"path":"optional.env","required":false,"format":"raw"},{"path":"overrides.env"}]}}}
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{"default.env":{"DB":"nonempty"},"optional.env":null,"overrides.env":{"DB":"unset"}}}},"required":{"api":["DB"]}}
  let findings = @audit.audit(before, after, policy).introduced()
  assert_eq(findings.length(), 1)
  assert_eq(findings[0].code, "missing-container-binding")
  assert_eq(findings[0].pointer, "/services/api/env_file/2")
  let required = after.replace_all(
    old="\"required\":false",
    new="\"required\":true",
  )
  let required_findings = @audit.audit(before, required, policy).introduced()
  assert_eq(required_findings.length(), 2)
  assert_eq(required_findings[0].code, "missing-required-env-file")
  assert_eq(required_findings[0].source_key, "optional.env")
  let unknown = policy.replace_all(old="\"optional.env\":null,", new="")
  try @audit.audit(before, after, unknown) catch {
    @audit.InputError(_, _) => ()
  } noraise {
    _ => fail("optional env file without inventory was classified as absent")
  }
}

///|
test "deployment transitions evaluate removed env files with the earlier policy" {
  let old =
    #|{"services":{"api":{"env_file":"old.env"}}}
  let next =
    #|{"services":{"api":{"environment":{"DB":"$DB_NEW"}}}}
  let earlier =
    #|{"targets":{"production":{"host":{},"files":{"old.env":{"DB":"nonempty"}}}},"required":{"api":["DB"]}}
  let later =
    #|{"targets":{"production":{"host":{"DB_NEW":"nonempty"},"files":{}}},"required":{"api":["DB"]}}
  assert_true(
    @audit.audit_transition(
      old,
      next,
      before_policy=earlier,
      after_policy=later,
    ).passed(),
  )
  let missing = later.replace_all(old="\"DB_NEW\":\"nonempty\"", new="")
  let report = @audit.audit_transition(
    old,
    next,
    before_policy=earlier,
    after_policy=missing,
  )
  assert_eq(report.introduced().length(), 2)
  assert_eq(report.introduced()[0].source_key, "DB_NEW")
  try
    @audit.audit_transition(old, next, before_policy=later, after_policy=later)
  catch {
    @audit.InputError(location, _) =>
      assert_eq(location, "before/services/api/env_file")
  } noraise {
    _ => fail("invalid old inventory was accepted")
  }
}
