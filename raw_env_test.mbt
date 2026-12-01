///|
test "raw inventory preserves availability across raw syntax and round trips" {
  let raw = "\u{feff}  # setup\r\n\tZ_SECRET=${DEMO}=remaining # literal\r\n A_EMPTY=\r\nB_QUOTED=\"\"\nC_SPACE= \n"
  let expected =
    #|{"A_EMPTY":"empty","B_QUOTED":"nonempty","C_SPACE":"nonempty","Z_SECRET":"nonempty"}
  let inventory = @audit.inventory_from_raw_env(raw)
  assert_eq(inventory.stringify(), expected)
  assert_eq(@json.parse(expected).stringify(), expected)
  let reordered = "C_SPACE= \nB_QUOTED=\"\"\nZ_SECRET=different-value\nA_EMPTY="
  assert_eq(@audit.inventory_from_raw_env(reordered).stringify(), expected)
  let compose =
    #|{"services":{"db":{"env_file":[{"path":"raw.env","format":"raw"}]}}}
  let policy = "{\"targets\":{\"prod\":{\"host\":{},\"files\":{\"raw.env\":" +
    expected +
    "}}},\"required\":{\"db\":[\"A_EMPTY\",\"B_QUOTED\",\"C_SPACE\",\"Z_SECRET\"]}}"
  let report = @audit.audit(compose, compose, policy)
  assert_eq(report.findings().map(f => (f.key, f.code)), [
    ("A_EMPTY", "empty-container-binding"),
  ])
}

///|
test "raw inventory rejects ambiguous and malformed assignments without exposing values" {
  for
    invalid in [
      "GOOD=1\nBARE_NAME", "GOOD=1\nexport BAD=do-not-print", "GOOD=1\nGOOD=do-not-print",
      "GOOD=1\nBAD=do-not-print\u{0000}", "GOOD=1\nBAD=do-not-print\rmore",
    ] {
    try @audit.inventory_from_raw_env(invalid) catch {
      @audit.InputError(location, reason) => {
        assert_eq(location, "raw-env/line/2")
        assert_false(reason.contains("do-not-print"))
      }
    } noraise {
      _ => fail("invalid raw env file was accepted")
    }
  }
  let boundary = "K=" + "x".repeat(16382)
  assert_eq(
    @audit.inventory_from_raw_env(boundary).stringify(),
    "{\"K\":\"nonempty\"}",
  )
  try @audit.inventory_from_raw_env(boundary + "x") catch {
    @audit.InputError(location, _) => assert_eq(location, "raw-env/line/1")
  } noraise {
    _ => fail("overlong raw env line was accepted")
  }
  assert_eq(@audit.inventory_from_raw_env("# comment\r\n").stringify(), "{}")
}
