///|
fn replay_app() -> @audit.YamlProject raise @audit.InputError {
  @audit.load_compose_yaml([
    { file: "app.yaml", text: "services: {app: {env_file: [a.env, b.env]}}", },
  ])
}

///|
let replay_policy =
  #|{"targets":{"prod":{"host":{},"files":{}}},"required":{"app":["TOKEN"]}}

///|
let replay_inputs =
  #|{"shell":{"HOST":"nonempty"},"project":[{"file":".env","text":"X=$HOST\n"}],"files":{"a.env":"MID=$X\n","b.env":"TOKEN=$MID\n"}}

///|
test "replay follows shell through project and ordered service files" {
  let app = replay_app()
  let graph = app.source_graph(
    replay_policy,
    target="prod",
    inputs=replay_inputs,
  )
  assert_true(
    graph
    is {
      "nodes": [
        { "key": "HOST", .. },
        { "key": "X", "reads": [0], .. },
        { "key": "MID", "reads": [1], .. },
        { "key": "TOKEN", "reads": [2], "effective": true, .. },
      ],
      ..
    },
  )
  for
    scenario in [
      (
        #|{"op":"unset","scope":"shell","key":"HOST"}
      ),
      (
        #|{"op":"empty","scope":"project","file":".env","key":"X"}
      ),
      (
        #|{"op":"remove-file","scope":"project","file":".env"}
      ),
      (
        #|{"op":"unset","scope":"file","file":"a.env","key":"MID"}
      ),
      (
        #|{"op":"remove-file","scope":"file","file":"b.env"}
      ),
    ] {
    let report = app.simulate_sources(
      replay_policy,
      target="prod",
      inputs=replay_inputs,
      scenario~,
    )
    assert_false(report.passed())
    assert_true(report.to_json() is { "changed_services": ["app"], .. })
  }
  assert_eq(
    graph,
    app.source_graph(replay_policy, target="prod", inputs=replay_inputs),
  )
}

///|
test "removing last multiline assignment restores previous value without removing next line" {
  let inputs =
    #|{"shell":{},"project":[],"files":{"a.env":"A=private-example\r\nA='one\ntwo'\nB=$A\n","b.env":"TOKEN=$B"}}
  let scenario =
    #|{"op":"unset","scope":"file","file":"a.env","key":"A"}
  let report = replay_app()
    .simulate_sources(replay_policy, target="prod", inputs~, scenario~)
    .to_json()
  assert_true(
    report
    is {
      "graph_after": {
        "nodes": [
          { "key": "A", .. },
          { "key": "B", "line": 4, "reads": [0], .. },
          { "key": "TOKEN", "reads": [1], .. },
        ],
        ..
      },
      "changes": [],
      ..
    },
  )
  assert_false(report.stringify().contains("private-example"))
}

///|
test "invalid replay does not poison next run" {
  let app = replay_app()
  for
    scenario in [
      "{}", "{\"op\":\"unset\",\"scope\":\"shell\",\"key\":\"UNKNOWN\"}", "{\"op\":\"unset\",\"scope\":\"shell\",\"key\":\"HOST\",\"extra\":1}",
    ] {
    try
      app.simulate_sources(
        replay_policy,
        target="prod",
        inputs=replay_inputs,
        scenario~,
      )
    catch {
      @audit.InputError(_, _) => ()
    } noraise {
      _ => fail("invalid request accepted")
    }
  }
  assert_true(
    app.source_graph(replay_policy, target="prod", inputs=replay_inputs)
    is { "nodes": [_, _, _, { "key": "TOKEN", .. }], .. },
  )
}

///|
test "raw values are opaque and inline shadows file output" {
  let app = @audit.load_compose_yaml([
    {
      file: "app.yaml",
      text: "services: {app: {environment: {TOKEN: $HOST}, env_file: [{path: a.env, format: raw}, b.env]}}",
    },
  ])
  let graph = app.source_graph(
    replay_policy,
    target="prod",
    inputs=replay_inputs,
  )
  assert_true(
    graph
    is {
      "nodes": [
        _,
        _,
        { "key": "TOKEN", "effective": true, .. },
        { "key": "MID", "reads": [], .. },
        { "key": "TOKEN", "effective": false, "reads": [3], .. },
      ],
      ..
    },
  )
}
