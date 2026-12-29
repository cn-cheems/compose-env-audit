///|
test "atomic faults, regression identity, rules and recovery" {
  let stack = @audit.load_compose_yaml([
    {
      file: "main",
      text: "services: {app: {environment: {A: '${TOKEN-default}', B: '${TOKEN:-default}'}, env_file: file.env}}",
    },
  ])
  let policy =
    #|{"targets":{"prod":{"host":{"TOKEN":"nonempty"},"files":{"file.env":{"K":"nonempty"}}}},"required":{"app":["A","K"]}}
  let empty =
    #|[{"target":"prod","op":"empty","name":"TOKEN"}]
  let unset =
    #|[{"target":"prod","op":"unset","name":"TOKEN"}]
  let remove =
    #|[{"target":"prod","op":"remove-file","file":"file.env"}]
  let rules = @audit.parse_rules(
    (
      #|{"rules":[{"id":"no-default-literal","key":"A","forbid_literal":true}]}
    ),
  )
  let original = stack.check(policy).to_json()
  let first = stack.simulate(policy, empty)
  assert_eq(first.delta.introduced().length(), 1)
  assert_eq(first.delta.introduced()[0].key, "A")
  assert_true(stack.simulate(policy, unset).passed())
  assert_false(stack.simulate(policy, unset, rules~).passed())
  assert_eq(stack.simulate(policy, remove).delta.introduced().length(), 2)
  let invalid =
    #|[{"target":"prod","op":"empty","name":"TOKEN"},{"target":"prod","op":"unset","name":"TOKEN"}]
  for
    bad in [
      invalid,
      "[]",
      empty.replace(old="TOKEN", new="UNKNOWN"),
      empty.replace(old="empty", new="set"),
    ] {
    try stack.simulate(policy, bad) catch {
      @audit.InputError(_, _) => ()
    } noraise {
      _ => fail("bad operation")
    }
  }
  assert_eq(stack.check(policy).to_json().stringify(), original.stringify())
  assert_eq(
    first.to_json().stringify(),
    stack.simulate(policy, empty).to_json().stringify(),
  )
}
