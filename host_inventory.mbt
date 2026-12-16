///|
/// Build a host inventory from a JSON list of names and an explicit lookup.
/// Validate the whole list before consulting the source. Omit absent variables
/// and retain present empty variables. Never emit the lookup values.
///
/// ```mbt check
/// test "capture only selected host keys" {
///   let inventory = @audit.inventory_from_host("[\"DB_PASSWORD\"]", lookup=_ => {
///     Some("demo")
///   })
///   assert_eq(inventory.stringify(), "{\"DB_PASSWORD\":\"nonempty\"}")
/// }
/// ```
pub fn inventory_from_host(
  manifest : String,
  lookup~ : (String) -> String?,
) -> Json raise InputError {
  let root = parse_input(manifest, "host-names")
  guard root is Array(entries) && entries.length() <= 4096 else {
    raise InputError(
      "host-names", "expected an array of at most 4096 variable names",
    )
  }
  let names : Map[String, Bool] = Map([])
  for index, item in entries {
    let location = "host-names/" + index.to_string()
    guard item is String(name) && name.length() <= 256 && valid_name(name) else {
      raise InputError(
        location, "expected a portable variable name of at most 256 code units",
      )
    }
    guard !names.contains(name) else {
      raise InputError(location, "duplicate variable name")
    }
    names[name] = true
  }
  let inventory : Map[String, Json] = Map([])
  for name in keys(names) {
    if lookup(name) is Some(value) {
      inventory[name] = Json::string(
        if value.is_empty() {
          "empty"
        } else {
          "nonempty"
        },
      )
    }
  }
  checked_inventory(Json::object(inventory), "host-names")
}
