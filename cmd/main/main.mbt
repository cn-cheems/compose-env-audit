///|
async fn read_input(path : String) -> String {
  let file = @fs.open(path, mode=ReadOnly)
  defer file.close()
  guard file.kind() == Regular && file.size() <= 4194304L else {
    raise @audit.InputError(path, "expected a regular file of at most 4 MiB")
  }
  decode_input(file, path)
}

///|
async fn[R : @io.Reader] decode_input(reader : R, path : String) -> String {
  let bytes : Array[Byte] = []
  while reader.read_some(max_len=65536) is Some(chunk) {
    guard bytes.length() + chunk.length() <= 4194304 else {
      raise @audit.InputError(path, "input exceeds 4 MiB")
    }
    for byte in chunk {
      bytes.push(byte)
    }
  }
  @utf8.decode(Bytes::from_array(bytes)) catch {
    _ => raise @audit.InputError(path, "expected UTF-8 input")
  }
}

///|
async fn read_file_or_stdin(path : String) -> String {
  if path == "-" {
    decode_input(@stdio.stdin, "stdin")
  } else {
    read_input(path)
  }
}

///|
let usage : String = "Usage: compose-env-audit BEFORE.json AFTER.json POLICY.json [--before-policy OLD_POLICY.json] [--regressions-only] [--delta]"

///|
let explain_usage : String = "       compose-env-audit explain COMPOSE.json POLICY.json TARGET SERVICE KEY"

///|
let raw_env_usage : String = "       compose-env-audit inventory-raw FILE.env"

///|
let host_inventory_usage : String = "       compose-env-audit inventory-host NAMES.json|-"

///|
let set_inventory_usage : String = "       compose-env-audit set-inventory POLICY.json TARGET INVENTORY.json|- [--env-file PATH]"

///|
// Keep the newline for line-oriented consumers when it fits in the reader's
// document budget. An exact-limit payload must survive an unmodified pipe.
async fn write_document(text : String) -> Unit {
  @stdio.stdout.write(if text.length() == 1048576 { text } else { text + "\n" })
}

///|
async fn run_set_inventory(
  policy : String,
  target : String,
  inventory : String,
  env_file? : String,
) -> Int32 {
  let policy = read_input(policy)
  let inventory = read_file_or_stdin(inventory)
  let updated = @audit.set_inventory(policy, inventory, target~, env_file?)
  write_document(updated)
  0
}

///|
async fn run_host_inventory(path : String) -> Int32 {
  let inventory = @audit.inventory_from_host(
    read_file_or_stdin(path),
    lookup=@env.get_env_var,
  )
  write_document(inventory.stringify())
  0
}

///|
let snapshot_usage : String = "       compose-env-audit check COMPOSE.json POLICY.json|-"

///|
async fn run_check(compose : String, policy : String) -> Int32 {
  let report = @audit.audit_snapshot(
    read_input(compose),
    read_file_or_stdin(policy),
  )
  @stdio.stdout.write(report.to_json().stringify() + "\n")
  if report.passed() {
    0
  } else {
    1
  }
}

///|
async fn run_raw_inventory(path : String) -> Int32 {
  let inventory = @audit.inventory_from_raw_env(read_input(path))
  write_document(inventory.stringify())
  0
}

///|
async fn run_explain(
  compose : String,
  policy : String,
  target : String,
  service : String,
  key : String,
) -> Int32 {
  let trace = @audit.explain_binding(
    read_input(compose),
    read_input(policy),
    target~,
    service~,
    key~,
  )
  @stdio.stdout.write(trace.to_json().stringify() + "\n")
  0
}

