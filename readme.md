# agy-admin — Antigravity Agent Plugin & Weaver → CUE (v0.18.1) Stack Registry

This repository ships **`agy-admin`**, a native **Antigravity Agent Plugin** (`plugin.json`, `hooks.json`, `agents/agy-admin.md`, `rules/AGENTS.md`, `skills/`, and the Go CLI/hook binary `cmd/agy-admin`) backed by the **Weaver-first → CUE unification** contract pipeline for `github.com/agy-admin/agy-admin-go@v0` (`contracts/registry.cue` **v0.0.5**).

Instead of cross-repo hook projection (e.g., copying `.agents/hooks.json` and `swarm_guard.py` from `dotfiles/swarm.cue` into each repository), install `agy-admin` once and tune target projects locally via `<workspace>/.agents/agy-admin.{cue,json}` or `<workspace>/.admin/contracts/agy/swarm/profile.cue`.

## Installing `agy-admin` into Other Projects

### 1. Global Install (Applies Across All Workspaces)

```bash
# From a local clone (builds/installs the Go CLI and registers the plugin)
just install-plugin

# Or directly via Antigravity CLI from a local path or GitHub URL
agy plugin install /path/to/agy-admin-golang
agy plugin install https://github.com/fatb4f/agy-admin-golang
```

Hooks automatically resolve each workspace's local policy overlay from `cwd` / `workspacePaths` and cache the compiled Go binary in `$PLUGIN_DATA/bin/agy-admin` on first run if `agy-admin` is not already pre-built.

### 2. Workspace-Scoped Install (Single Target Project)

Register this repository inside a target project's `.agents/plugins.json`:

```json
{
  "entries": [
    {
      "path": "/path/to/parent-dir-containing-agy-admin-golang",
      "include_only": ["agy-admin-golang"]
    }
  ]
}
```

Or copy/install the plugin directory under `<target-project>/.agents/plugins/agy-admin/`.

### 3. Selecting the Bundled Main Agent & Tuning Per-Project Policy

* Start a session with the bundled governance agent: `agy --agent agy-admin`
* Create `<target-project>/.agents/agy-admin.cue` (highest precedence), `.agents/agy-admin.json`, or keep an existing `.admin/contracts/agy/swarm/profile.cue` (`profile.guardPolicy` is discovered automatically):

```cue
// <target-project>/.agents/agy-admin.cue
maxSwarmSteps: 120
gdriveMode:    "readonly-only"
blockedCommands: [
	{
		id:       "no-force-push"
		pattern:  "git\\s+push\\b.*(--force|-f\\b)"
		decision: "deny"
		reason:   "Force pushes are disallowed in this workspace."
	},
]
```

* Verify any project's policy overlay fail-closed:

```bash
agy-admin policy check --workspace /path/to/target-project
agy-admin policy show --workspace /path/to/target-project
```

## Architecture & Four-Stage Flow

```text
Stage 1: semconv/model/manifest.yaml
   └─ Single direct dependency on semantic-conventions-genai
      (transitively pulls core semantic-conventions v1.46.0)
          │
          ▼  weaver registry check  (Rego policies: opentelemetry-weaver-packages)
          ▼  weaver registry package (replaces deprecated `weaver registry resolve`)
Stage 2: semconv/templates/registry/cue/
   └─ weaver.yaml + semconv.cue.j2 (MiniJinja over materialized schema)
          │
          ▼  weaver registry generate
          ├─▶ cue.mod/gen/otel_semconv/semconv_gen.cue (#AttributeKey, #AttributeValue, #SpanSpec, #WorkflowStage, #WorkflowStageSpan)
          ├─▶ Go instrumentation constants (optional target)
          └─▶ Markdown docs via templates/docs/markdown (optional target)
Stage 3: contracts/  (CUE v0.18.1 + @experiment flags)
   ├─ Parallel inputs: cue get go (allGoSubPackages) & cue import jsonschema (allJsonSchemas)
   ├─ Weaver inputs:   allWeaverUpstreams -> cue.mod/gen/otel_semconv/
   └─ Lattice unification + function contracts:
      ├─ contracts/agy/ (telemetry_contracts, manual_schemas, runtime_policy, swarm_guard, plugin_manifest)
      └─ contracts/basic_workflow/main.cue composing 6 schema-delimited fragments:
         conversation | planning | git_worktree | pull_request | ci_checks | telemetry
          │
          ▼  cue fmt && cue vet -c ./contracts/...
Stage 4: Go Runtime Evaluation (cue_go_api / pkg/guard)
   └─ embed.FS -> load.Config.FS -> cuelang.org/go (v0.18.1) Validate (`agy-admin guard <tree|seed|topology|workflow|merge|span>`)
```

