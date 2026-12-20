///|
let assemble_usage : String = "       compose-env-audit assemble-yaml POLICY.json TARGET [--env-file FILE ...] BASE.yaml [OVERRIDE.yaml ...]"

///|
async fn read_assembly_env(path : String) -> String? {
  try {
    guard @fs.kind(path) == Regular else {
      raise @audit.InputError(path, "expected a regular env file")
    }
    Some(read_input(path))
  } catch {
    @os_error.OSError(_, ..) as error if error.is_ENOENT() => None
    error => raise error
  }
}

///|
async fn run_assemble_yaml(
  policy_path : String,
  target : String,
  paths : ArrayView[String],
) -> Int32 {
  let mut start = 0
  let sources = []
  while paths.get(start) == Some("--env-file") {
    guard paths.get(start + 1) is Some(file) else {
      raise @audit.InputError("arguments", "missing project env path")
    }
    sources.push(@audit.ComposeSource::{ file, text: read_input(file), })
    start += 2
  }
  let paths = paths[start:]
  let project = read_yaml_project(paths)
  let environment = @audit.resolve_project_env(sources, lookup=@env.get_env_var)
  let policy = read_file_or_stdin(policy_path)
  let base = @path.Path(paths[0]).dirname()
  let files : Map[String, String?] = Map([])
  let mut units = 0
  for name in project.env_file_paths(policy, target~) {
    guard !name.contains("\u{0000}") else {
      raise @audit.InputError("env-file", "NUL in env-file path")
    }
    let declared = @path.Path(name)
    let path = if declared.is_absolute() {
      declared
    } else {
      base.join(declared)
    }
    let input = read_assembly_env(path.to_string())
    units += input.map(text => text.length()).unwrap_or(0)
    guard units <= 4194304 else {
      raise @audit.InputError(
        path.to_string(),
        "env-file inputs exceed 4194304 code units",
      )
    }
    files[name] = input
  }
  let updated = environment.assemble(
    project,
    policy,
    target~,
    files~,
    lookup=@env.get_env_var,
  )
  write_document(updated)
  0
}
