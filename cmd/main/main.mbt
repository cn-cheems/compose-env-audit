///|
async fn read_input(path : String) -> String {
  let file = @fs.open(path, mode=ReadOnly)
  defer file.close()
  guard file.kind() == Regular && file.size() <= 4194304L else {
    raise @audit.InputError(path, "expected a regular file of at most 4 MiB")
  }
  let bytes : Array[Byte] = []
  while file.read_some(max_len=65536) is Some(chunk) {
    guard bytes.length() + chunk.length() <= 4194304 else {
      raise @audit.InputError(path, "file grew beyond 4 MiB")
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
let usage : String = "Usage: compose-env-audit BEFORE.json AFTER.json POLICY.json [--before-policy OLD_POLICY.json] [--regressions-only]"

///|
let explain_usage : String = "       compose-env-audit explain COMPOSE.json POLICY.json TARGET SERVICE KEY"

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
  before_policy? : String,
  regressions_only~ : Bool = false,
) -> Int32 {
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
  @stdio.stdout.write(report.to_json().stringify() + "\n")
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
        println(explain_usage)
        0
      }
      ["explain", compose, policy, target, service, key] =>
        run_explain(compose, policy, target, service, key)
      [before, after, policy] => run_audit(before, after, policy)
      [before, after, policy, "--regressions-only"] =>
        run_audit(before, after, policy, regressions_only=true)
      [before, after, policy, "--before-policy", before_policy] =>
        run_audit(before, after, policy, before_policy~)
      [
        before,
        after,
        policy,
        "--before-policy",
        before_policy,
        "--regressions-only",
      ]
      | [
        before,
        after,
        policy,
        "--regressions-only",
        "--before-policy",
        before_policy,
      ] =>
        run_audit(before, after, policy, before_policy~, regressions_only=true)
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
