///|
/// Names are project inputs. Container keys are terminal uses, not new host variables.
pub struct DependencyGraph {
  priv forward : Map[String, Map[String, Bool]]
  priv reverse : Map[String, Map[String, Bool]]
  priv uses : Array[PlanReference]
  priv files : Array[PlanFile]
}

///|
fn neighbors(
  index : Map[String, Map[String, Bool]],
  name : String,
) -> Array[String] {
  match index.get(name) {
    None => []
    Some(row) => keys(row)
  }
}

///|
fn connect(
  index : Map[String, Map[String, Bool]],
  name : String,
  other : String,
) -> Unit {
  if !index.contains(name) {
    index[name] = Map([])
  }
  index[name][other] = true
}

///|
/// Include reads from every project declaration, even shadowed ones. Changing
/// an earlier declaration can affect assignments before the final overwrite.
pub fn YamlProject::dependency_graph(
  self : YamlProject,
  environment? : ProjectEnvironment,
) -> DependencyGraph raise InputError {
  let plan = self.inventory_plan()
  let graph : DependencyGraph = {
    forward: Map([]),
    reverse: Map([]),
    uses: plan.references,
    files: plan.env_files,
  }
  if environment is Some(env) {
    for key, rows in env.history {
      for row in rows {
        for name in row.reads {
          connect(graph.forward, key, name)
          connect(graph.reverse, name, key)
        }
      }
    }
  }
  graph
}

///|
pub fn DependencyGraph::dependencies(
  self : DependencyGraph,
  name : String,
) -> Array[String] {
  neighbors(self.forward, name)
}

///|
pub fn DependencyGraph::dependents(
  self : DependencyGraph,
  name : String,
) -> Array[String] {
  neighbors(self.reverse, name)
}

///|
/// Iterative Kosaraju traversal keeps deep dotenv chains off the call stack.
/// Cycles are structural, not a claim that ordered dotenv evaluation loops.
pub fn DependencyGraph::cycles(self : DependencyGraph) -> Array[Array[String]] {
  let seen = Map([])
  let order = []
  for root in keys(self.forward) {
    let stack = [(root, false)]
    while stack.pop() is Some((name, exit)) {
      if exit {
        order.push(name)
        continue
      }
      if seen.contains(name) {
        continue
      }
      seen[name] = true
      stack.push((name, true))
      for next in self.dependencies(name) {
        if !seen.contains(next) {
          stack.push((next, false))
        }
      }
    }
  }
  let groups = []
  seen.clear()
  while order.pop() is Some(root) {
    if seen.contains(root) {
      continue
    }
    let stack = [root]
    let group = []
    while stack.pop() is Some(name) {
      if seen.contains(name) {
        continue
      }
      seen[name] = true
      group.push(name)
      for next in self.dependents(name) {
        if !seen.contains(next) {
          stack.push(next)
        }
      }
    }
    if group.length() > 1 || self.dependencies(root).contains(root) {
      group.sort()
      groups.push(group)
    }
  }
  groups
}

///|
/// One shortest predecessor per reached variable. Conditional uses retain
/// their guards so callers can distinguish potential and unconditional effects.
pub fn DependencyGraph::impact(
  self : DependencyGraph,
  changed : Array[String],
) -> Json {
  let parents : Map[String, Json] = Map([])
  for name in changed {
    parents[name] = Json::null()
  }
  let queue = keys(parents)
  let mut i = 0
  while i < queue.length() {
    let name = queue[i]
    i += 1
    for next in self.dependents(name) {
      if !parents.contains(next) {
        parents[next] = Json::string(name)
        queue.push(next)
      }
    }
  }
  let services = Map([])
  let bindings = []
  for reference in self.uses {
    if parents.contains(reference.name) {
      services[reference.service] = true
      bindings.push(reference.to_json())
    }
  }
  Json::object({
    "kind": Json::string("potential-impact"),
    "predecessors": Json::object(parents),
    "services": Json::array(keys(services).map(Json::string)),
    "bindings": Json::array(bindings),
    "cycles": Json::array(
      self.cycles().map(group => Json::array(group.map(Json::string))),
    ),
  })
}

///|
fn PlanReference::enabled(
  self : PlanReference,
  host : Map[String, State],
) -> Bool {
  for condition in self.guards {
    let (name, check) = condition
    let state = host.get(name).unwrap_or(Missing)
    let matches = match check {
      "unset" => state == Missing
      "unset-or-empty" => state != Nonempty
      "set" => state != Missing
      "nonempty" => state == Nonempty
      _ => true
    }
    if !matches {
      return false
    }
  }
  true
}

///|
fn DependencyGraph::invalidated(
  self : DependencyGraph,
  old : Target,
  current : Target,
) -> Map[String, Bool] {
  let dirty = Map([])
  for reference in self.uses {
    if old.host.get(reference.name) != current.host.get(reference.name) &&
      (reference.enabled(old.host) || reference.enabled(current.host)) {
      dirty[reference.service] = true
    }
  }
  for entry in self.files {
    let name = entry.file.name
    if old.files.get(name) != current.files.get(name) {
      dirty[entry.service] = true
    }
  }
  dirty
}
