///|
test "matrix separates state source and scope, allowances cannot waive audit failures" {
  let project = @audit.load_compose_yaml([
    {
      file: "demo",
      text: "services: {api: {environment: {MODE: '${FLAG:-test}'}}, job: {profiles: [ops]}}",
    },
  ])
  let policy =
    #|{"targets":{"a":{"host":{"FLAG":"nonempty"},"files":{}},"b":{"host":{},"files":{},"profiles":["ops"]}},"required":{}}
  let allow =
    #|[{"target":"b","service":"api","key":"MODE","dimension":"literal"},{"target":"b","service":"api","key":"MODE","dimension":"default"},{"target":"b","service":"job","dimension":"scope"}]
  assert_eq(project.matrix(policy).unexpected, 3)
  assert_true(project.matrix(policy, allow~).passed())
  assert_false(
    project
    .matrix(
      policy.replace(
        old="\"required\":{}",
        new="\"required\":{\"api\":[\"FAIL\"]}",
      ),
      allow~,
    )
    .passed(),
  )
  try project.matrix(policy, allow=allow.replace(old="MODE", new="BAD")) catch {
    @audit.InputError(_, _) => ()
  } noraise {
    _ => fail("stale exemption")
  }
}

///|
test "matrix distinguishes sources with identical availability" {
  let project = @audit.load_compose_yaml([
    { file: "demo", text: "services: {api: {env_file: [a,b]}}", },
  ])
  let policy =
    #|{"targets":{"a":{"host":{},"files":{"a":{"KEY":"nonempty"},"b":{}}},"b":{"host":{},"files":{"a":{},"b":{"KEY":"nonempty"}}}},"required":{}}
  assert_eq(project.matrix(policy).unexpected, 1)
  assert_true(
    project
    .matrix(policy)
    .to_json()
    .stringify()
    .contains("\"dimension\":\"source\""),
  )
}
