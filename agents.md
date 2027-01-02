# AGENTS.md — Analysis & Validation Playbook for `agy-admin-golang`

Instructions for `agy` (and any automated coding/review agent) auditing or modifying the **Weaver → CUE (v0.19.0 + proposals)** pipeline.

## Primary Invariant

**Weaver owns telemetry resolution; CUE owns outer unification.** Never propose or implement a workflow that imports raw upstream `weaver_yaml` files into `cue.mod/gen/` first and reconciles them with Weaver later.

## Scope & Source of Truth

1. `contracts/registry.cue` (**v0.0.5**) — single source of truth for:
   * All 10 domains (`_domainCount: 10`).
   * `cueExperiments: ["functions", "openlists", "try", "shortcircuit"]` (`embed` is a global experiment stable since `v0.14.0`, not a per-file experiment).
   * Derived views: `allGoSubPackages`, `allJsonSchemas`, `allWeaverUpstreams`.
2. `scripts/weaver_resolve_and_check.rs` — RFC 3502 `cargo +nightly -Zscript` (`---` frontmatter) bridge wrapping `weaver registry check --v2 | package --v2 | generate --v2`.
3. `semconv/model/manifest.yaml` — Weaver V2 definition manifest (`file_format: definition_manifest/2.0`) defining `agy.*` conventions (isolated under `model/` from `templates/`).
4. `semconv/templates/registry/cue/{weaver.yaml,semconv.cue.j2}` — MiniJinja projection into `cue.mod/gen/otel_semconv/semconv_gen.cue` (including Weaver-derived `#WorkflowStage` and `#WorkflowStageSpan` definitions for the 8 `agy.workflow.*` stage spans).
5. `contracts/agy/{telemetry_contracts,manual_schemas,runtime_policy,swarm_guard,plugin_manifest}.cue` — CUE v0.19.0 policy, manual config & hook I/O schemas, per-workspace swarm/command guard contracts, and Antigravity plugin manifest/hooks definitions.
6. `contracts/basic_workflow/{main.cue,{conversation,planning,git_worktree,pull_request,ci_checks,telemetry}/fragment.cue}` — Unified basic workflow contract package composing 6 schema-delimited fragments (`#BasicWorkflowEnvelope`, `#MergeEvidence`, `admitSeed`, `validateWorktreeTopology`, `validateBasicWorkflow`, `evaluateMergeReadiness`).
7. `integrity.cue` — Module-root `@extern(embed)` cross-artifact referential integrity check (`registry.cue` ↔ `semconv/model/manifest.yaml` ↔ `weaver.yaml`, plus `plugin.json` ↔ `upstream.#agy_cli_plugin_schema` ↔ `agy.pluginManifest` and `hooks.json` ↔ `agy.pluginHooks`).
8. `embed.go`, `pkg/guard/`, `pkg/hookguard/`, `cmd/agy-admin/`, `scripts/agy-admin-hook.sh` & `justfile` — Embedded `ContractFS`, native `load.Config.FS` Go loader, fail-closed hook engine with per-workspace CUE/JSON overlays, CLI binary (`agy-admin guard <seed|topology|workflow|merge|span>`), and task runner (`just check`, `just vet`, `just test`, `just plugin-validate`, `just plugin-gen`, `just build`, `just install-plugin`, `just show-sync`, `just weaver-gen`, `just weaver-diff`).
9. `plugin.json`, `hooks.json`, `agents/agy-admin.md`, `rules/AGENTS.md`, `skills/{agy-admin-policy,agy-admin-gates}/`, `assets/logo.svg` — Native Antigravity Agent Plugin bundle validated strictly by `agy plugin validate --strict .`.

## Deep-Analysis Checklist for `agy`

Audit and report concrete findings (pass/fail + exact line/command evidence) on every item below:

### 1. `contracts/registry.cue` Integrity

* Run `cue vet -c ./contracts/...` and verify zero errors.
* Confirm `#RepoURL` (`=~"^https://github\\.com/..."`) and `url` (`=~"^https://.+"`) contain **no** Markdown link syntax (`[text](url)`).
* Confirm `#IngestionTool` includes `"weaver_package"` and `"weaver_generate"`.
* Confirm `allJsonSchemas` picks up `settings.json` and `plugin.json` cleanly, deduplicated by URL.
* Confirm `allWeaverUpstreams` outputs `otel_semconv` (`v1.46.0`), `otel_weaver`, `otel_weaver_packages`, and `otel_semconv_genai`.

### 2. Weaver Dependency & CLI Lifecycle

