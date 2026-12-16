///|
test "YAML explanation connects env-file and layered assignments to evaluated branches" {
  let base : @audit.ComposeSource = {
    file: "base.yaml",
    text: "services:\n  api:\n    environment:\n      TOKEN: '${BASE:?private-message}'\n    env_file:\n      - defaults.env\n      - path: optional.env\n        required: false\n",
  }
  let override_file : @audit.ComposeSource = {
    file: "override.yaml",
    text: "services:\n  api:\n    environment:\n      TOKEN: '${ENABLE:+${ROTATED-}}'\n      OTHER: '$UNRELATED'\n",
  }
  let policy =
    #|{"targets":{"prod":{"host":{"BASE":"nonempty","ENABLE":"nonempty"},"files":{"defaults.env":{"TOKEN":"nonempty"},"optional.env":null}}},"required":{"api":["TOKEN"]}}
  let project = @audit.load_compose_yaml([base, override_file])
  let trace = project.explain_binding(
    policy,
    target="prod",
    service="api",
    key="TOKEN",
  )
  assert_eq(trace.binding.state, "empty")
  assert_true(trace.binding.required)
  assert_eq(trace.binding.steps().map(step => (step.origin, step.state)), [
    ("env-file", "nonempty"),
    ("environment", "nonempty"),
    ("environment", "empty"),
  ])
  assert_eq(trace.binding.findings().map(finding => finding.code), [
    "empty-container-binding",
  ])
  let output = trace.to_json().stringify()
  assert_true(output.contains("\"file\":\"base.yaml\",\"line\":6"))
  assert_true(
    output.contains(
      "\"file\":\"override.yaml\",\"line\":4,\"column\":7},\"effective\":true",
    ),
  )
  assert_true(
    output.contains(
      "\"name\":\"ROTATED\",\"operator\":\"-\",\"input_state\":\"missing\",\"branch\":\"default\",\"depth\":1",
    ),
  )
  assert_true(output.contains("\"required\":false,\"present\":false"))
  assert_false(output.contains("private-message"))
  assert_false(output.contains("UNRELATED"))
  assert_eq(@json.parse(output).stringify(), output)
  assert_eq(
    project
    .explain_binding(policy, target="prod", service="api", key="TOKEN")
    .to_json()
    .stringify(),
    output,
  )
  let missing_base = policy.replace(old="\"BASE\":\"nonempty\",", new="")
  let failed = project.explain_binding(
    missing_base,
    target="prod",
    service="api",
    key="TOKEN",
  )
  assert_true(
    failed.to_json().stringify().contains("\"branch\":\"required-unavailable\""),
  )
  assert_eq(failed.binding.findings().map(finding => finding.code), [
    "required-reference", "empty-container-binding",
  ])
}

///|
test "YAML explanation records skipped branches and keeps a missing override effective" {
  let project = @audit.load_compose_yaml([
    {
      file: "base.yaml",
      text: "services: {api: {environment: {TOKEN: '${SWITCH:+${UNVISITED:?hidden}}'}}}",
    },
    { file: "override.yaml", text: "services: {api: {environment: [TOKEN]}}", },
  ])
  let policy =
    #|{"targets":{"prod":{"host":{"SWITCH":"empty"},"files":{}}},"required":{"api":["TOKEN"]}}
  let trace = project.explain_binding(
    policy,
    target="prod",
    service="api",
    key="TOKEN",
  )
  let output = trace.to_json().stringify()
  assert_eq(trace.binding.state, "missing")
  assert_eq(trace.binding.steps()[1].origin, "host")
  assert_true(output.contains("\"branch\":\"alternate-skipped\""))
  assert_true(output.contains("\"file\":\"override.yaml\",\"line\":1"))
  assert_true(output.contains("UNVISITED"))
  assert_false(output.contains("hidden"))
  assert_eq(trace.binding.findings().map(finding => finding.code), [
    "required-reference", "missing-container-binding",
  ])
}

///|
test "YAML explanation locates unknown file inventories and retains missing-file findings" {
  let project = @audit.load_compose_yaml([
    {
      file: "base.yaml",
      text: "services:\n  api:\n    env_file: required.env\n",
    },
  ])
  let unknown =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{}}
  try
    project.explain_binding(unknown, target="prod", service="api", key="TOKEN")
  catch {
    @audit.InputError(location, _) =>
      assert_true(location.has_prefix("base.yaml:3:"))
  } noraise {
    _ => fail("missing env-file inventory accepted")
  }
  let absent =
    #|{"targets":{"prod":{"host":{},"files":{"required.env":null}}},"required":{}}
  let trace = project.explain_binding(
    absent,
    target="prod",
    service="api",
    key="TOKEN",
  )
  assert_true(trace.binding.steps().is_empty())
  assert_eq(trace.binding.state, "missing")
  assert_eq(trace.binding.findings().map(finding => finding.code), [
    "missing-required-env-file",
  ])
  assert_true(
    trace.to_json().stringify().contains("\"required\":true,\"present\":false"),
  )
}
