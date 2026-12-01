///|
test "trace explains overwritten values and matches audit findings" {
  let compose =
    #|{"services":{"db":{"env_file":["defaults.env",{"path":"absent.env","required":false},"override.env","required.env"],"environment":["POSTGRES_PASSWORD","OTHER=do-not-print"]}}}
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{"defaults.env":{"POSTGRES_PASSWORD":"nonempty"},"override.env":{"POSTGRES_PASSWORD":"unset"},"absent.env":null,"required.env":null},"required":{"db":["POSTGRES_PASSWORD"]}}},"required":{}}
  let trace = @audit.explain_binding(
    compose,
    policy,
    target="prod",
    service="db",
    key="POSTGRES_PASSWORD",
  )
  assert_true(trace.required)
  assert_eq(trace.state, "missing")
  assert_eq(
    trace
    .steps()
    .map(step => (step.origin, step.source, step.state, step.pointer)),
    [
      ("env-file", "defaults.env", "nonempty", "/services/db/env_file/0"),
      ("env-file", "override.env", "missing", "/services/db/env_file/2"),
      ("host", "POSTGRES_PASSWORD", "missing", "/services/db/environment/0"),
    ],
  )
  let report = @audit.audit(compose, compose, policy)
  assert_eq(
    trace.findings().map(f => (f.code, f.pointer)),
    report.findings().map(f => (f.code, f.pointer)),
  )
  let output = trace.to_json().stringify()
  assert_false(output.contains("do-not-print"))
  assert_eq(@json.parse(output).stringify(), output)
  assert_eq(
    @audit.explain_binding(
      compose,
      policy,
      target="prod",
      service="db",
      key="POSTGRES_PASSWORD",
    )
    .to_json()
    .stringify(),
    output,
  )
}

///|
test "trace validates queries and distinguishes absent from empty bindings" {
  let compose =
    #|{"services":{"api":{"environment":{"TOKEN":"${TOKEN:?do-not-print}","EMPTY":""}},"worker":{}}}
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{},"services":["api"]}},"required":{}}
  for query in [("worker", "TOKEN"), ("api", "INVALID-NAME")] {
    let (service, key) = query
    try
      @audit.explain_binding(compose, policy, target="prod", service~, key~)
    catch {
      @audit.InputError(location, _) =>
        assert_true(location.has_prefix("query/"))
    } noraise {
      _ => fail("invalid trace query was accepted")
    }
  }
  let empty = @audit.explain_binding(
    compose,
    policy,
    target="prod",
    service="api",
    key="EMPTY",
  )
  assert_eq(empty.state, "empty")
  assert_eq(empty.steps().length(), 1)
  assert_true(empty.findings().is_empty())
  let missing = @audit.explain_binding(
    compose,
    policy,
    target="prod",
    service="api",
    key="UNKNOWN",
  )
  assert_eq(missing.state, "missing")
  assert_true(missing.steps().is_empty())
  let token = @audit.explain_binding(
    compose,
    policy,
    target="prod",
    service="api",
    key="TOKEN",
  )
  assert_eq(token.findings()[0].source_key, "TOKEN")
  assert_false(token.to_json().stringify().contains("do-not-print"))
}
