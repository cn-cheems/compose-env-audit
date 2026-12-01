///|
test "delta partitions findings with revision-specific pointers" {
  let before =
    #|{"services":{"api":{"environment":["FIX=$OLD","LIVE=$SAME"]}}}
  let after =
    #|{"services":{"api":{"environment":["LIVE=$SAME","NEW=$NEXT"]}}}
  let policy =
    #|{"targets":{"prod":{"host":{},"files":{}}},"required":{}}
  let delta = @audit.audit(before, after, policy)
  assert_eq(delta.introduced().map(f => (f.key, f.pointer)), [
    ("NEW", "/services/api/environment/1"),
  ])
  assert_eq(delta.persisting().map(f => (f.key, f.pointer)), [
    ("LIVE", "/services/api/environment/0"),
  ])
  let resolved = delta.resolved()
  assert_eq(resolved.map(f => (f.key, f.pointer)), [
    ("FIX", "/services/api/environment/0"),
  ])
  resolved.clear()
  assert_eq(delta.resolved().length(), 1)
  let encoded = delta.to_delta_json().stringify()
  assert_eq(@json.parse(encoded).stringify(), encoded)
  let reverse = @audit.audit(after, before, policy)
  assert_eq(reverse.introduced()[0].key, "FIX")
  assert_eq(reverse.resolved()[0].key, "NEW")
  assert_eq(reverse.persisting()[0].pointer, "/services/api/environment/1")
  assert_true(delta.to_json().stringify().has_prefix("{\"version\":1,"))
}