## Key Files

| Path | Purpose |
| --- | --- |
| `plugin.json` / `hooks.json` | Native Antigravity Agent Plugin manifest (Draft 2020-12) and lifecycle hooks (`PreInvocation`, `PreToolUse`, `Stop`), projected from `contracts/agy/plugin_manifest.cue` and verified by `integrity.cue` + `agy plugin validate --strict .`. |
| `agents/agy-admin.md` | Bundled `mainAgent: true` / `subagent: true` governance agent (`agy --agent agy-admin`). |
| `rules/AGENTS.md` | Always-on plugin governance rules (CUE v0.18.1 authority, per-workspace policy overlays, swarm discipline, redaction). |
| `skills/{agy-admin-policy,agy-admin-gates}/` | Progressive-disclosure skills for managing per-workspace guard overlays and running embedded CUE contract gates. |
| `cmd/agy-admin/` & `scripts/agy-admin-hook.sh` | Go CLI (`hook`, `policy`, `guard <tree\|seed\|topology\|workflow\|merge\|span>`, `version`) with embedded CUE contracts (`embed.go`) and fail-closed hook launcher (`PLUGIN_DATA` cached build). |
| `scripts/workflow_*.sh` | Contract-gated Basic Workflow orchestration and cleanup scripts (`workflow_lib.sh`, `workflow_seed_integration.sh`, `workflow_create_worker.sh`, `workflow_open_pr.sh`, `workflow_cleanup_worktree.sh`, `workflow_verify.sh`) driving locked `integration/main`, unlocked worker worktrees, PR creation, and immediate post-merge pruning via `agy-admin guard`. |
| `pkg/hookguard/` | Go runtime hook engine (`PreInvocation`, `PreToolUse`, `Stop`), shell-segment `gdrive mutate` + regex command guard, POSIX-flocked ledger, and cached CUE/JSON per-workspace policy resolver. |
| `contracts/agy/{swarm_guard,plugin_manifest}.cue` | Authoritative `#SwarmGuardPolicy`, `#WorkspacePolicyOverlay`, `mergeGuardPolicy`, `pluginManifest`, and `pluginHooks` contracts. |
| `contracts/basic_workflow/{main.cue,{conversation,planning,git_worktree,pull_request,ci_checks,telemetry}/fragment.cue}` | Unified basic workflow contract package composing 6 schema-delimited fragments (`conversation`, `planning`, `git_worktree`, `pull_request`, `ci_checks`, `telemetry`) and exporting `#BasicWorkflowEnvelope`, `#MergeEvidence`, `admitSeed`, `validateWorktreeTopology`, `validateBasicWorkflow`, and `evaluateMergeReadiness`. |
| `contracts/registry.cue` | Unified v0.0.5 registry covering all 10 domains (`git`, `github`, `gh`, `cue`, `cue_go_api`, `otel`, `weaver`, `genai`, `agy_cli`, `agy_desktop`), `cueExperiments`, and derived views (`allGoSubPackages`, `allJsonSchemas`, `allWeaverUpstreams`). |
| `scripts/weaver_resolve_and_check.rs` | RFC 3502 `cargo +nightly -Zscript` (`---` frontmatter) bridge matching `#WeaverBridgeRequest` / `#WeaverBridgeResponse`; executes `weaver registry check --v2`, `package --v2`, and `generate --v2`. |
| `semconv/model/manifest.yaml` | Local `agy.*` Weaver V2 registry definition manifest (`file_format: definition_manifest/2.0`) declaring `semantic-conventions-genai` as its single direct dependency. Isolated under `model/` so `weaver` does not parse `semconv/templates/**/*.yaml` as semconv YAML. |
| `semconv/templates/registry/cue/` | Weaver Forge config (`weaver.yaml`) and MiniJinja template (`semconv.cue.j2`) emitting `semconv_gen.cue` (including `#WorkflowStage` and `#WorkflowStageSpan`). |
| `contracts/agy/telemetry_contracts.cue` | CUE v0.18.1 policy and function-contract layer unifying Weaver-generated semconv types with `agy` runtime rules. |
| `contracts/agy/manual_schemas.cue` | Closed `#{...}` CUE definitions for Antigravity config, native hook I/O protojson contracts, and CLI JSON payloads (`sidecar.json`, `config.json`, `hooks.json`, `mcp_config.json`, headless JSON/NDJSON). |
| `contracts/agy/runtime_policy.cue` | `@experiment(functions, openlists, try, shortcircuit)` dual MCP path check, Desktop-only sidecar admission gate, and OTel resource bindings. |
| `contracts/common/weaver_bridge.cue` | `#WeaverBridgeRequest` / `#WeaverBridgeResponse` contract schemas and exported `defaultBridgeRequest`. |
| `integrity.cue` | Module-root `@extern(embed)` cross-artifact referential integrity check (`contracts/registry.cue` ↔ `semconv/model/manifest.yaml` ↔ `weaver.yaml`, plus `plugin.json` ↔ `upstream.#agy_cli_plugin_schema` ↔ `agy.pluginManifest` and `hooks.json` ↔ `agy.pluginHooks`). |
| `pkg/guard/{loader,weaver_eval,seed_guard}.go` | Native `load.Config.FS` loader (`embed.FS` / `fs.FS`), Weaver bridge validator, and fail-closed worktree seed, worktree topology, basic workflow, CI merge readiness, and telemetry span evaluators. |
| `justfile` | Task runner driving `just check`, `just vet`, `just test`, `just plugin-validate`, `just plugin-gen`, `just build`, `just install-plugin`, `just show-sync`, `just sync-go`, `just sync-json-schemas`, `just weaver-gen`, and `just weaver-diff`. |

