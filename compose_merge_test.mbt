///|
fn merge_project(
  layers : Array[String],
  library? : String,
) -> @audit.YamlProject raise @audit.InputError {
  let libraries : Array[@audit.ComposeSource] = match library {
    None => []
    Some(text) => [{ file: "shared.yaml", text, }]
  }
  @audit.load_compose_bundle(
    layers.mapi((i, text) => { file: "layer" + i.to_string() + ".yaml", text, }),
    libraries~,
  )
}

///|
/// The state of each `service.KEY`, as `prod` would receive it.
fn merged_states(
  project : @audit.YamlProject,
  bindings : Array[(String, String)],
  host~ : String = "{}",
  files~ : String = "{}",
) -> Array[String] raise @audit.InputError {
  let policy = "{\"targets\":{\"prod\":{\"host\":" +
    host +
    ",\"files\":" +
    files +
    "}},\"required\":{}}"
  bindings.map(binding => {
    let (service, key) = binding
    project.explain_binding(policy, target="prod", service~, key~).binding.state
  })
}

///|
fn merge_failure(
  layers : Array[String],
  library? : String,
) -> (String, String) raise {
  try merge_project(layers, library?) catch {
    @audit.InputError(location, reason) => (location, reason)
  } noraise {
    _ => fail("invalid Compose input was accepted")
  }
}

///|
let two_files : String =
  #|{"a.env":{"TOKEN":"nonempty"},"b.env":{"TOKEN":"empty"}}

///|
test "a repeated env file keeps its first position" {
  let base = "services: {api: {env_file: [a.env, b.env, a.env]}}"
  let repeated = "services: {api: {env_file: [a.env]}}"
  for layers in [[base], [base, repeated], [base, base]] {
    assert_eq(
      merged_states(merge_project(layers), [("api", "TOKEN")], files=two_files),
      ["empty"],
    )
  }
  let json =
    #|{"services":{"api":{"env_file":["a.env","b.env","a.env"]}}}
  let policy = "{\"targets\":{\"prod\":{\"host\":{},\"files\":" +
    two_files +
    "}},\"required\":{\"api\":[\"TOKEN\"]}}"
  assert_eq(@audit.audit_snapshot(json, policy).findings().map(f => f.code), [
    "empty-container-binding",
  ])
}

///|
test "a repeated env file takes the later options" {
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{"a.env":null}}},"required":{}}
  let base = "services: {api: {env_file: a.env}}"
  let optional = "services: {api: {env_file: [{path: a.env, required: false}]}}"
  assert_true(merge_project([base, optional]).check(policy).passed())
  assert_eq(
    merge_project([optional, base]).check(policy).findings().map(f => f.pointer),
    ["/layers/1/services/api/env_file"],
  )
}

///|
test "an entry directive needs a single earlier map" {
  let reset = "services: {api: {environment: {SECRET: !reset null}}}"
  let map = "services: {api: {environment: {SECRET: x}}}"
  let list = "services: {api: {environment: [SECRET=x]}}"
  let other = "services: {api: {environment: {OTHER: x}}}"
  for
    (layers, state) in [
      ([map, reset], "missing"),
      ([list, reset], "nonempty"),
      ([map, other, reset], "nonempty"),
      ([map, reset, reset], "missing"),
    ] {
    assert_eq(merged_states(merge_project(layers), [("api", "SECRET")]), [state])
  }
}

///|
test "directives of a parent leave earlier files alone" {
  let base =
    #|services:
    #|  api: {environment: {KEEP: x}, env_file: a.env}
  let overlay =
    #|services:
    #|  shared: {environment: !override {ADDED: x}, env_file: !override [b.env]}
    #|  api: {extends: shared}
  assert_eq(
    merged_states(
      merge_project([base, overlay]),
      [("api", "KEEP"), ("api", "ADDED"), ("api", "TOKEN")],
      files=two_files,
    ),
    ["nonempty", "nonempty", "empty"],
  )
}

