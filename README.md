# ComposeEnvAudit

Audit container environment bindings before a Compose release. The report names
the deployment target, service, container key, referenced host key and declaration
pointer. Reviewers can see both the candidate findings and the ones introduced
by the change. Policy inventories record names and availability states.

## Run the example

### Try a native build

From a successful Verify run, download the artifact for your operating system
and CPU architecture. Unzip the artifact, then run the commands below in the
extracted preview directory. On Windows replace `./compose-env-audit` with
`.\compose-env-audit.exe`.
[Verify builds](https://github.com/cn-cheems/compose-env-audit/actions/workflows/verify.yml)

```console
tar -xzf compose-env-audit.tar.gz
./compose-env-audit check examples/nextcloud/after.json examples/nextcloud/fixed-policy.json
```

Each preview includes the executable, the sample policy and Compose inputs,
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

## Supply your own deployment inventories

Use strict UTF-8 JSON with a Compose `services` object. The audited fields are
`environment` and `env_file`. A map value of `null` or a bare list key inherits
the corresponding host variable. Inline assignments override env files even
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

For a Compose YAML project, Docker Compose offers `config --format json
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

Raw YAML, `include`, `extends` and `profiles` are
outside this version's profile. Image defaults, build arguments, commands and
other service fields are outside audit coverage. Interpolation in audited
assignments supports `$VAR`, braced references, `$$`, and the default, required
and alternate operators with or without a colon. [Compose interpolation](https://docs.docker.com/reference/compose-file/interpolation/)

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
comparing revisions. The input accepts up to 4,096 unique portable names, each
at most 256 code units. The CLI uses the current process environment and its
platform's name lookup rules. MoonBit callers can use `inventory_from_host`
with their own lookup function.

### Assemble a policy without editing inventory JSON by hand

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

The converter accepts UTF-8 explicit `NAME=VALUE` assignments with portable
names, optional initial BOM, blank lines, full-line comments, and LF or CRLF.
Spaces and tabs before a declaration are ignored. Everything after the first
`=` is literal, so quotes, spaces and dollar signs count as content. Bare
names, duplicate assignments, shell syntax before the delimiter, and embedded
carriage returns or NUL are rejected with line numbers. Use this adapter only
for the raw format. The default Compose dotenv format has different quoting
and interpolation rules. The limits are 1,048,576 code units per file and
16,384 per line. MoonBit callers can use `inventory_from_raw_env`.
[Compose raw format](https://github.com/compose-spec/compose-spec/blob/main/spec.md#format) · [Docker CLI raw parser behavior](https://github.com/docker/cli/blob/master/pkg/kvfile/kvfile.go)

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

Import `cn-cheems/compose-env-audit` and call `audit(before, after, policy)`.
Use `Report::passed` for CI, `Report::findings` for the full candidate result,
`Report::introduced` for new finding identities and `Report::to_json` to export.
`InputError` carries a location and a corrective message.

```console
moon run --deny-warn scripts/verify.mbtx
```

The verification script exercises the library on four targets and runs the
failing and corrected CLI cases on Wasm and native. It uses the pinned compiler
`0.10.22+124d61d05`, Node.js for JavaScript, and a local C toolchain for native.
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
