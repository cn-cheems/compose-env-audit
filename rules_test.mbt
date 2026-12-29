///|
let active_policy =
  #|{"targets":{"prod":{"host":{"ON":"nonempty"},"files":{}}},"required":{}}

///|
fn rule_project() -> @audit.YamlProject raise @audit.InputError {
  @audit.load_compose_yaml([
    {
      file: "main",
      text: "services: {api: {environment: {A: '$ON', B: '${OFF:-private}', C: null}}}",
    },
  ])
}

///|
test "warnings, conditionals and exclusive keys" {
  let project = rule_project()
  let warning =
    #|{"rules":[{"id":"warn","key":"B","forbid_literal":true,"severity":"warning"}]}
  let rules =
    #|{"rules":[{"id":"one","key":"A","conflicts_with":"B"},{"id":"two","key":"D","require":"nonempty","if_nonempty":"A"},{"id":"three","key":"B","forbid_default":true},{"id":"four","key":"C","forbid_source":"host"}]}
  let result = project.check_rules(active_policy, @audit.parse_rules(rules))
  assert_false(result.passed())
  let output = result.to_json().stringify()
  for
    code in [
      "mutually-exclusive", "default-declared", "forbidden-source", "require-nonempty",
    ] {
    assert_true(output.contains(code))
  }
  assert_false(output.contains("private"))
  assert_true(
    project.check_rules(active_policy, @audit.parse_rules(warning)).passed(),
  )
}

///|
test "reject invalid or contradictory requirements" {
  let project = rule_project()
  let bad = [
    (
      #|{"rules":[{"id":"a","key":"X","require":"nonempty"},{"id":"b","key":"X","require":"absent"}]}
    ),
    (
      #|{"rules":[{"id":"a","key":"X","require":"empty"}]}
    ),
    (
      #|{"rules":[{"id":"a","key":"X","require":"nonempty","bogus":false}]}
    ),
    (
      #|{"rules":[{"id":"a","key":"X","require":"nonempty","service":"typo"}]}
    ),
  ]
  for input in bad {
    try project.check_rules(active_policy, @audit.parse_rules(input)) catch {
      @audit.InputError(_, _) => ()
    } noraise {
      _ => fail("invalid rule accepted")
    }
  }
}
