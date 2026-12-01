///|
let assembly_policy : String =
  #|{"targets":{"prod":{"host":{"OLD":"nonempty"},"files":{"base.env":{"TOKEN":"nonempty"}},"services":["api"],"required":{"api":["TOKEN"]}},"stage":{"host":{"OLD":"empty"},"files":{}}},"required":{"api":["TOKEN"]}}

///|
test "replace host inventory without changing target scope or requirements" {
  let inventory = @audit.inventory_from_host("[\"NEW\"]", lookup=_ => {
    Some("demo")
  })
  let updated = @audit.set_inventory(
    assembly_policy,
    inventory.stringify(),
    target="prod",
  )
  let expected = assembly_policy.replace(
    old="{\"OLD\":\"nonempty\"}",
    new="{\"NEW\":\"nonempty\"}",
  )
  assert_eq(@json.parse(updated), @json.parse(expected))
  assert_eq(
    @audit.set_inventory(updated, inventory.stringify(), target="prod"),
    updated,
  )
  let compose =
    #|{"services":{"api":{"environment":{"TOKEN":"${NEW:?required}"}}}}
  let report = @audit.audit_snapshot(compose, updated)
  assert_eq(report.findings().map(f => f.target), ["stage", "stage"])
}

///|
test "update an exact env-file entry and preserve sibling inventories" {
  let updated = @audit.set_inventory(
    assembly_policy,
    "{\"TOKEN\":\"unset\"}",
    target="prod",
    env_file="./local.env",
  )
  let removed = @audit.set_inventory(
    updated,
    "null",
    target="prod",
    env_file="./local.env",
  )
  assert_true(updated.contains("\"./local.env\":{\"TOKEN\":\"unset\"}"))
  assert_true(
    removed.contains(
      "\"base.env\":{\"TOKEN\":\"nonempty\"},\"./local.env\":null",
    ),
  )
  assert_eq(@json.parse(removed).stringify(), removed)
}

///|
test "reject invalid replacement states, unknown targets and invalid input policies" {
  for
    input in [
      (assembly_policy, "{\"TOKEN\":\"private-example\"}", "prod"),
      (assembly_policy, "{\"TOKEN\":\"unset\"}", "prod"),
      (assembly_policy, "{\"TOKEN\":\"nonempty\"}", "unknown"),
      ("{}", "{}", "prod"),
    ] {
    let (policy, inventory, target) = input
    try @audit.set_inventory(policy, inventory, target~) catch {
      @audit.InputError(_, reason) =>
        assert_false(reason.contains("private-example"))
    } noraise {
      _ => fail("invalid policy replacement was accepted")
    }
  }
  assert_eq(
    @audit.set_inventory(
      assembly_policy,
      "{\"OLD\":\"nonempty\"}",
      target="prod",
    ),
    assembly_policy,
  )
}
