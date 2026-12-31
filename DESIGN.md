# ComposeEnvAudit design

ComposeEnvAudit translates service environment declarations into requirements
and evaluates them against explicit deployment inventories. The result identifies
the target, service, destination variable, source variable and JSON Pointer.

## Workflows

1. A service moves a database password from a local literal to a host variable.
   CI compares the old and new Compose declarations. Staging supplies the new
   variable. Production still supplies the old one. The report identifies the
   production service that would receive an empty value.
2. An application requires a credential inside its container. A reviewer removes
   the service binding while the deployment inventory still contains the host
   variable. The repository's required-key policy identifies the missing
   injection. Restoring the declaration clears the finding.
3. A team moves defaults into an env file and keeps an environment override.
   A reviewer identifies a blank override that wins over the nonempty file
   value. Changing the override to a nonempty binding clears the finding.

## Contract

`audit(before, after, policy)` receives three strict JSON documents and returns
a report. `audit_transition` evaluates the revisions against separate policies.
The CLI reads files and emits versioned JSON with exit statuses for
pass, candidate findings and invalid input. Native and Wasm host the CLI. The
pure library is designed for Wasm, Wasm GC, JavaScript and native.

The audited scope is service-level `environment` and `env_file`. Environment
maps and lists, null pass-through, ordered env files, optional-file declarations and common
Compose interpolation operators are supported. Inventories describe whether
a key is empty or nonempty. An absent key means missing. File inventories
represent effective keys after upstream env-file parsing. The auditor handles
no secret values from those inventories.

The inputs are Compose-shaped JSON and an ordered stack of Compose YAML within
the documented audit profile. YAML findings carry declaration locations and
keep earlier interpolations visible through overrides and resets. Removed
bindings do not participate in container value precedence. Required references
can still fail during expansion of unused operands and unselected services.
Those checks run independently of the selected container's value. Environment reset
can therefore reveal an env-file binding. Each layer first resolves a service
with its parents and then merges the result into the earlier layers, because a
directive in the service applies to both while a directive in a parent applies
only to what that parent inherits. Input that Compose resolves unpredictably is
rejected. A target selects services using
profiles, explicit roots and reachable `depends_on` edges. Audit, assembly
and binding explanations use the same selection. Image defaults, command strings,
build arguments and unrelated Compose fields are outside the audit. Required
container keys are stated in the policy. The report covers only these inputs.
Invalid syntax, ambiguous duplicate declarations, missing env-file inventories,
and unrecognized policy fields produce errors. No input file is modified.

## Verification and roadmap

The Nextcloud and PostgreSQL example adapts a public Docker Compose sample to a
two-target deployment. The demo replays a failing PR and a corrected deployment
without containers, credentials or network access.

Inventory planning walks parsed bindings to discover conditional host references
and ordered env-file declarations. Inventory adapters capture availability from
raw and default-format service env files or selected keys in a CI job's
environment. The PR check compares redacted policy snapshots and publishes
introduced findings, verified resolutions, policy removals, and incomplete
baseline checks by target. Baseline replay uses candidate inventory with the
original target scope and required keys. Removing profile coverage is reported
as a policy change. A service falling out of baseline coverage blocks
verification of any apparent resolution for that target.

YAML binding explanations call the same evaluator as the audit and attach
the chosen interpolation branches, declaration coordinates, and env-file
inventory presence to one target, service, and key.

The YAML assembly command generates one target's inventories from the deployment
process and ordered service env files. The policy reader rejects conflicting
per-service availability for a shared literal file path during assembly,
because the policy has one inventory per path per target.
