# ComposeEnvAudit

Audit container environment bindings before a Compose release. The report names
the deployment target, service, container key, referenced host key and declaration
pointer. Reviewers can see both the candidate findings and the ones introduced
by the change. Policy inventories record names and availability states.

[Open the interactive playground](https://cn-cheems.github.io/compose-env-audit/)
in a browser supporting Wasm-GC. Edit one YAML document, policy, target,
snapshot and fault. The page downloads the module and example, then processes
edits locally. Exported JSON includes names and paths. Use synthetic inputs.

## Trace and replay source files

From a checkout, run these commands after `moon update`:

```console
moon run cmd/main -- source-graph examples/replay/policy.json prod examples/replay/inputs.json examples/replay/compose.yaml
moon run cmd/main -- simulate-sources examples/replay/policy.json prod examples/replay/inputs.json examples/replay/fault.json examples/replay/compose.yaml
```

The first prints a graph. Follow each node's `reads` back to earlier IDs in
the same graph. The second intentionally exits 1. Unsetting CI_KEY empties
PRIMARY, activates the RESERVE fallback, then empties AUTH and api.TOKEN.
The report includes both graphs, changed bindings, services with binding
changes and the new policy violation. Exit 0 means the simulation passed
the existing regression gate. Invalid inputs exit 2.

Version 0.2.0 adds `YamlProject::source_graph` and
`YamlProject::simulate_sources`. Supply one target, a policy and a JSON
snapshot like [inputs.json](examples/replay/inputs.json). Shell values are
availability states only. Project files are ordered. Supply every selected
service file by its declared path, using null for absence. A shared path
must resolve to the same inventory wherever used. No ambient environment
or disk lookups occur in the library. Input files may contain secrets.
Keep real inputs private. Reports include identifiers and locations.

A fault is one JSON object with `scope` (shell, project or file), `op`
(unset or empty) and `key`. Include `file` for non-shell declarations.
Only the last matching declaration in that file is edited. Use
`remove-file` without a key to simulate file absence. Both snapshots are
fully evaluated in memory. Required interpolation failures can prevent
resolution and return an input error. Graph IDs are local to each run.
Each inline declaration keeps its own state and reads, even if a later
layer replaces or resets it. Only the winning container binding is marked
`effective`. For inactive services, each `load-check` node records one
mandatory interpolation read. Its state describes the input being checked,
and its origin points to the declaration. These nodes never supply container
values or trigger file reads. A load failure can introduce a finding without
changing any final binding. Equal availability cannot prove equal values.

## Install and run

Use MoonBit compiler and core `1.0.0-rc3+59b6157b9` to reproduce CI.
Run `moon version --all` to check the installed compiler.

To use the [published library](https://mooncakes.io/docs/cn-cheems/compose-env-audit)
in a MoonBit module, run the following commands from the module root.

```console
moon update
moon add cn-cheems/compose-env-audit@0.2.1
```

Add `"cn-cheems/compose-env-audit" @audit` to the consuming package's
`import` block in `moon.pkg`. Call `@audit.audit_snapshot(compose, policy)`
with two JSON strings. The result exposes `passed()` and `findings()`.

To try the published version without creating a module, download
[check-release.mbtx](examples/check-release.mbtx) to an empty directory and run
`moon update` followed by `moon run check-release.mbtx`. The first JSON report
flags the missing DB_PASSWORD. The second passes after the inventory is fixed.
This example pins the registry package. The CLI examples below use the latest
source checkout or the corresponding executable from CI.

### Try a native build

From a successful Verify run, download the artifact for your operating system
and CPU architecture. Unzip the artifact, then run the commands below in the
extracted preview directory. On Windows replace `./compose-env-audit` with
`.\compose-env-audit.exe`.
[Verify builds](https://github.com/cn-cheems/compose-env-audit/actions/workflows/verify.yml)

```console
tar -xzf compose-env-audit.tar.gz
./compose-env-audit check examples/nextcloud/after.json examples/nextcloud/fixed-policy.json
./compose-env-audit simulate examples/nextcloud/rotation-policy.json examples/nextcloud/outage.json examples/nextcloud/compose.yaml examples/nextcloud/compose.production.yaml
```

The check passes. The simulation intentionally exits 1 and reports an empty
production password. Use the executable in place of `moon run cmd/main --`
for the rules, matrix, impact and recheck walkthroughs below. Other examples
require the source checkout. Each preview includes the executable, policies,
and the Apache-2.0 license. CI runs the packaged executable on its build
platform before uploading it. Users building locally can run
`moon run --deny-warn scripts/package.mbtx -- Linux` from the repository root.
Replace `Linux` with `macOS` or `Windows` for those platforms. The script
requires the pinned MoonBit toolchain, a native C compiler, and `tar`.

### Run from source

The checked-in Nextcloud and PostgreSQL example adapts Docker's public
`awesome-compose` sample. It replaces the sample password literal with a
required host variable. Staging supplies the new key. Production still
supplies its old key. [Sample source](https://github.com/docker/awesome-compose/tree/master/nextcloud-postgres)

```console
moon update
moon run cmd/main -- examples/nextcloud/before.json examples/nextcloud/after.json examples/nextcloud/policy.json
moon run cmd/main -- examples/nextcloud/before.json examples/nextcloud/after.json examples/nextcloud/fixed-policy.json
```

The first audit exits with code 1 and reports missing references and empty
container bindings on production. The audit with the corrected policy exits with code 0. Invalid input
exits with code 2 and an error on stderr. Both valid runs print versioned JSON.

For repositories adopting the audit with existing findings, add
`--regressions-only` to block only changes that introduce findings. The JSON
report remains identical, and its `passed` field still describes the full
candidate. In this mode CI should use the exit status as the gate.

```console
moon run cmd/main -- examples/nextcloud/after.json examples/nextcloud/after.json examples/nextcloud/policy.json --regressions-only
```

## Check a deployment without a baseline

Use `check` before a first deployment or when revalidating one release against
current inventories. The snapshot JSON reports the deployment findings and uses
exit code 0 for a pass, 1 for findings and 2 for invalid input.

```console
moon run cmd/main -- check examples/nextcloud/after.json examples/nextcloud/policy.json
moon run cmd/main -- check examples/nextcloud/after.json examples/nextcloud/fixed-policy.json
```

The first run identifies missing production bindings. The second passes with
the corrected inventory. MoonBit callers can use `audit_snapshot` to obtain a
`SnapshotReport`.

## Resolve project environment files

```console
moon run cmd/main -- project-env .env .env.prod
moon run cmd/main -- assemble-yaml policy.json prod --env-file .env --env-file .env.prod compose.yaml
```

Pass project files explicitly in order. Later assignments win, but a shell
variable (even an empty one) takes precedence. No implicit file discovery.
Project files use the default dotenv syntax described below. They provide
interpolation inputs, distinct from service env_file declarations. The first
command reports states, declaration lines, actual reads and shadowed entries.
It only looks up declared or referenced names. The second also captures names
used by the deployment. The library equivalents are `resolve_project_env` and
`ProjectEnvironment::assemble`. Supply at most 32 files, 4 Mi code units total
and 4096 distinct project names.

## Trace a rotation and verify its impact

```console
moon run cmd/main -- impact SOURCE_PASSWORD --env-file examples/nextcloud/rotation.env examples/nextcloud/compose.yaml
moon run cmd/main -- recheck examples/nextcloud/yaml-policy.json examples/nextcloud/rotation-policy.json examples/nextcloud/compose.yaml examples/nextcloud/compose.production.yaml
```

The first command follows SOURCE_PASSWORD through DB_PASSWORD to container
bindings. In MoonBit call `project.dependency_graph(environment~)`, then
`dependencies(name)`, `dependents(name)`, `cycles()` or `impact(names)`.
The graph records project dotenv reads observed in this evaluation, including
shadowed assignments. Rebuild it after branch changes. Cycles group mutually
referencing names and do not imply infinite evaluation. The predecessor map
gives one shortest route. YAML uses are potential across all profiles, with
conditions and locations. Service file contents are outside this name graph.

The second command changes only production's rotated key. It checks the
incremental result against a full evaluation. For repeated library checks,
keep `project.baseline(old_policy)` and call `baseline.recheck(new_policy,
verify=true)`. The default library mode omits the verification pass.
Counts cover the incremental pass only, including interpolation checks on
inactive services. Supply freshly assembled policies after source changes.
A baseline belongs to one immutable YAML stack. Selection or requirement
changes invalidate affected targets. Otherwise changes to referenced host
states or effective file inventories invalidate individual services.

## Check deployment rules

```console
moon run cmd/main -- rules examples/nextcloud/yaml-policy.json examples/nextcloud/rules.json examples/nextcloud/compose.yaml
```

Use `project.check_rules(policy, parse_rules(text))`. The example emits two
warnings and passes. Adding the production override introduces errors.
Existing audit findings always block. Only rule violations with
`severity: "warning"` are advisory. The default severity is `error`.

Supply 1–256 rules, each with a unique id and a key. Target and service
default to `*`. Each selector accepts an exact name or a trailing wildcard.
Exact keys check absent bindings too. Wildcards select known bindings and
policy-required keys. A selector matching nothing across the deployment fails.
Combine any of these constraints on the winning binding.

- `require` accepts `nonempty` or `absent`. An empty value is still present.
- `if_nonempty` names another container key that activates the checks.
- `conflicts_with` prohibits both named keys being nonempty.
- `forbid_source` rejects a declaration of kind `host` (bare pass-through),
  `environment` (inline assignment including interpolation) or `env-file`.
- `forbid_literal` checks literal content in active inline value branches.
  `forbid_default` rejects inline default operators even when unused.
  Neither inspects values inside redacted inventories.

Unknown fields, duplicate IDs, active contradictory presence constraints,
mutually exclusive required keys and required keys with all three sources
prohibited are input errors (exit 2). Contradictions are evaluated per
selected service in this snapshot. No values appear in diagnostics.

## Compare deployment environments

```console
moon run cmd/main -- matrix examples/nextcloud/yaml-policy.json --reference staging examples/nextcloud/compose.yaml examples/nextcloud/compose.production.yaml
```

Production's database password differs in state and default use (exit 1).
Use `project.matrix(policy, reference="staging", allow=exceptions)`. The
default reference is the lexically first target. The matrix lists effective
bindings by service and target, with null for a service outside deployment
scope. Comparisons cover availability, source (origin, declaration or names
consulted), default use and active literal presence. They cannot distinguish
two different secret values with identical metadata.

Pass `--allow FILE` after the reference option for intentional differences.
The file is a JSON array, for example
`[{"target":"dev","service":"api","key":"MODE","dimension":"default"}]`.
Use one exact entry per dimension (`state`, `source`, `default`, `literal`,
or `scope` without a key). Allowed changes remain visible. Unknown, duplicate
or stale entries are errors. Exceptions never waive audit findings.

## Simulate an inventory outage

```console
moon run cmd/main -- simulate examples/nextcloud/rotation-policy.json examples/nextcloud/outage.json examples/nextcloud/compose.yaml examples/nextcloud/compose.production.yaml
```

Removing the production rotation input leaves the database password empty
at line 4 of the override (exit 1). The report compares effective bindings
and partitions findings into introduced, persisting and resolved. Pass
`--rules FILE` immediately after the scenario to evaluate custom rules on
both snapshots. The exit status follows the simulated deployment, including
pre-existing failures. The MoonBit entry point is
`project.simulate(policy, scenario, rules~)`.

A scenario contains 1–256 simultaneous changes. Each object requires
`target`, `op` and either `name` for host `unset` or `empty`, or `file`
for `remove-file` with the exact policy path. Unknown inputs, duplicate writes
and operations on already absent inputs are rejected. The command changes
only an in-memory copy of effective inventories. It neither modifies the
deployment nor re-expands source files. To model upstream dotenv changes,
reassemble the affected inventories before comparison.

## Supply your own deployment inventories

Use strict UTF-8 JSON with a Compose `services` object. The audited fields are
`environment` and `env_file`. Boolean and numeric environment map values
are nonempty, including `false` and `0`. A map value of `null` or a bare list key inherits
the corresponding host variable. In YAML, plain `null`, `Null`, `NULL`, `~`
and empty scalars inherit. Other spellings such as `nUlL` and quoted
`"null"` remain strings. Inline assignments override env files even
when the resulting value is empty or absent. Env-file inventories list effective
keys and are applied in file order. Within a file inventory, `"unset"` removes
a key supplied by an earlier file. Set a file inventory to `null` when you know
the file is absent. An absent required file blocks the audit. A declaration such
as `{"path":"./local.env","required":false}` allows that file to be absent.
An explicit `format: "raw"` is accepted because inventories already represent
the effective states after parsing. [Compose env-file reference](https://docs.docker.com/reference/compose-file/services/#env_file)

```json
{
  "targets": {
    "production": {
      "host": {"DB_PASSWORD": "nonempty"},
      "files": {"./defaults.env": {"DB_USER": "nonempty"}}
    }
  },
  "required": {"api": ["DB_PASSWORD", "DB_USER"]}
}
```

The host inventory describes the values available for Compose interpolation and
pass-through after the deployment tooling has applied its own source precedence.
The allowed states are `empty` and `nonempty`. An unlisted key is absent.
Required container bindings must be nonempty. Provide inventories for each
referenced env file. No Docker daemon is needed to run the auditor.

For callers preparing JSON input, Docker Compose offers `config --format json
--no-interpolate --no-env-resolution --no-normalize --no-path-resolution` as a
conversion starting point. Keep the input JSON under review and verify that
its service environment declarations retain pass-through entries, variable
references and env-file paths. [Docker Compose config](https://docs.docker.com/reference/cli/docker/compose/config/)

By default each target audits every service. Set `"services": ["api", "db"]`
inside a target to audit only those deployed services. A selected service absent
from the candidate triggers a `missing-service` finding.

A target can add required container keys with a nested `"required"` map.
Its lists are combined with shared requirements for that target, and repeated
keys across the two maps are checked once. If the target selects services
explicitly, every service named in its nested requirements must be selected.
For example, this Nextcloud policy requires an explicit database name only on
production.

```console
moon run cmd/main -- examples/nextcloud/before.json examples/nextcloud/after.json examples/nextcloud/target-policy.json
```

The JSON commands expect a single effective service document for each revision.
Image defaults, build arguments, commands and other service fields are outside
audit coverage. Interpolation in audited
assignments supports `$VAR`, braced references, `$$`, and the default, required
and alternate operators with or without a colon. Referenced names are letters,
digits and underscores. Container keys may also contain dots, hyphens and other
visible characters except `=` and `$`, as in `discovery.type`. [Compose interpolation](https://docs.docker.com/reference/compose-file/interpolation/)

### Audit a Compose YAML stack

Pass the base file followed by its override files in deployment order. The sample
compares a Nextcloud base stack with a candidate that adds a database password
override.

```console
moon run cmd/main -- check-yaml examples/nextcloud/yaml-policy.json examples/nextcloud/compose.yaml examples/nextcloud/compose.production.yaml
moon run cmd/main -- diff-yaml examples/nextcloud/yaml-policy.json examples/nextcloud/yaml-policy.json --before examples/nextcloud/compose.yaml --after examples/nextcloud/compose.yaml examples/nextcloud/compose.production.yaml
```

Both commands exit 1 and locate an empty production binding on line 4 of the
override. Swapping the two stacks in `diff-yaml` records the fix in `resolved`
with the baseline source location. Each finding has a `location` with one-based
file coordinates where available. The `declarations` list shows the inline
`environment` declarations for that binding in layer order.

The YAML audit profile accepts one base and up to seven overrides. It merges
`environment` map and list declarations by key and keeps one `env_file` entry
per path. A repeated path takes the later options and stays at its first
position, so repeating a file does not raise its precedence. A blank field, a
blank service or an empty override file keeps the earlier declarations.

`!reset` removes the earlier value and ignores its payload. `!override`
replaces the earlier value. Both work on `services`, a service, `environment`,
`env_file`, `profiles`, `depends_on`, and single entries of the `environment`
and `depends_on` mappings. Resetting an inline binding exposes the value from
a surviving env file, if present. Three Compose v2.40.3 behaviors matter here:

- `KEY: !reset null` works while the earlier `environment` is a single
  mapping. Once two declarations were combined, or the earlier one is a list,
  Compose keeps the key and so does the audit. Use a field-level `!override`.
- A directive nested inside an `!override` value has no effect. The audit
  rejects it with its location.
- A service that extends another one in the same file, carries directives and
  is itself extended resolves differently from run to run. The audit rejects
  this chain. Move the directives into the final service.

Required references in inline environment values are checked per file before
service selection, including expressions later removed or overwritten.
Compose can reject a missing `${INNER:?message}` in
`${OUTER:-${INNER:?message}}` even when OUTER is set. The audit reports this
failure while tracing OUTER as the source of the value. Ordinary optional
references in unused operands do not affect the binding. Policy file keys
use the literal paths in the YAML.
The loader resolves document-local anchors, aliases and plain `<<` mapping
merges. Explicit keys win, then earlier mappings in a merge list. Reused
mapping entries retain definition coordinates. Recursive aliases, relocating
tagged directives by alias, duplicate keys, multiple documents and Compose
`include` are rejected. So are interpolated `env_file` paths such as
`${ENV_FILE:-.env}` and interpolated service names in `depends_on`, because the
policy holds availability states and no values. Render these fields first.
Compose refuses unquoted dates in `environment`, and the audit does too.
Expansion limits are 48 levels, 131072 nodes and
4194304 code units.

Use `extends: base` within a document or
`extends: {file: shared.yaml, service: base}` with an explicit library.
Run `moon run cmd/main -- plan compose.yaml --library shared.yaml`.
Supply libraries after the stack, once per file, matching labels exactly.
Library services are not deployment roots. Use sibling filenames without
directory components when inheriting env files. Parents are applied first
within each layer, with separate declaration pointers. Cycles and chains
longer than 32 services fail. Only the audited service fields participate.
Use `load_compose_yaml` or `load_compose_bundle(sources, libraries~)`.
[Compose merge rules](https://docs.docker.com/reference/compose-file/merge/)

### Audit Compose profiles and dependencies

With no profile selection, a YAML target includes services without profiles.
Set `"profiles": ["ops"]` to also include services in `ops`, or
`"profiles": ["*"]` to enable every profile. When `"services"` lists
explicit roots, their profiles can be activated automatically. The audit
includes the roots and their transitive `depends_on` services. Same-profile
peers outside that closure remain out of scope.

Only selected services contribute env files and container requirements.
Assembly also captures names needed for required interpolation checks in
unselected services. For example, a debug service behind a disabled profile
can still prevent loading if it references `${DEBUG_TOKEN:?missing}`.

Short and long dependency declarations are supported. An undefined dependency,
a disabled required dependency, or a cycle in the selected graph reports the
offending YAML location. A defined dependency gated by a disabled profile is
skipped when it has `required: false`. The merged long form requires
`condition` and validates an optional `restart` flag. Container lifecycle checks
and implicit dependencies such as `links` and `network_mode: service:...` are
outside this audit. A YAML target's local `required` map can include services
reached through `depends_on`. The JSON audit commands use their existing
explicit service scope.
[Compose profiles](https://docs.docker.com/compose/how-tos/profiles/) · [Compose depends_on](https://docs.docker.com/reference/compose-file/services/#depends_on)

The [profile fixture](examples/compose-options/) models a Nextcloud deployment
with a maintenance job and an optional metrics service. Assemble its four
redacted inventories and audit the layered configuration without starting any
containers.

```console
moon run cmd/main -- assemble-yaml examples/compose-options/policy.json default examples/compose-options/compose.yaml examples/compose-options/compose.production.yaml |
  moon run cmd/main -- assemble-yaml - operations examples/compose-options/compose.yaml examples/compose-options/compose.production.yaml |
  moon run cmd/main -- assemble-yaml - maintenance examples/compose-options/compose.yaml examples/compose-options/compose.production.yaml |
  moon run cmd/main -- assemble-yaml - all examples/compose-options/compose.yaml examples/compose-options/compose.production.yaml |
  moon run cmd/main -- check-yaml - examples/compose-options/compose.yaml examples/compose-options/compose.production.yaml
```

The command exits 1 for the fixture's deliberately empty or missing bindings.
The default target reports an empty `REDIS_HOST`. The maintenance target
also reports the missing `NEXTCLOUD_TRUSTED_DOMAINS` in the maintenance job
and skips the unrelated diagnostics service. The all-profiles target also
reports the cleared metrics binding. Findings carry states and source
locations.

### Generate a variable capture plan

Run `plan BASE.yaml [OVERRIDE.yaml ...]` for the ordered env-file declarations
and host variable occurrences. The report gives each reference's operator,
the enclosing branch conditions, and its source location. The host name list
includes every potential input to those branches. For example, a fallback
variable in `${A:-${B}}` is marked as conditional on `A` being unset or empty.
Required checks have an empty `when` array even inside a conditional operand.

```console
moon run cmd/main -- plan --host-names examples/nextcloud/compose.yaml examples/nextcloud/compose.production.yaml | moon run cmd/main -- inventory-host -
```

The example plans `DB_PASSWORD` and `ROTATED_DB_PASSWORD`. Run the pipeline in
the deployment job to capture their availability states, then pass its output
to `set-inventory`. The plan lists env-file paths and their declared formats
without reading the files. A YAML plan spans every service, including profiled
services. It includes interpolation references in declarations later cleared by
a merge directive. Library callers can use `YamlProject::inventory_plan`
or `plan_inventory` for a Compose-shaped JSON document.

### Capture a CI job's host inventory

List the requested variable names in a strict JSON array. Run the command in
the job whose process environment represents a deployment target.

```console
moon run cmd/main -- inventory-host examples/nextcloud/host-names.json
```

For example, if the job supplies `DB_PASSWORD` and leaves `POSTGRES_HOST`
empty, the command emits
`{"DB_PASSWORD":"nonempty","POSTGRES_HOST":"empty"}`. An unset name is omitted.
Copy the object into the target's `host` field before running `check` or
comparing revisions. The input accepts up to 4,096 unique names, each
at most 256 code units. The CLI uses the current process environment and its
platform's name lookup rules. MoonBit callers can use `inventory_from_host`
with their own lookup function.

### Assemble a policy without editing inventory JSON by hand

Input JSON documents, generated inventory fragments and assembled policies
are limited to 1,048,576 UTF-16 code units each. JSON depth is limited to 48
containers including the root and ignored metadata. The CLI omits the final
newline when the payload exactly fills the document limit. An oversized
fragment or combined policy fails with exit 2 and empty stdout. A raw env
file within the input limit can expand beyond this budget when converted
to named availability states.

Use `assemble-yaml` to build a complete inventory for one target from the
current process environment and its service env files.

```console
moon run cmd/main -- assemble-yaml examples/env-file/policy.json production examples/env-file/compose.yaml examples/env-file/deploy/production.yaml | moon run cmd/main -- check-yaml - examples/env-file/compose.yaml examples/env-file/deploy/production.yaml
```

The example resolves `PRODUCTION_BINDING` from an earlier env file and
records the missing optional file as `null`. Relative env-file paths resolve
from the base Compose file directory. Files are evaluated in service declaration
order, with project variables taking precedence over the service's inline
bindings and earlier file values as fallback. Run the command in the process
environment that represents the deployment. The output replaces only the
selected target's host and file inventories and preserves its service selection
and requirements.

If two declarations resolve the same env-file path to different availability
states, assembly reports a conflict with the declaration location. A missing
required file is recorded in the policy and reported by `check-yaml`.
For library integration, use `YamlProject::env_file_paths` and
`YamlProject::assemble_policy`.

In a CI job with `DB_PASSWORD` set, capture the selected variables, replace
production's host inventory, and check the Nextcloud candidate:

```console
moon run cmd/main -- inventory-host examples/nextcloud/host-names.json | moon run cmd/main -- set-inventory examples/nextcloud/policy.json production - | moon run cmd/main -- check examples/nextcloud/after.json -
```

`set-inventory` accepts a fragment file or `-` for standard input. Its output
is a complete policy and can be saved separately. Host state is replaced as a
snapshot, so unlisted keys are removed. Pass `--env-file ./path.env` to replace
only that exact file entry. A JSON `null` file fragment records a known absent
file. Targets, other inventories, and service requirements are preserved.
MoonBit callers can use `set_inventory`.

### Generate an inventory for a raw env file

For a service `env_file` declared with `format: raw`, run:

```console
moon run cmd/main -- inventory-raw examples/nextcloud/postgres.raw.env
moon run cmd/main -- examples/nextcloud/raw-env-compose.json examples/nextcloud/raw-env-compose.json examples/nextcloud/raw-env-policy.json
```

The first command emits a sorted JSON object containing variable names and
availability states. Paste it at the corresponding path in a target's
`files` map. In the second command, a nonempty host assignment overrides the
empty file password and the audit passes.

The converter accepts UTF-8 explicit `NAME=VALUE` assignments with an
optional initial BOM, blank lines, full-line comments, and LF or CRLF.
Spaces and tabs before a declaration are ignored. Everything after the first
`=` is literal, so quotes, spaces and dollar signs count as content. Bare
names, duplicate assignments, shell syntax before the delimiter, and embedded
carriage returns or NUL are rejected with line numbers. Use this adapter only
for the raw format. The default Compose dotenv format has different quoting
and interpolation rules. The limits are 1,048,576 code units per file and
16,384 per line. MoonBit callers can use `inventory_from_raw_env`.
[Compose raw format](https://github.com/compose-spec/compose-spec/blob/main/spec.md#format) · [Docker CLI raw parser behavior](https://github.com/docker/cli/blob/master/pkg/kvfile/kvfile.go)

### Generate an inventory for a default-format env file

```console
moon run cmd/main -- inventory-env examples/env-file/override.env --scope examples/env-file/scope.json --previous examples/env-file/previous.json
```

The adapter follows default-format service `env_file` quoting, comments and
interpolation. It supports multiline quoted values, names with dots, hyphens
and square brackets, and LF or CRLF. Output contains only the names touched by this file and their
`empty`, `nonempty` or `unset` state. Unmentioned names remain absent from the
fragment. An unresolved bare name records `unset` unless an earlier assignment
already supplies it. A missing required interpolation returns a line-numbered error.
A bare name on the last line needs a line break after it. Compose v2.40.3 drops
the name otherwise, so the adapter rejects the file. Text after a closing quote
is accepted only as a comment.

Supply `--scope` with the effective redacted interpolation context. Combine
project environment and explicit service environment by taking the project
state first where both define a name. Pass cumulative earlier env-file states
in `--previous` when the service uses multiple files. The current file can
refer to earlier assignments, with `--scope` taking precedence. Both inputs
default to an empty inventory. The sample carries the fragment through to a
deployment check using the exact Compose file path.

```console
moon run cmd/main -- inventory-env examples/env-file/override.env --scope examples/env-file/scope.json --previous examples/env-file/previous.json | moon run cmd/main -- set-inventory examples/env-file/policy.json production - --env-file ./override.env | moon run cmd/main -- check-yaml - examples/env-file/compose.yaml
```

MoonBit callers can use
`inventory_from_env_file`. [Compose env-file syntax](https://github.com/compose-spec/compose-spec/blob/main/spec.md#env_file)

### Use the YAML audit as a PR check

Copy [the workflow example](examples/github-actions/compose-audit.yml) to
`.github/workflows/compose-audit.yml`. Set the repository variable
`COMPOSE_ENV_AUDIT_REF` to a published auditor commit that contains the
workflow helper. Commit a redacted policy as `.github/compose-audit.json` and
adjust the base and override paths in the workflow to match the deployment.

The check reads the baseline and candidate revisions separately. Its job
summary groups findings and policy removals by deployment target and shows
source locations. `review-yaml-policy` is the command behind this check.
It reports deleted targets, services dropped from scope, and removed effective
required keys. Moving an equivalent requirement between a global rule and
target-specific rules preserves coverage.

The command also replays baseline rules with the candidate declarations and
inventory. It reports apparent fixes whose original conditions still fail
as `unverified_resolved`. An absent candidate inventory for a baseline service
produces a separate diagnostic. The gate allows existing findings. New findings,
policy removals, or unavailable baseline checks exit 1. Invalid inputs exit 2.
[GitHub Actions job summaries](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-commands#adding-a-job-summary)

```console
moon run cmd/main -- review-yaml-policy examples/nextcloud/yaml-policy.json examples/nextcloud/yaml-policy-relaxed.json --before examples/nextcloud/compose.yaml examples/nextcloud/compose.production.yaml --after examples/nextcloud/compose.yaml examples/nextcloud/compose.production.yaml
```

The example removes the production database password requirement while the
password is still empty. It reports one policy removal and one unverified
resolution. MoonBit callers can use `review_yaml_policy`.

## Compare deployment inventories

Use the candidate policy as the third argument and pass the historical policy
with `--before-policy`. Each revision uses its own inventory and required keys.
For example, this detects an inventory regression even with identical Compose
declarations.

```console
moon run cmd/main -- examples/nextcloud/after.json examples/nextcloud/after.json examples/nextcloud/policy.json --before-policy examples/nextcloud/fixed-policy.json
```

The JSON report lists the resulting production findings under `introduced`.
From a library call, use `audit_transition(before, after, before_policy=old,
after_policy=new)` for this comparison.

Add `--delta` to review the full change in findings. This selects JSON version
2 with `introduced`, `persisting` and `resolved` lists. Resolved findings use
baseline pointers. The other two lists use candidate pointers. A declaration
moving to another position does not by itself change finding identity.
Each occurrence matches at most once. Matches at unchanged locations take
priority over moved occurrences. A new duplicate is a regression.
YAML policy review treats deletion of a previously selected service as
unavailable baseline coverage, even without explicit service requirements.

```console
moon run cmd/main -- examples/nextcloud/after.json examples/nextcloud/after.json examples/nextcloud/fixed-policy.json --delta --before-policy examples/nextcloud/policy.json
```

The corrected production inventory clears the Nextcloud findings and produces
exit code 0. Existing integrations receive version 1 by default. In MoonBit,
use `Report::persisting`, `Report::resolved` or `Report::to_delta_json`.

## Library and verification

To investigate a particular key, run `explain` with one Compose snapshot and
its policy. For example, the production database password resolves as empty
and the finding identifies the missing `DB_PASSWORD` reference.

```console
moon run cmd/main -- explain examples/nextcloud/after.json examples/nextcloud/policy.json production db POSTGRES_PASSWORD
```

The trace lists env-file contributions first and any inline or inherited
assignment last. It includes the effective availability, declaration pointers,
and relevant findings without printing expression text or values. A key with no
declaration has state `missing` and an empty steps list. A valid query exits 0
even if it reports findings. Use the audit command to gate deployment.
MoonBit callers can use `explain_binding` with the same inputs.

Use `explain-yaml` to investigate a binding in a layered Compose stack:

```console
moon run cmd/main -- explain-yaml examples/nextcloud/yaml-policy.json production db POSTGRES_PASSWORD examples/nextcloud/compose.yaml examples/nextcloud/compose.production.yaml
```

The example marks the production override on line 4 as effective. The
`interpolation` entries show that `DB_PASSWORD` selected the alternate
branch and the missing `ROTATED_DB_PASSWORD` selected an empty default.
The trace includes only variables consulted during evaluation and reports
their availability states. Declaration locations carry one-based YAML line
and column numbers. Env-file entries point to the YAML `env_file`
declaration, since the policy holds redacted availability states for those
files. Optional files recorded as absent appear with `present: false`.
MoonBit callers can use `YamlProject::explain_binding` for the same trace.

Import `cn-cheems/compose-env-audit` and call `audit(before, after, policy)`.
Use `Report::passed` for CI, `Report::findings` for the full candidate result,
`Report::introduced` for new finding identities and `Report::to_json` to export.
`InputError` carries a location and a corrective message.

```console
moon run --deny-warn scripts/verify.mbtx
```

The verification script exercises the library on four targets and runs the
failing and corrected CLI cases on Wasm and native. It uses the pinned compiler
`1.0.0-rc3+59b6157b9`, Node.js for JavaScript, and a local C toolchain for native.
Linux CI also compares the YAML example against Docker Compose v2.40.3 using
`moon run --deny-warn scripts/verify-compose.mbtx`. The comparison covers the
merge directives, repeated env files, inherited services and default, enabled,
explicitly selected, and wildcard profile scopes, plus boolean environment
values and required operands.
A separate CI job runs the published library example outside the checkout.
The project design and roadmap are in [DESIGN.md](DESIGN.md).

## License and sources

- Project code uses [Apache-2.0](LICENSE).
- The `nc` and `db` environment declarations in `examples/nextcloud` are adapted
  from Docker's Nextcloud/PostgreSQL sample under CC0-1.0. The before example
  retains the relevant declarations. The candidate and inventories model a
  credential migration using fictional deployment targets and availability
  states. [Docker sample](https://github.com/docker/awesome-compose/blob/master/nextcloud-postgres/compose.yaml) · [CC0 license](https://github.com/docker/awesome-compose/blob/master/LICENSE)
- The CLI depends on MoonBit Async, distributed under Apache-2.0.
  [Dependency source](https://github.com/moonbitlang/async)
- The raw inventory adapter uses Docker's format documentation as a behavioral
  reference. Its MoonBit implementation and raw-env examples were written for
  this project. [Docker CLI license](https://github.com/docker/cli/blob/master/LICENSE)
- YAML parsing uses [moonbit-community/yaml](https://mooncakes.io/docs/moonbit-community/yaml%400.0.10)
  under the MIT license. The layered YAML sample adapts the same CC0-1.0
  Nextcloud example referenced above.
- Default env-file availability is checked against Docker Compose v2.40.3.
  Compose's parser and lookup behavior provided the reference for the MoonBit
  implementation. [Compose dependency version](https://github.com/docker/compose/blob/v2.40.3/go.mod) · [compose-go Apache-2.0 license](https://github.com/compose-spec/compose-go/blob/v2.9.1/LICENSE)
- The profile fixture and tests were written for this project under
  Apache-2.0. The Compose merge and profile references linked above, and
  Docker Compose v2.40.3, provided the expected behavior.
- The load-time interpolation tests use synthetic data under Apache-2.0 and
  compare against [compose-go substitution behavior](https://github.com/compose-spec/compose-go/blob/v2.9.1/template/template.go#L281-L336).