## Stage 1: Weaver Registry Manifest

Weaver V2 definition manifests currently support **at most one direct dependency**. Declare `open-telemetry/semantic-conventions-genai` so Weaver inherits `open-telemetry/semantic-conventions` (`v1.46.0`) transitively:

```yaml
# semconv/model/manifest.yaml
file_format: definition_manifest/2.0
schema_url: https://github.com/agy-admin/agy-admin-go/schemas/0.1.0
stability: development
description: Custom agy.* telemetry conventions extending GenAI and core OTel conventions.
dependencies:
  - schema_url: https://opentelemetry.io/schemas/semconv-genai-dev/0.2.0-unreleased
    registry_path: https://github.com/open-telemetry/semantic-conventions-genai.git@main[model]
```

> **Note:** Check `semantic-conventions-genai`'s pinned `semantic-conventions` version whenever upgrading `otel_semconv.ref` in `contracts/registry.cue`: `main` (`0.2.0-unreleased`) pins `v1.46.0`, whereas tag `v0.1.0` pinned `v1.45.0`.

## Stage 2: Weaver Forge → CUE Projection

`semconv/templates/registry/cue/weaver.yaml`:

```yaml
params:
  cue_package: otel_semconv

templates:
  - template: "semconv.cue.j2"
    filter: "."
    application_mode: single
    file_name: "semconv_gen.cue"
```

When writing `semconv.cue.j2`, match the schema version your installed `weaver` emits:

