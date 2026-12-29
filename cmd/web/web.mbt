///|
let inputs : Array[StringBuilder] = Array::makei(5, _ => StringBuilder())

///|
let output : Ref[Bytes] = Ref(b"")

///|
#export_name("reset")
pub fn reset() -> Unit {
  for i in 0..<5 {
    inputs[i] = StringBuilder()
  }
  output.val = b""
}

///|
#export_name("append")
pub fn append(field : Int32, code : Int32) -> Unit {
  if inputs.get(field) is Some(buf) && code.to_char() is Some(ch) {
    buf.write_char(ch)
  }
}

///|
#export_name("run")
pub fn run() -> Int32 {
  let result = try {
    let project = @audit.load_compose_yaml([
      { file: "compose.yaml", text: inputs[0].to_string(), },
    ])
    let policy = inputs[1].to_string()
    let target = inputs[2].to_string()
    let sources = inputs[3].to_string()
    let scenario = inputs[4].to_string()
    if scenario.is_empty() {
      project.source_graph(policy, target~, inputs=sources)
    } else {
      project
      .simulate_sources(policy, target~, inputs=sources, scenario~)
      .to_json()
    }
  } catch {
    @audit.InputError(path, message) =>
      Json::object({ "error": Json::string(path + " — " + message) })
  }
  output.val = @utf8.encode(result.stringify())
  output.val.length()
}

///|
#export_name("byte_at")
pub fn byte_at(i : Int32) -> Int32 {
  output.val.get(i).unwrap_or(b'\x00').to_int()
}
