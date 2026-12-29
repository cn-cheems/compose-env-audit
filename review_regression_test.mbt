///|
test "count repeated findings without treating pointer changes as regressions" {
  let base = @audit.ComposeSource::{
    file: "base.yaml",
    text: "services: {api: {environment: {TOKEN: '$UNKNOWN'}}}",
  }
  let overlay = @audit.ComposeSource::{
    file: "override.yaml",
    text: "services: {api: {environment: ['TOKEN=$UNKNOWN']}}",
  }
  let one = @audit.load_compose_yaml([base])
  let two = @audit.load_compose_yaml([base, overlay])
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{}}
  let diff = @audit.audit_yaml_transition(
    one,
    two,
    before_policy=policy,
    after_policy=policy,
  )
  assert_eq(diff.findings().length(), 2)
  assert_eq(diff.introduced().length(), 1)
  assert_eq(
    diff.introduced()[0].pointer,
    "/layers/1/services/api/environment/0",
  )
  assert_eq(diff.persisting().length(), 1)
  assert_eq(
    @audit.audit_yaml_transition(
      two,
      one,
      before_policy=policy,
      after_policy=policy,
    )
    .resolved()
    .length(),
    1,
  )
  assert_false(
    @audit.review_yaml_policy(
      one,
      two,
      before_policy=policy,
      after_policy=policy,
    ).passed(),
  )
}

///|
test "removing an audited service cannot verify a resolution" {
  let before = @audit.load_compose_yaml([
    {
      file: "before",
      text: "services: {api: {environment: {A: '$MISS'}}, job: {}}",
    },
  ])
  let after = @audit.load_compose_yaml([
    { file: "after", text: "services: {job: {}}", },
  ])
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{}}
  let report = @audit.review_yaml_policy(
    before,
    after,
    before_policy=policy,
    after_policy=policy,
  )
  assert_false(report.passed())
  assert_true(report.to_json().stringify().contains("baseline-service-removed"))
}

///|
test "a wildcard exclusion never makes the peer conflict with itself" {
  let project = @audit.load_compose_yaml([
    { file: "main", text: "services: {api: {environment: {AUTH_USER: x}}}", },
  ])
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{}}
  let rules =
    #|{"rules":[{"id":"auth","key":"AUTH_*","conflicts_with":"AUTH_USER"}]}
  assert_true(project.check_rules(policy, @audit.parse_rules(rules)).passed())
}