///|
async fn run_audit(
  before : String,
  after : String,
  policy : String,
  options : ArrayView[String],
) -> Int32 {
  let mut before_policy = None
  let mut regressions_only = false
  let mut delta = false
  let mut index = 0
  while index < options.length() {
    match options[index] {
      "--before-policy" if before_policy is None => {
        index += 1
        guard options.get(index) is Some(path) else {
          raise @audit.InputError(
            "arguments", "expected a path after --before-policy",
          )
        }
        before_policy = Some(path)
      }
      "--regressions-only" if !regressions_only => regressions_only = true
      "--delta" if !delta => delta = true
      _ =>
        raise @audit.InputError(
          "arguments",
          "unknown or repeated audit option. " + usage,
        )
    }
    index += 1
  }
  let before = read_input(before)
  let after = read_input(after)
  let policy = read_input(policy)
  let report = match before_policy {
    None => @audit.audit(before, after, policy)
    Some(path) =>
      @audit.audit_transition(
        before,
        after,
        before_policy=read_input(path),
        after_policy=policy,
      )
  }
  let json = if delta { report.to_delta_json() } else { report.to_json() }
  @stdio.stdout.write(json.stringify() + "\n")
  let passes = if regressions_only {
    report.introduced().is_empty()
  } else {
    report.passed()
  }
  if passes {
    0
  } else {
    1
  }
}

