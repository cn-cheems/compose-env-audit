///|
test "assembly captures host and file references and preserves other deployment targets" {
  let base : @audit.ComposeSource = {
    file: "base.yaml",
    text: "services:\n  app:\n    environment: {SETTING: example, DIRECT: '$HOST'}\n    env_file: [{path: base.env, format: raw}, next.env]\n  ignored:\n    env_file: ignored.env\n",
  }
  let override_file : @audit.ComposeSource = {
    file: "deploy/prod.yaml",
    text: "services: {app: {env_file: [{path: optional.env, required: false}]}}",
  }
  let project = @audit.load_compose_yaml([base, override_file])
  let policy =
    #|{"targets":{"prod":{"host":{"STALE":"nonempty"},"files":{},"services":["app"]},"stage":{"host":{"KEEP":"empty"},"files":{}}},"required":{"app":["DIRECT","NEXT","FROM_SERVICE","FILE_ONLY"]}}
  assert_eq(project.env_file_paths(policy, target="prod"), [
    "base.env", "next.env", "optional.env",
  ])
  let files : Map[String, String?] = {
    "base.env": Some("EARLIER=available\n"),
    "next.env": Some(
      "NEXT=${EARLIER:-}\nFROM_SERVICE=${SETTING:-}\nFILE_ONLY=${ONLY_FILE:?required}\n",
    ),
    "optional.env": None,
  }
  let observed = []
  let updated = project.assemble_policy(policy, target="prod", files~, lookup=name => {
    observed.push(name)
    if name == "HOST" || name == "ONLY_FILE" {
      Some("never-emit-this")
    } else {
      None
    }
  })
  assert_eq(observed, ["HOST", "EARLIER", "SETTING", "ONLY_FILE"])
  assert_false(updated.contains("never-emit-this"))
  assert_false(updated.contains("STALE"))
  assert_true(
    updated.contains(
      "\"prod\":{\"host\":{\"HOST\":\"nonempty\",\"ONLY_FILE\":\"nonempty\"}",
    ),
  )
  assert_true(
    updated.contains("\"stage\":{\"host\":{\"KEEP\":\"empty\"},\"files\":{}}"),
  )
  assert_true(updated.contains("\"optional.env\":null"))
  let production_only = updated.replace_all(
    old=",\"stage\":{\"host\":{\"KEEP\":\"empty\"},\"files\":{}}",
    new="",
  )
  assert_true(project.check(production_only).passed())
}

///|
test "assembly records a missing required file and rejects conflicting shared file inventories" {
  let project = @audit.load_compose_yaml([
    {
      file: "base.yaml",
      text: "services: {one: {environment: {SOURCE: first}, env_file: same.env}, two: {environment: {SOURCE: ''}, env_file: same.env}}",
    },
  ])
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{}}
  let captured = project.assemble_policy(
    policy,
    target="prod",
    files={ "same.env": None },
    lookup=_ => None,
  )
  assert_eq(project.check(captured).findings().map(finding => finding.code), [
    "missing-required-env-file", "missing-required-env-file",
  ])
  try
    project.assemble_policy(
      policy,
      target="prod",
      files={ "same.env": Some("OUTPUT=${SOURCE}") },
      lookup=_ => None,
    )
  catch {
    @audit.InputError(location, reason) => {
      assert_true(location.has_prefix("base.yaml:"))
      assert_true(reason.contains("resolves differently"))
    }
  } noraise {
    _ => fail("incompatible shared file states were accepted")
  }
}
