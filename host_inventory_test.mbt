///|
test "host inventory reads exactly the requested names and feeds snapshot audit" {
  let seen = []
  let inventory = @audit.inventory_from_host(
    "[\"B_TOKEN\",\"ABSENT\",\"A_EMPTY\"]",
    lookup=name => {
      seen.push(name)
      match name {
        "A_EMPTY" => Some("")
        "B_TOKEN" => Some("private-example")
        _ => None
      }
    },
  )
  assert_eq(seen, ["ABSENT", "A_EMPTY", "B_TOKEN"])
  let json = inventory.stringify()
  assert_eq(json, "{\"A_EMPTY\":\"empty\",\"B_TOKEN\":\"nonempty\"}")
  assert_eq(@json.parse(json).stringify(), json)
  let compose =
    #|{"services":{"app":{"environment":["A_EMPTY","B_TOKEN","ABSENT"]}}}
  let policy = "{\"targets\":{\"prod\":{\"host\":" +
    json +
    ",\"files\":{}}},\"required\":{\"app\":[\"A_EMPTY\",\"B_TOKEN\",\"ABSENT\"]}}"
  let report = @audit.audit_snapshot(compose, policy)
  assert_eq(report.findings().map(f => (f.key, f.code)), [
    ("ABSENT", "missing-container-binding"),
    ("A_EMPTY", "empty-container-binding"),
  ])
}

///|
test "host manifest rejects invalid input before performing any lookup" {
  let mut calls = 0
  fn lookup(_name : String) -> String? {
    calls += 1
    Some("private-example")
  }
  let too_many = "[" + "\"A\",".repeat(4096) + "\"B\"]"
  let long_name = "[\"" + "A".repeat(257) + "\"]"
  for
    invalid in [
      "{", "{}", "[\"OK\",17]", "[\"OK\",\"BAD-NAME\"]", "[\"OK\",\"OK\"]", too_many,
      long_name,
    ] {
    try @audit.inventory_from_host(invalid, lookup~) catch {
      @audit.InputError(location, reason) => {
        assert_true(location.has_prefix("host-names"))
        assert_false(reason.contains("private-example"))
      }
    } noraise {
      _ => fail("invalid host manifest accepted")
    }
  }
  assert_eq(calls, 0)
  assert_eq(@audit.inventory_from_host("[]", lookup~).stringify(), "{}")
  assert_eq(calls, 0)
  let boundary = "A".repeat(256)
  assert_eq(
    @audit.inventory_from_host("[\"" + boundary + "\"]", lookup~).stringify(),
    "{\"" + boundary + "\":\"nonempty\"}",
  )
  assert_eq(calls, 1)
}