///|
async fn main {
  let code = try {
    match @env.args()[1:] {
      ["--help"] => {
        println(usage)
        println(snapshot_usage)
        println(check_yaml_usage)
        println(diff_yaml_usage)
        println(review_yaml_usage)
        println(plan_usage)
        println(
          "       compose-env-audit source-graph POLICY TARGET INPUTS BASE.yaml [OVERRIDE.yaml ...]",
        )
        println(
          "       compose-env-audit simulate-sources POLICY TARGET INPUTS SCENARIO BASE.yaml [OVERRIDE.yaml ...]",
        )
        println(
          "       compose-env-audit simulate POLICY.json SCENARIO.json [--rules FILE] BASE.yaml [OVERRIDE.yaml ...]",
        )
        println(
          "       compose-env-audit matrix POLICY.json [--reference NAME] [--allow FILE] BASE.yaml [OVERRIDE.yaml ...]",
        )
        println(
          "       compose-env-audit rules POLICY.json RULES.json BASE.yaml [OVERRIDE.yaml ...]",
        )
        println(
          "       compose-env-audit impact NAME [--env-file FILE ...] BASE.yaml [OVERRIDE.yaml ...]",
        )
        println(
          "       compose-env-audit recheck OLD.json NEW.json BASE.yaml [OVERRIDE.yaml ...]",
        )
        println(assemble_usage)
        println(
          "       Append --library FILE per explicit extends source after each YAML stack.",
        )
        println("       compose-env-audit project-env FILE [FILE ...]")
        println(explain_usage)
        println(explain_yaml_usage)
        println(raw_env_usage)
        println(env_inventory_usage)
        println(host_inventory_usage)
        println(set_inventory_usage)
        0
      }
      ["explain", compose, policy, target, service, key] =>
        run_explain(compose, policy, target, service, key)
      ["explain-yaml", policy, target, service, key, .. paths] =>
        run_explain_yaml(policy, target, service, key, paths)
      ["inventory-raw", path] => run_raw_inventory(path)
      ["inventory-env", path, .. options] => run_env_inventory(path, options)
      ["inventory-host", path] => run_host_inventory(path)
      ["set-inventory", policy, target, inventory] =>
        run_set_inventory(policy, target, inventory)
      ["set-inventory", policy, target, inventory, "--env-file", path] =>
        run_set_inventory(policy, target, inventory, env_file=path)
      ["check", compose, policy] => run_check(compose, policy)
      ["check-yaml", policy, .. paths] => run_check_yaml(policy, paths)
      ["diff-yaml", old_policy, new_policy, "--before", .. paths] =>
        run_diff_yaml(old_policy, new_policy, paths)
      [
        "diff-yaml",
        "--regressions-only",
        old_policy,
        new_policy,
        "--before",
        .. paths,
      ] => run_diff_yaml(old_policy, new_policy, paths, regressions_only=true)
      ["review-yaml-policy", old_policy, new_policy, "--before", .. paths] =>
        run_diff_yaml(old_policy, new_policy, paths, review_policy=true)
      ["plan", "--host-names", .. paths] => run_plan(paths, names_only=true)
      ["plan", .. paths] => run_plan(paths)
      ["source-graph", policy, target, inputs, .. paths] => {
        let graph = read_yaml_project(paths).source_graph(
          read_input(policy),
          target~,
          inputs=read_input(inputs),
        )
        write_document(graph.stringify())
        0
      }
      ["simulate-sources", policy, target, inputs, scenario, .. paths] => {
        let report = read_yaml_project(paths).simulate_sources(
          read_input(policy),
          target~,
          inputs=read_input(inputs),
          scenario=read_input(scenario),
        )
        write_document(report.to_json().stringify())
        if report.passed() {
          0
        } else {
          1
        }
      }
      ["simulate", policy, scenario, .. paths] => {
        let (paths, rules) = match paths {
          ["--rules", file, .. rest] =>
            (rest, Some(@audit.parse_rules(read_input(file))))
          _ => (paths, None)
        }
        let report = read_yaml_project(paths).simulate(
          read_input(policy),
          read_input(scenario),
          rules?,
        )
        write_document(report.to_json().stringify())
        if report.passed() {
          0
        } else {
          1
        }
      }
      ["matrix", policy, .. paths] => run_matrix(policy, paths)
      ["rules", policy, rules, .. paths] => {
        let report = read_yaml_project(paths).check_rules(
          read_input(policy),
          @audit.parse_rules(read_input(rules)),
        )
        write_document(report.to_json().stringify())
        if report.passed() {
          0
        } else {
          1
        }
      }
      ["impact", name, .. paths] => {
        let mut start = 0
        let inputs = []
        while paths.get(start) == Some("--env-file") {
          guard paths.get(start + 1) is Some(file) else {
            raise @audit.InputError("arguments", "expected env path")
          }
          inputs.push(@audit.ComposeSource::{ file, text: read_input(file), })
          start += 2
        }
        let project = read_yaml_project(paths[start:])
        let environment = @audit.resolve_project_env(
          inputs,
          lookup=@env.get_env_var,
        )
        write_document(
          project.dependency_graph(environment~).impact([name]).stringify(),
        )
        0
      }
      ["recheck", old, current, .. paths] => {
        let project = read_yaml_project(paths)
        let result = project
          .baseline(read_input(old))
          .recheck(read_input(current), verify=true)
        write_document(
          Json::object({
            "reused": Json::number(result.reused.to_double()),
            "evaluated": Json::number(result.evaluated.to_double()),
            "report": result.report.to_json(),
          }).stringify(),
        )
        if result.report.passed() {
          0
        } else {
          1
        }
      }
      ["project-env", first, .. rest] => {
        let sources = [
          @audit.ComposeSource::{ file: first, text: read_input(first), },
        ]
        for file in rest {
          sources.push(@audit.ComposeSource::{ file, text: read_input(file), })
        }
        write_document(
          @audit.resolve_project_env(sources, lookup=@env.get_env_var)
          .to_json()
          .stringify(),
        )
        0
      }
      ["assemble-yaml", policy, target, .. paths] =>
        run_assemble_yaml(policy, target, paths)
      [before, after, policy, .. options] =>
        run_audit(before, after, policy, options)
      _ => raise @audit.InputError("arguments", usage)
    }
  } catch {
    @audit.InputError(location, reason) => {
      @stdio.stderr.write(
        "Invalid input at " +
        Json::string(location).stringify() +
        " — " +
        reason +
        "\n",
      )
      2
    }
    error => {
      @stdio.stderr.write(error.to_string() + "\n")
      2
    }
  }
  if code != 0 {
    @env.exit(code)
  }
}