* **Single-dependency rule:** Verify `semconv/model/manifest.yaml` uses `file_format: definition_manifest/2.0` and declares **only one** direct dependency (`semantic-conventions-genai`), inheriting `open-telemetry/semantic-conventions` (`v1.46.0`) transitively. Flag any manifest that lists both as sibling dependencies, uses the legacy `registry_manifest.yaml` filename, sits at `semconv/` where Weaver would scan `templates/**/*.yaml`, or uses a placeholder/truncated `registry_path`.
* **No deprecated subcommands & required V2 CLI flags:** Flag any script, doc, or CI workflow calling `weaver registry resolve` or `weaver registry search`. Require `--v2` on `weaver registry check`, `weaver registry package`, and `weaver registry generate`, and positional `<TARGET> <OUTPUT>` on `generate` (`-t ./semconv/templates cue ./cue.mod/gen/otel_semconv`, not `-o`).
* **Version drift:** Compare `otel_semconv.ref` in `contracts/registry.cue` against the core dependency version pinned inside `semantic-conventions-genai`'s `model/manifest.yaml` (`main` pins `v1.46.0`; tag `v0.1.0` pinned `v1.45.0`).
* **Schema format mismatch:** Confirm `weaver registry json-schema` is *not* misused as an attribute schema exporter (it only emits schemas for Weaver's own document formats).

### 3. MiniJinja Template ↔ Weaver Schema Version Alignment

* Inspect the installed `weaver --version` and whether `registry generate --v2` passes a **V2 materialized (forge) schema** (`ctx.registry.attributes`, `ctx.registry.spans` with inlined attribute definitions; distinct from the packaged **V2 resolved schema**, which stores `attribute_catalog` + integer `base` indexes) or a **V1 resolved schema** (`ctx.groups`, legacy default without `--v2`).
* Ensure `semconv.cue.j2` matches that exact context shape and handles:
  * Enum attributes (`type.members` → CUE disjunctions).
  * Primitives & array types (`string`, `int`, `double`, `boolean`, `string[]`, `int[]`, `double[]`, `boolean[]`).
  * Required vs optional attributes (`requirement_level == "required"` vs `?:`).
  * Valid CUE quoting for dotted keys (e.g., `"gen_ai.operation.name"`).
  * Derived workflow stage contracts (`#WorkflowStage` and `#WorkflowStageSpan`) generated directly from `agy.workflow.stage` and the 8 `agy.workflow.*` spans.
* Verify `weaver.yaml` keys (`template` vs `pattern`, `application_mode: single`, `filter: "."`, `file_name: "semconv_gen.cue"`, `params.cue_package`) match the installed Weaver Forge parser.

### 4. CUE v0.19.0 + Proposal Compliance

* Verify the installed `cue version` and `cue.mod/module.cue` `language.version` both match `v0.19.0` (or report exact drift).
* Check every `@experiment(...)` header in `contracts/`:
  * Verify which flags (`functions`, `openlists`, `try`, `shortcircuit`) are supported by the installed `cue` binary via `cue help experiments`.
  * Confirm `@experiment(embed)` is **never** used (`embed` is global and stable since `v0.14.0`; `@experiment(embed)` fails with `unknown experiment "embed"` in `cue v0.19.0`).
  * Verify `aliasv2` postfix syntax (`~X` / `~(K,V)` — e.g., `[#DomainID]~(ID, _)`, not `[ID=#DomainID]`) and `explicitopen` (`#A...`), both stable in `v0.18.0+`.
  * Validate proposal syntax (`#[...]`, `func(...) -> ...`, `try { ... }`, `||` short-circuiting, strict embedding `#A...`) directly with `cue vet -c` rather than assuming draft proposal examples compile verbatim.
* Verify `cue.mod/gen/otel_semconv/semconv_gen.cue` (including `#WorkflowStage` and `#WorkflowStageSpan`) imports cleanly into `contracts/agy/telemetry_contracts.cue` and `contracts/basic_workflow/{conversation,telemetry}/fragment.cue` without circular imports or unintended closed-struct conflicts.

### 5. `cargo +nightly -Zscript` Bridge, Go Runtime Parity & Plugin Gate (G6)

* Check that `scripts/weaver_resolve_and_check.rs` struct fields (`WeaverBridgeRequest`, `WeaverBridgeResponse`) match the exact CUE definitions in `contracts/common`.
* Confirm exit codes, JSON diagnostics (`--diagnostic-format json`), and failure short-circuiting (`check` → `package` → `generate`).
* Verify that `go test ./...` (`just test`) for `cue_go_api` (`cuelang.org/go v0.19.0`, `pkg/guard/loader.go`, `pkg/hookguard`, `cmd/agy-admin`) loads the exact same `cue.mod/gen/otel_semconv/semconv_gen.cue`, `integrity.cue`, `plugin.json`, `hooks.json`, and `contracts/{agy,common,basic_workflow}` files directly via native `load.Config.FS` (`FS` and `Overlay` are mutually exclusive), producing identical pass/fail results to `cue vet -c ./...` (`just vet`) across all 5 `agy-admin guard` gates (`seed`, `topology`, `workflow`, `merge`, `span`).
* Verify `just plugin-validate` (`agy plugin validate --strict .`) exits `0` with zero errors and zero warnings, `just show-sync` / `just weaver-gen` / `just check` stay healthy, and `plugin.json` and `hooks.json` stay in sync with `contracts/agy/plugin_manifest.cue` (`just plugin-gen`).

## Expected Output Format for `agy`

Return a concise, evidence-backed report organized as:

1. **Pass / Fail Matrix** (Stages 1–4 + Bridge + Go Runtime) with exact tool versions and exit codes.
2. **Blocking Mismatches** (exact file path, line/symbol, observed error, minimal fix).
3. **Version-Drift Summary** (`weaver`, `cue`, `cuelang.org/go`, `semantic-conventions`, `semantic-conventions-genai`).
4. **Minimal Patch Plan** (ordered edits, smallest diff first; do not refactor unrelated domains).

## Guardrails

* Do **not** commit generated output drift without running `cue fmt` and `cue vet -c`.
* Do **not** invent placeholder URLs, versions, or attribute keys; verify against live CLI output or pinned manifests.
* Keep `scripts/weaver_resolve_and_check.rs` on RFC 3502 `cargo +nightly -Zscript` (`---` frontmatter) and keep `#RustRunner` in `contracts/registry.cue` (`"cargo-script"`) in sync with whichever runner is used.