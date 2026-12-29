///|
/// Convert an explicit-assignment raw env file into a redacted policy inventory.
/// Values and assignment text never appear in the result or parse diagnostics.
///
/// ```mbt check
/// test "redact explicit raw assignments" {
///   let inventory = @audit.inventory_from_raw_env("PORT=5432\nPASSWORD=\n")
///   assert_eq(
///     inventory.stringify(),
///     "{\"PASSWORD\":\"empty\",\"PORT\":\"nonempty\"}",
///   )
/// }
/// ```
pub fn inventory_from_raw_env(text : String) -> Json raise InputError {
  read_raw(text, (_, _, _) => ())
}

///|
fn read_raw(
  text : String,
  record : (String, Int32, State) -> Unit,
) -> Json raise InputError {
  guard text.length() <= 1048576 else {
    raise InputError("raw-env", "document exceeds 1048576 code units")
  }
  let bindings : Map[String, Json] = Map([])
  let mut line_number = 0
  for line in text.split("\n") {
    line_number += 1
    let location = "raw-env/line/" + line_number.to_string()
    let line = line.strip_suffix("\r").unwrap_or(line)
    guard line.length() <= 16384 else {
      raise InputError(location, "line exceeds 16384 code units")
    }
    guard !line.contains_char('\u{0000}') && !line.contains_char('\r') else {
      raise InputError(
        location, "NUL and embedded carriage returns are unsupported",
      )
    }
    let line = if line_number == 1 {
      line.strip_prefix("\u{feff}").unwrap_or(line)
    } else {
      line
    }
    let line = line.trim_start(chars=" \t")
    if line.is_empty() || line.has_prefix("#") {
      continue
    }
    guard line.split_once("=") is Some((name, value)) else {
      raise InputError(location, "expected an explicit NAME=VALUE assignment")
    }
    let name = name.to_owned()
    guard valid_name(name) else {
      raise InputError(
        location, "expected a portable environment variable name before '='",
      )
    }
    guard !bindings.contains(name) else {
      raise InputError(location, "duplicate environment assignment")
    }
    record(name, line_number, if value.is_empty() { Empty } else { Nonempty })
    bindings[name] = Json::string(
      if value.is_empty() {
        "empty"
      } else {
        "nonempty"
      },
    )
  }
  let sorted : Map[String, Json] = Map([])
  for name in keys(bindings) {
    sorted[name] = bindings[name]
  }
  checked_inventory(Json::object(sorted), "raw-env")
}
