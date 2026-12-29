// Independent availability oracle for the two default operators.
// The second parse starts from an explicitly edited document, not the
// simulation engine's intermediate inventory.

///|
test "seed 173: replay equals fresh resolution across 96 ordered inputs" {
  let app = replay_app()
  let mut seed = 173
  for i in 0..<96 {
    seed = seed * 48271 % 32749
    let colon = seed % 2 == 0
    let fallback = seed % 3 == 0
    let initial = ["", "X=", "X=private-marker"][seed % 3]
    let remove = i % 2 == 0
    let edited = if remove { "" } else { "X=" }
    let alt = if fallback { "safe" } else { "" }
    let op = if colon { ":-" } else { "-" }
    fn snapshot(line : String) -> String {
      let first = ["F=", alt, "\n", line, "\nMID=$", "{X", op, "$F}\n"].join("")
      Json::object({
        "shell": Json::object({}),
        "project": Json::array([]),
        "files": Json::object({
          "a.env": Json::string(first),
          "b.env": Json::string("TOKEN=$MID"),
        }),
      }).stringify()
    }
    let inputs = snapshot(
      if initial == "" {
        "X=private-marker"
      } else {
        initial
      },
    )
    let scenario = Json::object({
      "op": Json::string(if remove { "unset" } else { "empty" }),
      "scope": Json::string("file"),
      "file": Json::string("a.env"),
      "key": Json::string("X"),
    }).stringify()
    let report = app
      .simulate_sources(replay_policy, target="prod", inputs~, scenario~)
      .to_json()
    let expected = app.source_graph(
      replay_policy,
      target="prod",
      inputs=snapshot(edited),
    )
    guard report is Object(fields) else { fail("missing report") }
    assert_eq(fields["graph_after"], expected)
    guard expected is { "nodes": Array(nodes), .. } else {
      fail("missing nodes")
    }
    let present = fallback && (colon || remove)
    assert_eq(nodes[nodes.length() - 1] is { "state": "nonempty", .. }, present)
    assert_eq(
      expected.stringify(),
      app
      .source_graph(replay_policy, target="prod", inputs=snapshot(edited))
      .stringify(),
    )
    assert_false(report.stringify().contains("private-marker"))
    assert_eq(@json.parse(report.stringify()), report)
  }
}

///|
test "strict documents and a skipped fallback" {
  let app = replay_app()
  for
    inputs in [
      "{",
      "{}",
      (
        #|{"project":[],"shell":{},"files":{"a.env":"X='bad","b.env":null}}
      ),
      (
        #|{"project":[],"shell":{},"files":{"a.env":"","b.env":null,"extra":null}}
      ),
      (
        #|{"project":[],"shell":{},"files":{"a.env":"","a.env":"","b.env":null}}
      ),
    ] {
    try app.source_graph(replay_policy, target="prod", inputs~) catch {
      @audit.InputError(_, _) => ()
    } noraise {
      _ => fail("bad input accepted")
    }
  }
  let inputs =
    #|{"project":[],"shell":{},"files":{"a.env":"A=x\nA=$A","b.env":"TOKEN=${A:-$SKIP}"}}
  let graph = app.source_graph(replay_policy, target="prod", inputs~)
  assert_true(
    graph
    is {
      "nodes": [
        { "effective": false, .. },
        { "reads": [0], .. },
        { "reads": [1], .. },
      ],
      ..
    },
  )
}