* **V2 materialized (forge) schema** (current Weaver with `--v2`): `weaver registry generate --v2` expands attribute indexes into `ctx.registry.attributes` and inlines full attribute objects (`key`, `type`, `requirement_level`) directly on `ctx.registry.spans[*].attributes`. By contrast, the packaged **V2 resolved schema** emitted by `weaver registry package --v2` stores `attribute_catalog` plus integer `base` indexes.
* **V1 resolved schema** (legacy default without `--v2`): iterates `ctx.groups`.

Generate using the materialized output directly rather than round-tripping through `weaver registry json-schema` (which describes Weaver's own document formats, not your telemetry attributes).

## Stage 3: CUE v0.18.1 + Experiments Layer

`contracts/registry.cue` tracks:

```cue
cueExperiments: ["functions", "openlists", "try", "shortcircuit"]
```

* **Per-file opt-in:** Enable language experiments at the top of files that use them (`@experiment(functions, openlists, try, shortcircuit)`).
* **`embed` stability:** `embed` (`3264-embed.md`) is a **global** `CUE_EXPERIMENT` that has been stable since `v0.14.0`; do not add `"embed"` to `cueExperiments` or `@experiment(embed)` headers (rejected as `unknown experiment "embed"` in `cue v0.18.1`).
* **Stable `v0.18.0+` syntax (`aliasv2` & `explicitopen`):** Both are permanently enabled in `v0.18.0+`. Use postfix aliases (`[#DomainID]~(ID, _)` instead of `[ID=#DomainID]`), and when embedding a struct definition (`#A`), use `#A...` if the enclosing struct needs to remain open for additional fields.

## Stage 4: Baseline Validation Commands

Run sequentially or invoke via `cargo +nightly -Zscript scripts/weaver_resolve_and_check.rs`:

```bash
# 1. Validate & package the Weaver registry (replaces deprecated `resolve`)
#    Note: model/ is isolated from templates/ so Weaver does not scan weaver.yaml as semconv YAML.
weaver registry check --v2 \
  -r ./semconv/model \
  -p ./upstream/opentelemetry-weaver-packages/policies \
  --diagnostic-format json

weaver registry package --v2 \
  --include-unreferenced \
  -r ./semconv/model \
  -o ./semconv/dist \
  --resolved-registry-uri resolved.yaml

# 2. Generate CUE contracts from the materialized V2 model
#    (reading from ./semconv/dist requires published dependency schema_urls;
#     local -dev/-unreleased dependencies resolve cleanly from ./semconv/model)
weaver registry generate --v2 \
  --include-unreferenced \
  -r ./semconv/model \
  -t ./semconv/templates \
  cue \
  ./cue.mod/gen/otel_semconv

# 3. Format and validate all CUE contracts
cue fmt ./cue.mod/gen/otel_semconv/semconv_gen.cue ./contracts/...
cue vet -c ./contracts/...
```

For runtime evaluation (`cue_go_api`), confirm `cue.mod/module.cue` specifies `language: version: "v0.18.1"` and pass `embed.FS` directly into native `load.Config.FS` via `pkg/guard/loader.go` (`FS` and `Overlay` are mutually exclusive in `cuelang.org/go v0.18.1`). Run `just check` (`just vet` + `just test` + `just plugin-validate`), `just show-sync`, `just weaver-gen`, `just plugin-gen`, or `just weaver-diff <baseline>` to drive the pipeline.

### Embedded CLI Guard Subcommands (`agy-admin guard`)

Evaluate JSON payloads fail-closed against the embedded `contracts/basic_workflow` and `contracts/agy` contract packages:

* `agy-admin guard tree --input tree.json [--policy tree-policy.json]` — evaluates `basic_workflow.validateTree` (delegating to `git_worktree.validateTree`).
* `agy-admin guard seed --input seed.json [--policy tree-policy.json]` — evaluates `basic_workflow.admitSeed` (delegating to `git_worktree.admitSeed`).
* `agy-admin guard topology --input topology.json [--policy hygiene-policy.json]` — evaluates `basic_workflow.validateWorktreeTopology` (enforcing locked `integration/main`, `~/src/worktrees/*` root, and immediate post-merge worker pruning).
* `agy-admin guard workflow --input workflow.json` — evaluates `basic_workflow.validateBasicWorkflow` over `#BasicWorkflowEnvelope` (conversation, required OPEN milestone + parent/sub-issue planning, worktree seed/cleanup topology, PR lifecycle, and workflow/stage OTel spans with redaction).
* `agy-admin guard merge --input evidence.json [--policy gate-policy.json]` — evaluates `basic_workflow.evaluateMergeReadiness` over `#MergeEvidence` (required checks, branch protection, promotion gate, and telemetry sign-off).
* `agy-admin guard span [--input attrs.json] [--redaction=true|false]` — evaluates `agy.#ValidateSpanExport`.

### Basic Workflow Orchestration & Cleanup Scripts (`scripts/workflow_*.sh`)

* `./scripts/workflow_seed_integration.sh` — seeds or syncs the locked `integration/main` worktree from `main` HEAD (representing the milestone parent issue), gated by `agy-admin guard seed` and optional `guard topology`.
* `./scripts/workflow_create_worker.sh` — creates an unlocked worker worktree under `~/src/worktrees/<repo>/*` from `integration/main` HEAD for a milestone sub-issue, gated by `agy-admin guard seed`.
* `./scripts/workflow_open_pr.sh` — opens worker PRs targeting `integration/main` (`Closes #<sub-issue>`, rejecting direct parent-issue closes) or integration PRs targeting `main` from locked `integration/main` (`Closes #<parent-issue>`, default `--draft`).
* `./scripts/workflow_cleanup_worktree.sh` — removes and prunes merged worker worktrees (`git worktree remove` + `git worktree prune`), deletes merged local worker branches, and verifies via `agy-admin guard topology` and optional `guard workflow`.
* `./scripts/workflow_verify.sh` — builds live `#TreeSnapshot` / `#WorktreeTopologySnapshot` JSON and evaluates `agy-admin guard <tree|seed|topology|workflow|merge|span>`.

### Interactive Shell Setup (`.envrc`)

An optional [`.envrc`](.envrc) sets toolchain overrides (`RUSTC_WRAPPER`, `CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER`, `WEAVER_BIN`), adds `./scripts` to `PATH`, and warns via `watch_file` / `log_error` if `cue.mod/gen/otel_semconv/semconv_gen.cue` is missing. It never mutates generated CUE files or runs `weaver` on directory entry, keeping worktree switching fast and CI reproducible without `direnv`.

## Sync Discovery Views in `contracts/registry.cue`

| Derived View | Purpose |
| --- | --- |
| `allGoSubPackages` | Flat list of Go packages for `cue get go`. |
| `allJsonSchemas` | Deduplicated hosted `*.json` schemas for `curl` + `cue import jsonschema`. |
| `allWeaverUpstreams` | `weaver_yaml` repositories (`otel_semconv`, `otel_weaver`, `otel_weaver_packages`, `otel_semconv_genai`) with pinned refs. |

## Related References

* [OpenTelemetry Weaver](https://github.com/open-telemetry/weaver) (`docs/usage.md`, `schemas/semconv-schemas.md`)
* [OpenTelemetry Weaver Examples](https://github.com/open-telemetry/opentelemetry-weaver-examples)
* [OpenTelemetry Weaver Packages](https://github.com/open-telemetry/opentelemetry-weaver-packages)
* [OpenTelemetry GenAI Semantic Conventions](https://github.com/open-telemetry/semantic-conventions-genai)
* [CUE Experiments Reference](https://cue.dev/docs/reference/experiments/)
* [CUE Proposals (`4484-functions`, `4484-function-contracts`, `3264-embed`, `2939-modules`)](https://github.com/cue-lang/proposal)