///|
test "an intermediate parent cannot carry directives" {
  let stack =
    #|services:
    #|  root: {environment: {A: x}}
    #|  middle:
    #|    extends: root
    #|    environment: !reset {}
    #|  api: {extends: middle}
  let (location, reason) = merge_failure([stack])
  assert_eq(location, "layer0.yaml:4:5")
  assert_true(reason.contains("intermediate parent"))
  // A parent read from another file is resolved on its own first.
  let library =
    #|services:
    #|  root: {environment: {A: x, B: x}}
    #|  middle: {extends: root, environment: {A: !reset null}}
  let project = merge_project(
    ["services: {api: {extends: {file: shared.yaml, service: middle}}}"],
    library~,
  )
  assert_eq(merged_states(project, [("api", "A"), ("api", "B")]), [
    "missing", "nonempty",
  ])
}

///|
test "directives remove services and still check their interpolation" {
  let base =
    #|services:
    #|  api: {environment: {A: x}, env_file: a.env}
    #|  debug: {environment: {TOKEN: "${DEBUG_TOKEN:?set it}"}}
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{"api":["B"]}}
  for
    overlay in [
      "services:\n  api: !override {environment: {B: x}}\n  debug: !reset null",
      "services: !override {api: {environment: {B: x}}}",
    ] {
    let project = merge_project([base, overlay])
    assert_eq(project.env_file_paths(policy, target="prod"), [])
    assert_eq(merged_states(project, [("api", "A"), ("api", "B")]), [
      "missing", "nonempty",
    ])
    assert_eq(
      project.check(policy).findings().map(f => (f.service, f.code, f.pointer)),
      [
        (
          "debug", "required-reference", "/layers/0/services/debug/environment/TOKEN",
        ),
      ],
    )
  }
  let (_, reason) = merge_failure([base, "services: !reset {}"])
  assert_true(reason.contains("no services remain"))
}

///|
test "directives change profiles and dependencies" {
  let base =
    #|services:
    #|  api: {depends_on: [db, cache]}
    #|  db: {profiles: [data], environment: {A: x}}
    #|  cache: {profiles: [data]}
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{},"services":["api"]}},"required":{"db":["MISSING"]}}
  let open =
    #|services:
    #|  db: {profiles: !reset []}
    #|  api: {depends_on: {cache: !reset null}}
  assert_eq(
    merge_project([base, open]).check(policy).findings().map(f => f.service),
    ["db"],
  )
  let independent = "services: {api: {depends_on: !reset [db]}}"
  assert_true(merge_project([base, independent]).check(policy).passed())
  let replaced = "services: {api: {depends_on: !override [db]}, db: {profiles: !override [x]}}"
  try merge_project([base, replaced]).check(policy) catch {
    @audit.InputError(location, reason) => {
      assert_eq(location, "layer1.yaml:1:41")
      assert_true(reason.contains("disabled by the active profiles"))
    }
  } noraise {
    _ => fail("a disabled dependency was accepted")
  }
}

///|
test "directives inside an override value are rejected" {
  let base = "services: {api: {environment: {A: x}}}"
  let (location, reason) = merge_failure([
    base, "services: {api: {environment: !override {A: !reset null}}}",
  ])
  assert_eq(location, "layer1.yaml:1:52")
  assert_true(reason.contains("ignores directives"))
}

///|
test "blank fields and empty files keep earlier declarations" {
  let base =
    #|services:
    #|  api: {environment: {A: x}, env_file: b.env, depends_on: [db]}
    #|  db: {}
  let blank =
    #|services:
    #|  api:
    #|    environment:
    #|    env_file:
    #|    depends_on:
    #|  db:
  for overlay in [blank, "", "# nothing to override\n", "\u{feff}" + blank] {
    assert_eq(
      merged_states(
        merge_project(["\u{feff}" + base, overlay]),
        [("api", "A"), ("api", "TOKEN")],
        files=two_files,
      ),
      ["nonempty", "empty"],
    )
  }
  assert_eq(merge_failure([blank]).0, "layer0.yaml:3:5")
  let (location, reason) = merge_failure(["services: {api: {environment: }}"])
  assert_eq(location, "layer0.yaml:1:18")
  assert_true(reason.contains("earlier declaration"))
}

