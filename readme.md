# agy-admin-golang — Weaver → CUE (v0.18.1) Stack Registry

This repository defines the **Weaver-first → CUE unification** contract pipeline for `agy-admin/agy-admin-go` (`contracts/registry.cue` **v0.0.5**). OpenTelemetry Weaver resolves, validates, and packages the semantic convention graph *once*, projects it directly into `cue.mod/gen/otel_semconv/semconv_gen.cue`, and CUE unifies those telemetry contracts with Go SDK and JSON Schema projections under `cue vet -c`.

## Architecture & Four-Stage Flow

```text
Stage 1: semconv/registry_manifest.yaml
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
Stage 4: Go Runtime Evaluation (cue_go_api)
   └─ embed.FS -> load.Config.Overlay -> cuelang.org/go (v0.18.1) Validate
```

## Key Files

| Path | Purpose |
| --- | --- |
| `contracts/registry.cue` | Unified v0.0.5 registry covering all 10 domains (`git`, `github`, `gh`, `cue`, `cue_go_api`, `otel`, `weaver`, `genai`, `agy_cli`, `agy_desktop`), `cueExperiments`, and derived views (`allGoSubPackages`, `allJsonSchemas`, `allWeaverUpstreams`). |
| `scripts/weaver_resolve_and_check.rs` | Standalone `rust-script` (```` //! ```cargo ````) bridge matching `#WeaverBridgeRequest` / `#WeaverBridgeResponse`; executes `weaver registry check`, `package`, and `generate`. |
| `semconv/registry_manifest.yaml` | Local `agy.*` Weaver V2 registry manifest declaring `semantic-conventions-genai` as its single direct dependency. |
| `semconv/templates/registry/cue/` | Weaver Forge config (`weaver.yaml`) and MiniJinja template (`semconv.cue.j2`) emitting `semconv_gen.cue`. |
| `contracts/agy/telemetry_contracts.cue` | CUE v0.18.1 policy and function-contract layer unifying Weaver-generated semconv types with `agy` runtime rules. |

## Stage 1: Weaver Registry Manifest

Weaver V2 definition manifests currently support **at most one direct dependency**. Declare `open-telemetry/semantic-conventions-genai` so Weaver inherits `open-telemetry/semantic-conventions` (`v1.46.0`) transitively:

```yaml
# semconv/registry_manifest.yaml
name: agy-admin-semconv
schema_url: https://github.com/agy-admin/agy-admin-go/schemas/0.1.0
stability: development
description: Custom agy.* telemetry conventions extending GenAI and core OTel conventions.
dependencies:
  - schema_url: https://opentelemetry.io/schemas/semconv-genai-dev/0.1.0-dev
    registry_path: https://github.com/open-telemetry/semantic-conventions-genai/releases/latest/download/manifest-dev.yaml
```

> **Note:** Check `semantic-conventions-genai`'s pinned `semantic-conventions` version whenever upgrading `otel_semconv.ref` in `contracts/registry.cue`.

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

* **V2 materialized schema** (current Weaver): iterates `ctx.attribute_catalog` and `ctx.registry.spans`.
* **V1 resolved schema** (legacy): iterates `ctx.groups`.

Generate using the materialized output directly rather than round-tripping through `weaver registry json-schema` (which describes Weaver's own document formats, not your telemetry attributes).

## Stage 3: CUE v0.18.1 + Experiments Layer

`contracts/registry.cue` tracks:

```cue
cueExperiments: ["functions", "openlists", "try", "shortcircuit", "embed"]
```

* **Per-file opt-in:** Enable language experiments at the top of files that use them (`@experiment(functions, openlists, try, shortcircuit)`).
* **`embed` stability:** Tracked in `cueExperiments` for proposal traceability (`3264-embed.md`), though `embed` itself is stable and does not require an `@experiment(embed)` header.
* **Strict embedding:** When embedding a struct definition (`#A`) in CUE v0.18+, use `#A...` if the enclosing struct needs to remain open for additional fields.

## Stage 4: Baseline Validation Commands

Run sequentially or invoke via `rust-script scripts/weaver_resolve_and_check.rs`:

```bash
# 1. Validate & package the Weaver registry (replaces deprecated `resolve`)
weaver registry check \
  -r ./semconv \
  -p ./upstream/opentelemetry-weaver-packages/policies \
  --diagnostic-format json

weaver registry package \
  -r ./semconv \
  -o ./semconv/dist

# 2. Generate CUE contracts from the packaged/materialized registry
weaver registry generate \
  -r ./semconv/dist \
  -t ./semconv/templates/registry/cue \
  -o ./cue.mod/gen/otel_semconv \
  cue

# 3. Format and validate all CUE contracts
cue fmt ./cue.mod/gen/otel_semconv/semconv_gen.cue ./contracts/...
cue vet -c ./contracts/...
```

For runtime evaluation (`cue_go_api`), confirm `cue.mod/module.cue` specifies `language: version: "v0.18.1"` and pass both `cue.mod/gen/otel_semconv/semconv_gen.cue` and `contracts/...` through `embed.FS` into `load.Config.Overlay`.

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