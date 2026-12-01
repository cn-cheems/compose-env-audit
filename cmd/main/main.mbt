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
let host_inventory_usage : String = "       compose-env-audit inventory-host NAMES.json"

///|
let set_inventory_usage : String = "       compose-env-audit set-inventory POLICY.json TARGET INVENTORY.json|- [--env-file PATH]"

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
  @stdio.stdout.write(updated + "\n")
  0
}

///|
async fn run_host_inventory(path : String) -> Int32 {
  let inventory = @audit.inventory_from_host(
    read_input(path),
    lookup=@env.get_env_var,
  )
  @stdio.stdout.write(inventory.stringify() + "\n")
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
  @stdio.stdout.write(inventory.stringify() + "\n")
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
        println(explain_usage)
        println(raw_env_usage)
        println(host_inventory_usage)
        println(set_inventory_usage)
        0
      }
      ["explain", compose, policy, target, service, key] =>
        run_explain(compose, policy, target, service, key)
      ["inventory-raw", path] => run_raw_inventory(path)
      ["inventory-host", path] => run_host_inventory(path)
      ["set-inventory", policy, target, inventory] =>
        run_set_inventory(policy, target, inventory)
      ["set-inventory", policy, target, inventory, "--env-file", path] =>
        run_set_inventory(policy, target, inventory, env_file=path)
      ["check", compose, policy] => run_check(compose, policy)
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
