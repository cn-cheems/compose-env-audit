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
async fn main {
  let code = try {
    match @env.args()[1:] {
      ["--help"] => {
        println("Usage: compose-env-audit BEFORE.json AFTER.json POLICY.json")
        0
      }
      [before, after, policy] => {
        let report = @audit.audit(
          read_input(before),
          read_input(after),
          read_input(policy),
        )
        @stdio.stdout.write(report.to_json().stringify() + "\n")
        if report.passed() {
          0
        } else {
          1
        }
      }
      _ =>
        raise @audit.InputError(
          "arguments", "expected BEFORE.json AFTER.json POLICY.json",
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
