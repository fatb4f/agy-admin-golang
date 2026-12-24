# agy-admin-golang — Weaver → CUE (v0.18.1) Stack Registry

This repository defines the **Weaver-first → CUE unification** contract pipeline for `github.com/agy-admin/agy-admin-go@v0` (`contracts/registry.cue` **v0.0.5**). OpenTelemetry Weaver resolves, validates, and packages the semantic convention graph *once*, projects it directly into `cue.mod/gen/otel_semconv/semconv_gen.cue`, and CUE unifies those telemetry contracts with Go SDK and JSON Schema projections under `cue vet -c`.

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
          ├─▶ cue.mod/gen/otel_semconv/semconv_gen.cue
          ├─▶ Go instrumentation constants (optional target)
          └─▶ Markdown docs via templates/docs/markdown (optional target)
Stage 3: contracts/  (CUE v0.18.1 + @experiment flags)
   ├─ Parallel inputs: cue get go (allGoSubPackages) & cue import jsonschema (allJsonSchemas)
   ├─ Weaver inputs:   allWeaverUpstreams -> cue.mod/gen/otel_semconv/
   └─ Lattice unification + function contracts (contracts/agy/telemetry_contracts.cue)
          │
          ▼  cue fmt && cue vet -c ./contracts/...
Stage 4: Go Runtime Evaluation (cue_go_api / pkg/guard)
   └─ embed.FS -> load.Config.FS -> cuelang.org/go (v0.18.1) Validate
```

## Key Files

| Path | Purpose |
| --- | --- |
| `contracts/registry.cue` | Unified v0.0.5 registry covering all 10 domains (`git`, `github`, `gh`, `cue`, `cue_go_api`, `otel`, `weaver`, `genai`, `agy_cli`, `agy_desktop`), `cueExperiments`, and derived views (`allGoSubPackages`, `allJsonSchemas`, `allWeaverUpstreams`). |
| `scripts/weaver_resolve_and_check.rs` | RFC 3502 `cargo +nightly -Zscript` (`---` frontmatter) bridge matching `#WeaverBridgeRequest` / `#WeaverBridgeResponse`; executes `weaver registry check --v2`, `package --v2`, and `generate --v2`. |
| `semconv/model/manifest.yaml` | Local `agy.*` Weaver V2 registry definition manifest (`file_format: definition_manifest/2.0`) declaring `semantic-conventions-genai` as its single direct dependency. Isolated under `model/` so `weaver` does not parse `semconv/templates/**/*.yaml` as semconv YAML. |
| `semconv/templates/registry/cue/` | Weaver Forge config (`weaver.yaml`) and MiniJinja template (`semconv.cue.j2`) emitting `semconv_gen.cue`. |
| `contracts/agy/telemetry_contracts.cue` | CUE v0.18.1 policy and function-contract layer unifying Weaver-generated semconv types with `agy` runtime rules. |
| `contracts/agy/manual_schemas.cue` | Closed `#{...}` CUE definitions for Antigravity config and CLI JSON payloads (`sidecar.json`, `config.json`, `hooks.json`, `mcp_config.json`, headless JSON/NDJSON). |
| `contracts/agy/runtime_policy.cue` | `@experiment(functions, openlists, try, shortcircuit)` dual MCP path check, Desktop-only sidecar admission gate, and OTel resource bindings. |
| `contracts/common/weaver_bridge.cue` | `#WeaverBridgeRequest` / `#WeaverBridgeResponse` contract schemas and exported `defaultBridgeRequest`. |
| `integrity.cue` | Module-root `@extern(embed)` cross-artifact referential integrity check (`contracts/registry.cue` ↔ `semconv/model/manifest.yaml` ↔ `weaver.yaml`). |
| `pkg/guard/{loader,weaver_eval}.go` | Native `load.Config.FS` loader (`embed.FS` / `fs.FS`) and Go bridge validating requests/responses around `cargo +nightly -Zscript`. |
| `justfile` | Task runner driving `just check`, `just vet`, `just show-sync`, `just test`, `just sync-go`, `just sync-json-schemas`, `just weaver-gen`, and `just weaver-diff`. |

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

For runtime evaluation (`cue_go_api`), confirm `cue.mod/module.cue` specifies `language: version: "v0.18.1"` and pass `embed.FS` directly into native `load.Config.FS` via `pkg/guard/loader.go` (`FS` and `Overlay` are mutually exclusive in `cuelang.org/go v0.18.1`). Run `just check` (`just vet` + `just test`), `just show-sync`, `just weaver-gen`, or `just weaver-diff <baseline>` to drive the pipeline.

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