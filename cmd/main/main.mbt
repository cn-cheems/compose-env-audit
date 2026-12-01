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
async fn run_audit(
  before : String,
  after : String,
  policy : String,
  before_policy? : String,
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
  if report.passed() {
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
        println(
          "Usage: compose-env-audit BEFORE.json AFTER.json POLICY.json [--before-policy OLD_POLICY.json]",
        )
        0
      }
      [before, after, policy] => run_audit(before, after, policy)
      [before, after, policy, "--before-policy", before_policy] =>
        run_audit(before, after, policy, before_policy~)
      _ =>
        raise @audit.InputError(
          "arguments", "expected BEFORE.json AFTER.json POLICY.json [--before-policy OLD_POLICY.json]",
        )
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
