///|
let env_inventory_usage : String = "       compose-env-audit inventory-env FILE.env [--scope STATES.json] [--previous STATES.json]"

///|
async fn run_env_inventory(file : String, options : ArrayView[String]) -> Int32 {
  let (scope, previous) = match options {
    [] => ("{}", "{}")
    ["--scope", scope] => (read_input(scope), "{}")
    ["--previous", previous] => ("{}", read_input(previous))
    ["--scope", scope, "--previous", previous]
    | ["--previous", previous, "--scope", scope] =>
      (read_input(scope), read_input(previous))
    _ => raise @audit.InputError("arguments", env_inventory_usage)
  }
  let result = @audit.inventory_from_env_file(
    read_input(file),
    scope~,
    previous~,
  )
  write_document(result.stringify())
  0
}
