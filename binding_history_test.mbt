///|
let history_policy =
  #|{"targets":{"blue":{"host":{},"files":{}}},"required":{}}

///|
let history_sources =
  #|{"shell":{"INPUT":"nonempty"},"project":[],"files":{}}

///|
test "plain scalar spellings preserve mixed case literals in rules" {
  let rule_text =
    #|{"rules":[{"id":"no-route","service":"edge","key":"ROUTE","require":"absent"}]}
  let rules = @audit.parse_rules(rule_text)
  for
    token in [
      "nUlL", "NuLL", "NulL", "'null'", "'~'", "false", "0", "null", "Null", "NULL",
      "~", "",
    ] {
    let app = @audit.load_compose_yaml([
      {
        file: "site.yml",
        text: "services:\n  edge:\n    environment:\n      ROUTE: " +
        token +
        "\n",
      },
    ])
    let missing = ["null", "Null", "NULL", "~", ""].contains(token)
    assert_eq(app.check_rules(history_policy, rules).passed(), missing)
  }
}

///|
test "each layer keeps its own state when a later layer wins" {
  let app = @audit.load_compose_yaml([
    {
      file: "base.yml",
      text: "services: {edge: {environment: {ROUTE: $INPUT, INPUT: null}}}",
    },
    {
      file: "override.yml",
      text: "services: {edge: {environment: {ROUTE: '', INPUT: ''}}}",
    },
  ])
  let graph = app.source_graph(
    history_policy,
    target="blue",
    inputs=history_sources,
  )
  guard graph is { "nodes": Array(nodes), .. } else { fail("missing graph") }
  assert_eq(nodes.length(), 5)
  for i in [1, 2] {
    assert_true(
      nodes[i] is { "reads": [0], "state": "nonempty", "effective": false, .. },
    )
    assert_true(
      nodes[i + 2] is { "reads": [], "state": "empty", "effective": true, .. },
    )
  }
}

///|
test "reset keeps the load dependency without shadowing a file binding" {
  let base =
    #|services: {edge: {env_file: values.env, environment: {ROUTE: '${INPUT:?missing}'}}}
  let inputs =
    #|{"shell":{"INPUT":"nonempty"},"project":[],"files":{"values.env":"ROUTE=\nEND=$ROUTE"}}
  for clear in ["!reset {}", "{ROUTE: !reset null}"] {
    let app = @audit.load_compose_yaml([
      { file: "base.yml", text: base, },
      {
        file: "clear.yml",
        text: "services: {edge: {environment: " + clear + "}}",
      },
    ])
    let graph = app.source_graph(history_policy, target="blue", inputs~)
    assert_true(
      graph
      is {
        "nodes": [
          _,
          {
            "service": "edge",
            "key": "ROUTE",
            "effective": false,
            "reads": [0],
            ..
          },
          { "effective": true, "state": "empty", .. },
          { "reads": [2], "state": "empty", .. },
        ],
        ..
      },
    )
  }
}

///|
test "inactive profiles trace only load checks without opening their files" {
  let yaml =
    #|services:
    #|  edge: {image: alpine}
    #|  monitor:
    #|    profiles: [ops]
    #|    env_file: hidden.env
    #|    environment: {LABEL: '$UNUSED', URL: '${ALT:-${INPUT:?missing}}'}
  let app = @audit.load_compose_yaml([{ file: "services.yml", text: yaml, }])
  let scenario =
    #|{"scope":"shell","op":"unset","key":"INPUT"}
  let report = app.simulate_sources(
    history_policy,
    target="blue",
    inputs=history_sources,
    scenario~,
  )
  assert_false(report.passed())
  assert_true(
    report.to_json()
    is {
      "graph_before": {
        "nodes": [
          _,
          {
            "scope": "load-check",
            "state": "nonempty",
            "service": "monitor",
            "effective": false,
            "key": "URL",
            "reads": [0],
            ..
          },
        ],
        ..
      },
      "graph_after": {
        "nodes": [
          { "key": "INPUT", "state": "missing", .. },
          { "scope": "load-check", "reads": [0], "state": "missing", .. },
        ],
        ..
      },
      "introduced": [{ "code": "required-reference", "service": "monitor", .. }],
      "changed_services": [],
      ..
    },
  )
}
