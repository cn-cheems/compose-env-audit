///|
test "default env-file inventory applies quoting and scope precedence" {
  let input =
    #|# ignored
    #|GLOBAL=
    #|INHERITED
    #|UNSET
    #|EMPTY="" # empty
    #|LITERAL='${ABSENT}'
    #|ESCAPED="\$ABSENT"
    #|INTERPOLATED="${ABSENT:-}"
    #|PRIOR=${BASE_ONLY:-}
    #|SCOPED=${GLOBAL:-}
    #|REPEATED=old
    #|REPEATED=
    #|COMMENT=${ABSENT} # comment
    #|HASH=${ABSENT}#literal
    #|MULTILINE='
    #|'
  let scope =
    #|{"GLOBAL":"nonempty","INHERITED":"empty"}
  let previous =
    #|{"BASE_ONLY":"nonempty","UNSET":"unset"}
  let inventory = @audit.inventory_from_env_file(input, scope~, previous~).stringify()
  let expected =
    #|{"COMMENT":"empty","EMPTY":"empty","ESCAPED":"nonempty","GLOBAL":"empty","HASH":"nonempty","INHERITED":"empty","INTERPOLATED":"empty","LITERAL":"nonempty","MULTILINE":"nonempty","PRIOR":"nonempty","REPEATED":"empty","SCOPED":"nonempty","UNSET":"unset"}
  assert_eq(inventory, expected)
  assert_eq(@json.parse(inventory).stringify(), expected)
  assert_eq(
    @audit.inventory_from_env_file(
      input.replace_all(old="\n", new="\r\n"),
      scope~,
      previous~,
    ).stringify(),
    expected,
  )
}

///|
test "default env-file errors are located and redact malformed values" {
  for
    source in [
      "FIRST='\nmultiline'\nBAD=\"${NEED:?private-text}\"", "FIRST=ok\nSECOND=ok\nBAD='private-text",
      "FIRST=ok\nSECOND=ok\nBAD=\"\" private-text",
    ] {
    try @audit.inventory_from_env_file(source) catch {
      @audit.InputError(location, message) => {
        assert_eq(location, "env-file/line/3")
        assert_false(message.contains("private-text"))
      }
    } noraise {
      _ => fail("expected invalid dotenv to fail")
    }
  }
  assert_eq(
    @audit.inventory_from_env_file("KEY=\n").stringify(),
    "{\"KEY\":\"empty\"}",
  )
}
