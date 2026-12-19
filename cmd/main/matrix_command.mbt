///|
async fn run_matrix(policy : String, paths : ArrayView[String]) -> Int32 {
  let mut offset = 0
  let mut reference = None
  let mut allow = "[]"
  if paths.get(offset) == Some("--reference") {
    guard paths.get(offset + 1) is Some(name) else {
      raise @audit.InputError("arguments", "missing reference target")
    }
    reference = Some(name)
    offset += 2
  }
  if paths.get(offset) == Some("--allow") {
    guard paths.get(offset + 1) is Some(file) else {
      raise @audit.InputError("arguments", "missing allowances file")
    }
    allow = read_input(file)
    offset += 2
  }
  let report = read_yaml_project(paths[offset:]).matrix(
    read_input(policy),
    reference?,
    allow~,
  )
  write_document(report.to_json().stringify())
  if report.passed() {
    0
  } else {
    1
  }
}
