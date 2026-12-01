///|
/// Findings from checking one Compose snapshot against a deployment policy.
pub struct SnapshotReport {
  priv findings : Array[Finding]
}

///|
pub fn SnapshotReport::passed(self : SnapshotReport) -> Bool {
  self.findings.is_empty()
}

///|
pub fn SnapshotReport::findings(self : SnapshotReport) -> Array[Finding] {
  self.findings.copy()
}

///|
pub fn SnapshotReport::to_json(self : SnapshotReport) -> Json {
  Json::object({
    "version": Json::number(1.0),
    "kind": Json::string("snapshot"),
    "passed": Json::boolean(self.passed()),
    "findings": Json::array(self.findings.map(finding_json)),
  })
}

///|
/// Check a deployment without requiring an earlier Compose revision.
///
/// ```mbt check
/// test "check a deployment snapshot" {
///   let report = @audit.audit_snapshot(
///     "{\"services\":{}}", "{\"targets\":{\"prod\":{\"host\":{},\"files\":{}}},\"required\":{}}",
///   )
///   assert_true(report.passed())
/// }
/// ```
pub fn audit_snapshot(
  compose : String,
  policy : String,
) -> SnapshotReport raise InputError {
  { findings: evaluate_snapshot(compose, policy, "snapshot"), }
}
