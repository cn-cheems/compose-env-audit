///|
fn review_rows(
  report : @audit.YamlPolicyReview,
  field : String,
) -> Array[Json] raise {
  guard report.to_json() is Object(root) && root.get(field) is Some(Array(rows)) else {
    fail("missing review array: " + field)
  }
  rows
}

///|
test "removing a requirement does not verify a repair, even when ordinary diff clears it" {
  let broken = @audit.load_compose_yaml([
    { file: "base.yaml", text: "services: {api: {environment: {TOKEN: ''}}}", },
  ])
  let healthy = @audit.load_compose_yaml([
    {
      file: "base.yaml",
      text: "services: {api: {environment: {TOKEN: available}}}",
    },
  ])
  let previous =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{"api":["TOKEN"]}}
  let relaxed =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{}}
  let moved =
    #|{"targets":{"prod":{"host":{},"files":{},"required":{"api":["TOKEN"]}}},"required":{}}
  let deleted = @audit.review_yaml_policy(
    broken,
    broken,
    before_policy=previous,
    after_policy=relaxed,
  )
  assert_false(deleted.passed())
  assert_eq(review_rows(deleted, "resolved").length(), 0)
  assert_eq(review_rows(deleted, "unverified_resolved").length(), 1)
  assert_true(
    deleted.to_json().stringify().contains("\"code\":\"required-key-removed\""),
  )
  assert_true(
    deleted.to_json().stringify().contains("\"pointer\":\"/required/api\""),
  )
  let genuine = @audit.review_yaml_policy(
    broken,
    healthy,
    before_policy=previous,
    after_policy=relaxed,
  )
  assert_false(genuine.passed())
  assert_eq(review_rows(genuine, "resolved").length(), 1)
  assert_eq(review_rows(genuine, "unverified_resolved").length(), 0)
  let moved_rule = @audit.review_yaml_policy(
    broken,
    broken,
    before_policy=previous,
    after_policy=moved,
  )
  assert_true(moved_rule.passed())
  assert_true(review_rows(moved_rule, "policy_changes").is_empty())
}

///|
test "baseline replay uses candidate host states and distinguishes changing failure codes" {
  let project = @audit.load_compose_yaml([
    { file: "base.yaml", text: "services: {api: {environment: [TOKEN]}}", },
  ])
  let before_policy =
    #|{"targets":{"prod":{"host":{"TOKEN":"nonempty"},"files":{}}},"required":{"api":["TOKEN"]}}
  let relaxed =
    #|{"targets":{"prod":{"host":{"TOKEN":"empty"},"files":{}}},"required":{}}
  let empty =
    #|{"targets":{"prod":{"host":{"TOKEN":"empty"},"files":{}}},"required":{"api":["TOKEN"]}}
  let missing =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{"api":["TOKEN"]}}
  let report = @audit.review_yaml_policy(
    project,
    project,
    before_policy~,
    after_policy=relaxed,
  )
  assert_eq(review_rows(report, "introduced").length(), 0)
  assert_eq(review_rows(report, "baseline_introduced").length(), 1)
  assert_true(
    review_rows(report, "baseline_introduced")[0]
    .stringify()
    .contains("empty-container-binding"),
  )
  let changed = @audit.review_yaml_policy(
    project,
    project,
    before_policy=empty,
    after_policy=missing,
  )
  assert_eq(review_rows(changed, "introduced").length(), 1)
  assert_eq(review_rows(changed, "baseline_introduced").length(), 0)
  assert_eq(review_rows(changed, "resolved").length(), 0)
  assert_eq(review_rows(changed, "unverified_resolved").length(), 1)
  let removed = @audit.load_compose_yaml([
    { file: "base.yaml", text: "services: {}", },
  ])
  let deleted = @audit.review_yaml_policy(
    project,
    removed,
    before_policy=empty,
    after_policy=empty,
  )
  assert_true(
    review_rows(deleted, "introduced")[0]
    .stringify()
    .contains("missing-service"),
  )
  assert_eq(review_rows(deleted, "resolved").length(), 0)
}

///|
test "target and scope removals preserve unverified findings and locate missing replay inventory" {
  let project = @audit.load_compose_yaml([
    {
      file: "base.yaml",
      text: "services:\n  api: {}\n  worker:\n    env_file: ./worker.env\n",
    },
  ])
  let before_policy =
    #|{"targets":{"prod":{"host":{},"files":{"./worker.env":{"TOKEN":"nonempty"}}},"stage":{"host":{},"files":{"./worker.env":{}}}},"required":{"worker":["TOKEN"]}}
  let after_policy =
    #|{"targets":{"prod":{"host":{},"files":{},"services":["api"]}},"required":{"worker":["TOKEN"]}}
  let report = @audit.review_yaml_policy(
    project,
    project,
    before_policy~,
    after_policy~,
  )
  assert_false(report.passed())
  let changes = review_rows(report, "policy_changes").map(value => {
    value.stringify()
  })
  assert_eq(changes.length(), 2)
  assert_true(changes[0].contains("service-removed-from-policy"))
  assert_true(changes[1].contains("target-removed"))
  let missing = review_rows(report, "baseline_unavailable")
  assert_eq(missing.length(), 1)
  assert_true(
    missing[0].stringify().contains("\"file\":\"base.yaml\",\"line\":4"),
  )
  assert_true(review_rows(report, "resolved").is_empty())
  assert_eq(review_rows(report, "unverified_resolved").length(), 1)
  let json = report.to_json().stringify()
  assert_eq(@json.parse(json).stringify(), json)
}
