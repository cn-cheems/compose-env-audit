///|
test "project precedence and redaction" {
  let ctx = @audit.resolve_project_env(
    [
      { file: ".env", text: "A=private\nB=$A\nC=\n", },
      { file: "prod", text: "C=ok\nD=$C\n", },
    ],
    lookup=name => if name == "A" { Some("") } else { None },
  )
  assert_eq(
    ctx.inventory().stringify(),
    "{\"A\":\"empty\",\"B\":\"empty\",\"C\":\"nonempty\",\"D\":\"nonempty\"}",
  )
  assert_false(ctx.to_json().stringify().contains("private"))
}

///|
test "library, alias merge order and locations" {
  let project = @audit.load_compose_bundle(
    [
      {
        file: "main",
        text: "services: {api: {extends: {file: lib, service: shared}, environment: {LOCAL: yes}}}",
      },
    ],
    libraries=[
      {
        file: "lib",
        text: "x-a: &a {A: '$ONE', B: '$TWO'}\nx-b: &b {A: '$OTHER'}\nservices: {shared: {environment: {<<: [*a,*b], B: ok}}}",
      },
    ],
  )
  assert_eq(project.inventory_plan().host_names_json().stringify(), "[\"ONE\"]")
  assert_eq(
    project.location("/layers/0/services/api/extends/1/environment/A").unwrap().file,
    "lib",
  )
}

///|
test "extends cycle fails" {
  try
    @audit.load_compose_yaml([
      { file: "main", text: "services: {a: {extends: b}, b: {extends: a}}", },
    ])
  catch {
    @audit.InputError(_, msg) => assert_true(msg.contains("cyclic"))
  } noraise {
    _ => fail("cycle")
  }
}
