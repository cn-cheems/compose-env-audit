///|
test "transitive, conditional and cyclic dependencies" {
  let project = @audit.load_compose_yaml([
    {
      file: "main",
      text: "services: {api: {environment: {TOKEN: '$URL'}}, worker: {environment: {K: '${X:-$Y}'}}}",
    },
  ])
  let environment = @audit.resolve_project_env(
    [{ file: "prod", text: "A=$B\nB=$A\nHOST=$DNS\nURL=$HOST\n", }],
    lookup=_ => None,
  )
  let graph = project.dependency_graph(environment~)
  assert_eq(graph.cycles(), [["A", "B"]])
  assert_eq(graph.dependencies("URL"), ["HOST"])
  assert_eq(graph.dependents("DNS"), ["HOST"])
  assert_true(graph.impact(["DNS"]).stringify().contains("api"))
}

///|
test "incremental states match full snapshots" {
  let project = @audit.load_compose_yaml([
    {
      file: "main",
      text: "services: {api: {environment: {TOKEN: '$URL'}}, worker: {environment: {K: '${X:-$Y}'}}, db: {env_file: db.env}, off: {profiles: [ops], environment: {Z: '${Z:?err}'}}}",
    },
  ])
  let input =
    #|{"targets":{"prod":{"host":{"X":"nonempty"},"files":{"db.env":{"DB":"nonempty"}}}},"required":{"db":["DB"],"worker":["K"]}}
  let baseline = project.baseline(input)
  assert_eq(baseline.recheck(input, verify=true).reused, 4)
  for name in ["URL", "Y", "Z", "EXTRA"] {
    let modified = input.replace(
      old="\"X\":",
      new="\"" + name + "\":\"nonempty\",\"X\":",
    )
    let result = baseline.recheck(modified, verify=true)
    assert_eq(
      result.evaluated,
      if name == "Y" || name == "EXTRA" {
        0
      } else {
        1
      },
    )
  }
  for
    other in [
      input.replace(old="\"X\":\"nonempty\"", new=""),
      input.replace(old="nonempty", new="empty"),
      input.replace(old="\"DB\":\"nonempty\"", new=""),
      input.replace(old="\"host\":", new="\"profiles\":[\"ops\"],\"host\":"),
    ] {
    let _ = baseline.recheck(other, verify=true)
  }
}
