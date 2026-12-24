# AGENTS.md — Analysis & Validation Playbook for `agy-admin-golang`

Instructions for `agy` (and any automated coding/review agent) auditing or modifying the **Weaver → CUE (v0.18.1 + proposals)** pipeline.

## Primary Invariant

**Weaver owns telemetry resolution; CUE owns outer unification.** Never propose or implement a workflow that imports raw upstream `weaver_yaml` files into `cue.mod/gen/` first and reconciles them with Weaver later.

## Scope & Source of Truth

1. `contracts/registry.cue` (**v0.0.5**) — single source of truth for:
   * All 10 domains (`_domainCount: 10`).
   * `cueExperiments: ["functions", "openlists", "try", "shortcircuit", "embed"]`.
   * Derived views: `allGoSubPackages`, `allJsonSchemas`, `allWeaverUpstreams`.
2. `scripts/weaver_resolve_and_check.rs` — standalone `rust-script` (```` //! ```cargo ````) bridge wrapping `weaver registry check | package | generate`.
3. `semconv/registry_manifest.yaml` — Weaver V2 manifest defining `agy.*` conventions.
4. `semconv/templates/registry/cue/{weaver.yaml,semconv.cue.j2}` — MiniJinja projection into `cue.mod/gen/otel_semconv/semconv_gen.cue`.
5. `contracts/agy/telemetry_contracts.cue` — CUE v0.18.1 policy and function-contract layer.

## Deep-Analysis Checklist for `agy`

Audit and report concrete findings (pass/fail + exact line/command evidence) on every item below:

### 1. `contracts/registry.cue` Integrity

* Run `cue vet -c ./contracts/...` and verify zero errors.
* Confirm `#RepoURL` (`=~"^https://github\\.com/..."`) and `url` (`=~"^https://.+"`) contain **no** Markdown link syntax (`[text](url)`).
* Confirm `#IngestionTool` includes `"weaver_package"` and `"weaver_generate"`.
* Confirm `allJsonSchemas` picks up `settings.json` and `plugin.json` cleanly, deduplicated by URL.
* Confirm `allWeaverUpstreams` outputs `otel_semconv` (`v1.46.0`), `otel_weaver`, `otel_weaver_packages`, and `otel_semconv_genai`.

### 2. Weaver Dependency & CLI Lifecycle

* **Single-dependency rule:** Verify `semconv/registry_manifest.yaml` declares **only one** direct dependency (`semantic-conventions-genai`), inheriting `open-telemetry/semantic-conventions` (`v1.46.0`) transitively. Flag any manifest that lists both as sibling dependencies or uses a placeholder/truncated `registry_path`.
* **No deprecated subcommands:** Flag any script, doc, or CI workflow calling `weaver registry resolve` or `weaver registry search`. Require `weaver registry check`, `weaver registry package`, and `weaver registry generate`.
* **Version drift:** Compare `otel_semconv.ref` in `contracts/registry.cue` against the core dependency version pinned inside `semantic-conventions-genai`'s manifest.
* **Schema format mismatch:** Confirm `weaver registry json-schema` is *not* misused as an attribute schema exporter (it only emits schemas for Weaver's own document formats).

### 3. MiniJinja Template ↔ Weaver Schema Version Alignment

* Inspect the installed `weaver --version` and whether `registry generate` passes a **V2 materialized schema** (`ctx.attribute_catalog`, `ctx.registry.spans`) or a **V1 resolved schema** (`ctx.groups`).
* Ensure `semconv.cue.j2` matches that exact context shape and handles:
  * Enum attributes (`type.members` → CUE disjunctions).
  * Primitives & array types (`string`, `int`, `double`, `boolean`, `string[]`, `int[]`, `double[]`, `boolean[]`).
  * Required vs optional attributes (`requirement_level == "required"` vs `?:`).
  * Valid CUE quoting for dotted keys (e.g., `"gen_ai.operation.name"`).
* Verify `weaver.yaml` keys (`template` vs `pattern`, `application_mode: single`, `filter: "."`, `file_name: "semconv_gen.cue"`, `params.cue_package`) match the installed Weaver Forge parser.

### 4. CUE v0.18.1 + Proposal Compliance

* Verify the installed `cue version` and `cue.mod/module.cue` `language.version` both match `v0.18.1` (or report exact drift).
* Check every `@experiment(...)` header in `contracts/`:
  * Verify which flags (`functions`, `openlists`, `try`, `shortcircuit`) are supported by the installed `cue` binary via `cue help experiments`.
  * Confirm `embed` does not trigger warnings or unnecessary headers if already stable.
  * Validate proposal syntax (`#[...]`, `func(...) -> ...`, `try { ... }`, `||` short-circuiting, strict embedding `#A...`) directly with `cue vet -c` rather than assuming draft proposal examples compile verbatim.
* Verify `cue.mod/gen/otel_semconv/semconv_gen.cue` imports cleanly into `contracts/agy/telemetry_contracts.cue` without circular imports or unintended closed-struct conflicts.

### 5. `rust-script` Bridge & Go Runtime Parity

* Check that `scripts/weaver_resolve_and_check.rs` struct fields (`WeaverBridgeRequest`, `WeaverBridgeResponse`) match the exact CUE definitions in `contracts/common`.
* Confirm exit codes, JSON diagnostics (`--diagnostic-format json`), and failure short-circuiting (`check` → `package` → `generate`).
* Verify that `go test ./...` for `cue_go_api` (`cuelang.org/go v0.18.1`) loads the exact same `cue.mod/gen/otel_semconv/semconv_gen.cue` and `contracts/...` files via `embed.FS` + `load.Config.Overlay`, producing identical pass/fail results to `cue vet -c`.

## Expected Output Format for `agy`

Return a concise, evidence-backed report organized as:

1. **Pass / Fail Matrix** (Stages 1–4 + Bridge + Go Runtime) with exact tool versions and exit codes.
2. **Blocking Mismatches** (exact file path, line/symbol, observed error, minimal fix).
3. **Version-Drift Summary** (`weaver`, `cue`, `cuelang.org/go`, `semantic-conventions`, `semantic-conventions-genai`).
4. **Minimal Patch Plan** (ordered edits, smallest diff first; do not refactor unrelated domains).

## Guardrails

* Do **not** commit generated output drift without running `cue fmt` and `cue vet -c`.
* Do **not** invent placeholder URLs, versions, or attribute keys; verify against live CLI output or pinned manifests.
* Do **not** switch `rust-script` (```` //! ```cargo ````) to `cargo +nightly -Zscript` (`---` frontmatter) unless explicitly requested; keep `#RustRunner` in `contracts/registry.cue` in sync with whichever runner is used.