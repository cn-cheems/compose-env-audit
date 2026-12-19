///|
/// Status combines ordinary audit findings with unexpected drift.
pub struct MatrixReport {
  unexpected : Int32
  priv ok : Bool
  priv document : Json
}

///|
pub fn MatrixReport::passed(self : MatrixReport) -> Bool {
  self.ok
}

///|
pub fn MatrixReport::to_json(self : MatrixReport) -> Json {
  self.document
}

///|
fn EffectiveBinding::differences(
  self : EffectiveBinding,
  other : EffectiveBinding,
) -> Array[String] {
  let dimensions = []
  if self.state != other.state {
    dimensions.push("state")
  }
  if self.origin != other.origin ||
    self.sources != other.sources ||
    self.pointer != other.pointer {
    dimensions.push("source")
  }
  if self.fallback != other.fallback {
    dimensions.push("default")
  }
  if self.literal != other.literal {
    dimensions.push("literal")
  }
  dimensions
}

///|
priv struct DriftReview {
  allowances : Map[(String, String, String, String), Bool]
  differences : Array[Json]
  mut unexpected : Int32
}

///|
fn drift_review(
  text : String,
  reference : String,
  targets : Map[String, Target],
) -> DriftReview raise InputError {
  guard parse_input(text, "allow") is Array(entries) && entries.length() <= 4096 else {
    raise InputError("allow", "expected an array with at most 4096 allowances")
  }
  let allowances = Map([])
  for i, item in entries {
    let path = "allow/" + i.to_string()
    let row = object(item, path)
    let target = field_string(row, "target", path)
    let service = field_string(row, "service", path)
    let dimension = field_string(row, "dimension", path)
    guard targets.contains(target) && target != reference else {
      raise InputError(path, "expected a comparison target")
    }
    guard ["scope", "state", "source", "default", "literal"].contains(dimension) else {
      raise InputError(path, "unknown difference dimension")
    }
    let key = if dimension == "scope" {
      ""
    } else {
      field_string(row, "key", path)
    }
    let identity = (target, service, key, dimension)
    guard row.length() == (if key == "" { 3 } else { 4 }) &&
      !allowances.contains(identity) else {
      raise InputError(path, "duplicate allowance or extra fields")
    }
    allowances[identity] = false
  }
  { allowances, differences: [], unexpected: 0, }
}

///|
fn DriftReview::record(
  self : DriftReview,
  target : String,
  service : String,
  key : String,
  dimension : String,
) -> Unit raise InputError {
  guard self.differences.length() < 20000 else {
    raise InputError("matrix", "over 20000 differences")
  }
  let id = (target, service, key, dimension)
  let allowed = self.allowances.contains(id)
  if allowed {
    self.allowances[id] = true
  } else {
    self.unexpected += 1
  }
  self.differences.push(
    Json::object({
      "target": Json::string(target),
      "service": Json::string(service),
      "key": Json::string(key),
      "dimension": Json::string(dimension),
      "allowed": Json::boolean(allowed),
    }),
  )
}

///|
/// Compare selected services to a reference, distinguishing an out-of-scope
/// service from a missing binding within a deployed service.
pub fn YamlProject::matrix(
  self : YamlProject,
  policy : String,
  reference? : String,
  allow~ : String = "[]",
) -> MatrixReport raise InputError {
  let deployment = self.deployment(policy)
  let targets = keys(deployment.rows)
  let base = reference.unwrap_or(targets[0])
  guard deployment.rows.get(base) is Some(baseline) else {
    raise InputError("reference", "unknown reference target")
  }
  let review = drift_review(allow, base, deployment.targets)
  let union : Map[String, Map[String, Bool]] = Map([])
  for _, services in deployment.rows {
    for service, cells in services {
      if !union.contains(service) {
        union[service] = Map([])
      }
      for key, _ in cells {
        union[service][key] = true
      }
    }
  }
  let matrix = Map([])
  let mut size = 0
  for service in keys(union) {
    let columns = Map([])
    let names = keys(union[service])
    size += (names.length() + 1) * targets.length()
    guard size <= 100000 else {
      raise InputError("matrix", "more than 100000 matrix cells")
    }
    let original = baseline.get(service)
    for target in targets {
      let selected = deployment.rows[target].get(service)
      if (original is None) != (selected is None) {
        review.record(target, service, "", "scope")
      }
      guard selected is Some(cells) else {
        columns[target] = Json::null()
        continue
      }
      let data = Map([])
      for key in names {
        let cell = cells.get(key).unwrap_or(absent_binding(service))
        data[key] = cell.json(self)
        if target != base && original is Some(before) {
          let initial = before.get(key).unwrap_or(absent_binding(service))
          for dimension in initial.differences(cell) {
            review.record(target, service, key, dimension)
          }
        }
      }
      columns[target] = Json::object(data)
    }
    matrix[service] = Json::object(columns)
  }
  for id, used in review.allowances {
    if !used {
      let (target, service, key, dimension) = id
      raise InputError(
        "allow/" + target + "/" + service + "/" + key,
        "stale or unmatched allowance: " + dimension,
      )
    }
  }
  let ok = review.unexpected == 0 && deployment.findings.is_empty()
  {
    ok,
    unexpected: review.unexpected,
    document: Json::object({
      "kind": Json::string("deployment-matrix"),
      "version": Json::number(1.0),
      "reference": Json::string(base),
      "passed": Json::boolean(ok),
      "unexpected": Json::number(review.unexpected.to_double()),
      "matrix": Json::object(matrix),
      "differences": Json::array(review.differences),
      "findings": self.findings_json(deployment.findings),
    }),
  }
}
