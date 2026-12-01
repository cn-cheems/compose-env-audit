///|
test "snapshot checks the same candidate findings as a revision audit" {
  let compose =
    #|{"services":{"api":{"environment":{"TOKEN":"${API_TOKEN:?supply a token}"}}}}
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}},"stage":{"host":{"API_TOKEN":"nonempty"},"files":{}}},"required":{"api":["TOKEN"]}}
  let report = @audit.audit_snapshot(compose, policy)
  let comparison = @audit.audit(compose, compose, policy)
  assert_false(report.passed())
  assert_eq(
    report.findings().map(f => (f.target, f.code, f.pointer)),
    comparison.findings().map(f => (f.target, f.code, f.pointer)),
  )
  assert_eq(report.findings().length(), 2)
  assert_eq(report.findings()[0].target, "prod")
  let json = report.to_json().stringify()
  assert_false(json.contains("supply a token"))
  assert_eq(@json.parse(json).stringify(), json)
  assert_eq(@audit.audit_snapshot(compose, policy).to_json().stringify(), json)
}

///|
test "snapshot identifies malformed input and can check the next deployment" {
  let compose =
    #|{"services":{"api":{}}}
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{}}
  try @audit.audit_snapshot(compose, "{}") catch {
    @audit.InputError(location, _) => assert_eq(location, "snapshot/policy")
  } noraise {
    _ => fail("invalid policy passed")
  }
  try @audit.audit_snapshot("{", policy) catch {
    @audit.InputError(location, _) => assert_eq(location, "snapshot")
  } noraise {
    _ => fail("invalid Compose snapshot passed")
  }
  assert_true(@audit.audit_snapshot(compose, policy).passed())
}