///|
test "container keys may contain dots and hyphens" {
  let project = merge_project([
    "services: {search: {environment: [discovery.type=single, X-Trace], env_file: a.env}}",
  ])
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{"a.env":{"node.name":"empty"}}}},"required":{"search":["discovery.type","node.name"]}}
  assert_eq(project.check(policy).findings().map(f => (f.key, f.code)), [
    ("node.name", "empty-container-binding"),
  ])
  assert_eq(
    @audit.inventory_from_env_file("node.name=\nxpack.ml-enabled: no\n").stringify(),
    "{\"node.name\":\"empty\",\"xpack.ml-enabled\":\"nonempty\"}",
  )
  assert_eq(
    @audit.inventory_from_raw_env("node.name=es").stringify(),
    "{\"node.name\":\"nonempty\"}",
  )
  let rules = @audit.parse_rules(
    "{\"rules\":[{\"id\":\"mode\",\"key\":\"discovery.*\",\"require\":\"nonempty\"}]}",
  )
  let healthy = policy.replace(old="\"empty\"", new="\"nonempty\"")
  assert_true(project.check_rules(healthy, rules).passed())
}

///|
test "braces in operands follow the Compose scanner" {
  let host =
    #|{"OFF":"empty"}
  for
    (value, state) in [
      ("${OFF-{}}", "empty"),
      ("${OFF:-{}}", "nonempty"),
      ("${OFF?need {X} set}", "empty"),
      ("${GONE-{}}", "nonempty"),
      ("${OFF}}", "nonempty"),
    ] {
    let project = merge_project([
      "services: {api: {environment: {A: '" + value + "'}}}",
    ])
    assert_eq(merged_states(project, [("api", "A")], host~), [state])
  }
}

///|
test "flow collections accept the layouts Compose accepts" {
  let text =
    #|services:
    #|  api:
    #|    environment: [
    #|      "A=x",
    #|      "B="
    #|    ]
    #|    env_file: a.env
    #|  worker:
    #|    environment: {
    #|    "A": "first
    #|  second",
    #|    B: "$MISSING"
    #|    }
  let project = merge_project([text])
  assert_eq(
    merged_states(
      project,
      [("api", "A"), ("api", "B"), ("worker", "A"), ("worker", "B")],
      files=two_files,
    ),
    ["nonempty", "empty", "nonempty", "empty"],
  )
  let at = pointer => {
    let location = project.location("/layers/0/services/" + pointer).unwrap()
    (location.line, location.column)
  }
  assert_eq(at("api/environment/1"), (5, 7))
  assert_eq(at("api/env_file"), (7, 15))
  assert_eq(at("worker/environment/B"), (12, 5))
}

///|
test "scalar types and chomping match Compose" {
  let text =
    #|services:
    #|  api:
    #|    environment:
    #|      TEXT: !!str
    #|      NONE: !!null null
    #|      COUNT: !!int 3
    #|      QUOTED: "2024-01-31"
    #|      BLOCK: |
  let keys = ["TEXT", "NONE", "COUNT", "QUOTED", "BLOCK"].map(key => {
    ("api", key)
  })
  assert_eq(merged_states(merge_project([text + "\n"]), keys), [
    "empty", "missing", "nonempty", "nonempty", "empty",
  ])
  let (location, reason) = merge_failure([
    "services: {api: {environment: {DAY: 2024-01-31}}}",
  ])
  assert_eq(location, "layer0.yaml:1:37")
  assert_true(reason.contains("dates"))
}
