///|
/// Replace one target's host inventory or one exact env-file entry.
/// The source policy and replacement are validated before emitting new JSON.
///
/// ```mbt check
/// test "assemble a policy with observed host availability" {
///   let policy = "{\"targets\":{\"prod\":{\"host\":{},\"files\":{}}},\"required\":{}}"
///   let updated = @audit.set_inventory(
///     policy,
///     "{\"TOKEN\":\"nonempty\"}",
///     target="prod",
///   )
///   assert_true(updated.contains("\"TOKEN\":\"nonempty\""))
/// }
/// ```
pub fn set_inventory(
  policy : String,
  inventory : String,
  target~ : String,
  env_file? : String,
) -> String raise InputError {
  let root = object(parse_input(policy, "policy"), "policy")
  // This operation edits inventories alone. YAML service scopes can only be
  // validated against the downstream Compose stack and its dependency graph.
  let _ = parse_policy_object(root, yaml=true)
  check_label(target, "target")
  let targets = object(root["targets"], "policy/targets")
  let target_path = "policy/targets/" + target
  guard targets.get(target) is Some(target_value) else {
    raise InputError(target_path, "target is absent from the policy")
  }
  let row = object(target_value, target_path)
  let value = parse_input(inventory, "inventory")
  match env_file {
    None => {
      let _ = parse_inventory(value, "inventory")
      row["host"] = value
    }
    Some(path) => {
      guard !path.is_empty() && !path.contains("$") else {
        raise InputError(
          "env-file", "expected a nonempty, literal env-file path",
        )
      }
      if !(value is Null) {
        let _ = parse_inventory(value, "inventory", allow_unset=true)
      }
      let files = object(row["files"], target_path + "/files")
      files[path] = value
    }
  }
  let output = Json::object(root).stringify()
  guard output.length() <= JsonLimit else {
    raise InputError("policy", "updated policy exceeds 1048576 code units")
  }
  output
}
