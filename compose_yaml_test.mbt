///|
let yaml_policy : String =
  #|{"targets":{"prod":{"host":{"DB_PASSWORD":"nonempty"},"files":{}},"stage":{"host":{"DB_PASSWORD":"nonempty","ROTATED":"nonempty"},"files":{}}},"required":{"db":["POSTGRES_PASSWORD"]}}

///|
test "YAML override localizes the production regression and its resolution" {
  let base_text =
    #|services:
    #|  db:
    #|    environment:
    #|      POSTGRES_PASSWORD: ${DB_PASSWORD:?provide it}
  let base : @audit.ComposeSource = { file: "compose.yaml", text: base_text, }
  let override_file : @audit.ComposeSource = {
    file: "compose.prod.yaml",
    text: "services:\r\n  db:\r\n    environment:\r\n      POSTGRES_PASSWORD: '${DB_PASSWORD:+${ROTATED-}}'\r\n",
  }
  let before = @audit.load_compose_yaml([base])
  let after = @audit.load_compose_yaml([base, override_file])
  assert_true(before.check(yaml_policy).passed())
  let report = @audit.audit_yaml_transition(
    before,
    after,
    before_policy=yaml_policy,
    after_policy=yaml_policy,
  )
  assert_eq(report.introduced().map(f => (f.target, f.code)), [
    ("prod", "empty-container-binding"),
  ])
  let location = after.location(report.introduced()[0].pointer).unwrap()
  assert_eq(
    (location.file, location.line, location.column),
    ("compose.prod.yaml", 4, 7),
  )
  let evidence = after.findings_json(report.introduced()).stringify()
  assert_true(
    evidence.contains(
      "\"declarations\":[{\"file\":\"compose.yaml\",\"line\":4,\"column\":7},{\"file\":\"compose.prod.yaml\",\"line\":4,\"column\":7}]",
    ),
  )
  assert_eq(@json.parse(evidence).stringify(), evidence)
  let restored = @audit.audit_yaml_transition(
    after,
    before,
    before_policy=yaml_policy,
    after_policy=yaml_policy,
  )
  assert_true(restored.passed())
  assert_eq(
    after.location(restored.resolved()[0].pointer).unwrap().file,
    "compose.prod.yaml",
  )
}

///|
test "YAML audit checks shadowed required expressions and inherited list overrides" {
  let base : @audit.ComposeSource = {
    file: "compose.yaml",
    text: "services: {api: {environment: {KEY: '${MUST:?message}'}}}",
  }
  let over : @audit.ComposeSource = {
    file: "override.yaml",
    text: "services:\n  api:\n    environment:\n      - KEY\n",
  }
  let project = @audit.load_compose_yaml([base, over])
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{"api":["KEY"]}}
  let report = project.check(policy)
  assert_eq(
    report
    .findings()
    .map(f => (f.code, project.location(f.pointer).unwrap().file)),
    [
      ("required-reference", "compose.yaml"),
      ("missing-container-binding", "override.yaml"),
    ],
  )
}

///|
test "YAML env files append in layer order with exact file provenance" {
  let base : @audit.ComposeSource = {
    file: "compose.yaml",
    text: "services:\n  api:\n    env_file: ./base.env\n",
  }
  let over : @audit.ComposeSource = {
    file: "override.yaml",
    text: "services:\n  api:\n    env_file:\n      - path: ./override.env\n        required: false\n        format: raw\n",
  }
  let project = @audit.load_compose_yaml([base, over])
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{"./base.env":{"KEY":"nonempty"},"./override.env":{"KEY":"empty"}}}},"required":{"api":["KEY"]}}
  let finding = project.check(policy).findings()[0]
  assert_eq(finding.code, "empty-container-binding")
  assert_eq(project.location(finding.pointer).unwrap().line, 4)
  let absent = policy.replace(old="{\"KEY\":\"empty\"}", new="null")
  assert_true(project.check(absent).passed())
}

///|
test "YAML rejects ambiguous input without leaking a scalar value and recovers" {
  for
    input in [
      "services: {}\n---\nservices: {}",
      "services:\n  api: {}\n  api: {}",
      "include: [shared.yaml]\nservices: {}",
      "services: {api: {profiles: prod}}",
      "services: {api: {extends: lib}}",
      "services: {api: &api {environment: *api}}",
      "services: {api: {environment: !unknown {}}}",
      "services: {api: {env_file: [!reset null]}}",
      "services: {api: {profiles: !override [prod]}}",
      "services: {api: {environment: {!reset KEY: value}}}",
      "services: {api: {environment: !override true}}",
      "services: {api: {depends_on: {db: {required: 'false'}}}}",
      "services: {api: {depends_on: {db: {condition: running}}}}",
      "services: {api: {depends_on: {db: {required: false}}}, db: {}}",
      "services: {api: {environment: {KEY: [true]}}}",
      "services: {api: {env_file: 123}}",
      "services: {api: {environment: {KEY: 'private-example'}}",
      "services: " + "[".repeat(49) + "x" + "]".repeat(49),
    ] {
    try
      @audit.load_compose_yaml([{ file: "compose.yaml", text: input, }])
    catch {
      @audit.InputError(location, reason) => {
        assert_true(location.has_prefix("compose.yaml:"))
        assert_false(reason.contains("private-example"))
      }
    } noraise {
      _ => fail("unsupported YAML was accepted")
    }
  }
  let good = @audit.load_compose_yaml([
    { file: "compose.yaml", text: "services: {}", },
  ])
  assert_true(good.location("/missing") is None)
}
