///|
test "plan classifies nested references without collecting escaped dollars or error messages" {
  let compose =
    #|{"services":{"app":{"environment":["PASSTHROUGH","VALUE=${PRIMARY:-${ALTERNATE+${SELECTED}}}","MUST=${REQUIRED:?${MESSAGE_ONLY}}","DOLLAR=$$${DIRECT}"],"env_file":[{"path":"./local.env","required":false,"format":"raw"},"./defaults.env"]}}}
  let plan = @audit.plan_inventory(compose)
  let names = plan.host_names_json().stringify()
  assert_eq(
    names, "[\"ALTERNATE\",\"DIRECT\",\"PASSTHROUGH\",\"PRIMARY\",\"REQUIRED\",\"SELECTED\"]",
  )
  let json = plan.to_json().stringify()
  assert_true(
    json.contains(
      "\"name\":\"SELECTED\",\"operator\":\"direct\",\"when\":[{\"name\":\"PRIMARY\",\"state\":\"unset-or-empty\"},{\"name\":\"ALTERNATE\",\"state\":\"set\"}]",
    ),
  )
  assert_true(
    json.contains("\"name\":\"REQUIRED\",\"operator\":\":?\",\"when\":[]"),
  )
  assert_true(
    json.contains(
      "\"path\":\"./local.env\",\"required\":false,\"format\":\"raw\"",
    ),
  )
  assert_true(
    json.contains(
      "\"path\":\"./defaults.env\",\"required\":true,\"format\":\"default\"",
    ),
  )
  assert_false(json.contains("MESSAGE_ONLY"))
  assert_eq(@json.parse(json).stringify(), json)
  assert_eq(
    @audit.inventory_from_host(names, lookup=_ => Some("synthetic")).stringify(),
    "{\"ALTERNATE\":\"nonempty\",\"DIRECT\":\"nonempty\",\"PASSTHROUGH\":\"nonempty\",\"PRIMARY\":\"nonempty\",\"REQUIRED\":\"nonempty\",\"SELECTED\":\"nonempty\"}",
  )
}

///|
test "YAML plan tracks source locations and earlier interpolation but skips shadowed pass-through" {
  let base : @audit.ComposeSource = {
    file: "base.yaml",
    text: "services:\n  web:\n    environment:\n      STALE:\n      VALUE: ${BASE:?need it}\n    env_file: ./base.env\n",
  }
  let over : @audit.ComposeSource = {
    file: "over.yaml",
    text: "services:\n  web:\n    environment:\n      - STALE=literal\n      - VALUE=${ROTATED-}\n    env_file: ./over.env\n",
  }
  let project = @audit.load_compose_yaml([base, over])
  let plan = project.inventory_plan()
  assert_eq(plan.host_names_json().stringify(), "[\"BASE\",\"ROTATED\"]")
  let output = plan.to_json().stringify()
  assert_true(
    output.contains(
      "\"pointer\":\"/layers/1/services/web/environment/1\",\"location\":{\"file\":\"over.yaml\",\"line\":5,",
    ),
  )
  assert_true(
    output.contains(
      "\"pointer\":\"/layers/0/services/web/env_file\",\"location\":{\"file\":\"base.yaml\",\"line\":6,",
    ),
  )
  assert_false(output.contains("literal"))
  assert_eq(project.inventory_plan().to_json().stringify(), output)
}

///|
test "inventory plan fails clearly if a name cannot be passed to host capture" {
  let compose = "{\"services\":{\"app\":{\"environment\":[\"VALUE=$" +
    "A".repeat(257) +
    "\"]}}}"
  try @audit.plan_inventory(compose) catch {
    @audit.InputError(pointer, reason) => {
      assert_eq(pointer, "/services/app/environment/0")
      assert_true(reason.contains("256"))
    }
  } noraise {
    _ => fail("unusable inventory capture name accepted")
  }
  assert_eq(
    @audit.plan_inventory("{\"services\":{}}").host_names_json().stringify(),
    "[]",
  )
}
