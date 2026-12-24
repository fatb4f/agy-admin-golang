# Systems Engineering & Control Theory Blueprint (v0.0.2)

**Baseline:** `contracts/registry.cue` **v0.0.5** (`github.com/agy-admin/agy-admin-go@v0`, CUE `v0.18.*`, Weaver-first pipeline)\
**Scope:** Closed-loop architectural model of the 10 registry domains across build-time schema compilation, runtime policy enforcement, and telemetry feedback.

> **Version note:** No prior `v0.0.1` blueprint is attached in this workspace; this `v0.0.2` document is grounded directly in `contracts/registry.cue` **v0.0.5**, `scripts/weaver_resolve_and_check.rs`, `README.md`, and `AGENTS.md`.

---

## 1. Closed-Loop System Architecture

`agy-admin-golang` operates as a **hierarchical cascade control system**:

* **Outer Loop (Design-Time / Schema Governance):** Slow-timescale compilation of upstream specifications into a single consistent lattice (`cue.mod/gen/`), enforcing structural invariants before any agent executes.
* **Inner Loop (Runtime / Agent Execution):** Fast-timescale actuation of Git, GitHub, CLI, and Desktop operations gated by embedded CUE evaluation (`cue_go_api`) and observed via OpenTelemetry (`otel` + `genai`).

```mermaid
flowchart LR
    Ref["Setpoint / Reference r(t)<br/>(contracts/registry.cue v0.0.5 +<br/>contracts/agy/*)"] --> Diff["Error Comparator e(t)<br/>(cue vet -c / cue_go_api Validate)"]
    Diff --> Ctrl["Controller C(s)<br/>(cue + cue_go_api +<br/>@experiment(functions))"]
    Ctrl --> Act["Actuators u(t)<br/>(git, github, gh, agy_cli, agy_desktop)"]
    Dist["Disturbances d(t)<br/>(Upstream Drift, Rate Limits,<br/>Unredacted Prompts, Schema Skew)"] --> Plant["Controlled Plant P(s)<br/>(Repos, PRs, Checks, Agent Sessions)"]
    Act --> Plant
    Plant --> Sens["Sensors y(t)<br/>(otel, otelhttp, genai,<br/>agy_cli stream-json NDJSON)"]
    Sens --> Obs["State Estimator / Observer<br/>(weaver check, package, generate,<br/>live-check)"]
    Obs --> Diff
    Obs --> Outer["Outer Adaptation Loop<br/>(allWeaverUpstreams,<br/>allGoSubPackages, allJsonSchemas)"]
    Outer --> Ref
```

---

## 2. Control-Element Mapping Across All 10 Domains (`registry.cue` v0.0.5)

| Control Role | Registry Domain(s) | Signal / Artifact | Primary Mechanism |
| --- | --- | --- | --- |
| **Setpoint / Reference $r(t)$** | `cue`, `weaver` | `contracts/registry.cue` (`v0.0.5`), `semconv/model/manifest.yaml` | Defines admissible states (`_domainCount: 10`, regex invariants, `cueExperiments`, single-dependency `semantic-conventions-genai` → `v1.46.0`). |
| **Error Comparator $e(t) = r(t) - \hat{y}(t)$** | `cue`, `cue_go_api` | Lattice unification bottom (<code>_&#124;_</code>), `@experiment(functions)` predicates | Detects schema/policy contradictions via `cue vet -c` and runtime `cue_go_api` validation gates. |
| **Controller $C(s)$** | `cue_go_api`, `agy_desktop` | Policy decisions, permission presets (`Request Review`, `Auto`, `Turbo`), `Restricted Mode` | Maps contract errors and risk posture to allow/deny/block commands before side effects occur. |
| **Actuators $u(t)$** | `git`, `github`, `gh`, `agy_cli`, `agy_desktop` | Local commits/worktrees (`go-git/v5`), REST/GraphQL (`go-github/v68`, `githubv4`), PR/merge gates (`go-gh/v2`), `agy -p`, Desktop sidecars | Mutates repository, collaboration, and automation state strictly through typed, contract-projected APIs. |
| **Sensors $y(t)$** | `otel`, `genai`, `agy_cli` | Spans, metrics, logs (`go.opentelemetry.io/otel v1.34.0`, `otelhttp v0.59.0`), `execute_tool` attributes, NDJSON events (`init`, `step_update`, `result`) | Captures execution trace, status, duration, turn count, usage, and redaction compliance. |
| **Observer / Estimator $\hat{y}(t)$** | `weaver` | `weaver registry check`, `package`, `generate` (`semconv_gen.cue`), `live-check` | Resolves upstream graph once, audits live telemetry against materialized V2 schema, and feeds `cue.mod/gen/otel_semconv/`. |
| **Feedforward Path** | `cue`, `weaver`, `agy_cli` | `allWeaverUpstreams`, `allGoSubPackages`, `allJsonSchemas`, `agy plugin validate --strict` | Rejects malformed plugins, hooks, settings, and upstream schemas *before* disturbance propagates to runtime. |

---

## 3. Formal Loop Structure & Transfer Boundaries

### 3.1 Loop 1 — Weaver-First Semantic Convention Loop (Outer, Offline/CI)

* **Input:** `allWeaverUpstreams` (`otel_semconv` `v1.46.0`, `otel_weaver`, `otel_weaver_packages`, `otel_semconv_genai`) + local `agy.*` YAML models.
* **Resolution Operator:** $W: \mathcal{M}_{\text{raw}} \to \mathcal{M}_{\text{mat}}$ via `weaver registry check` $\rightarrow$ `weaver registry package` $\rightarrow$ `weaver registry generate` (orchestrated by `scripts/weaver_resolve_and_check.rs`, replacing deprecated `resolve`).
* **Why Weaver-First Minimizes Phase Lag:**
  * *Anti-pattern (CUE-first then Weaver):* Creates two competing estimators ($C_{\text{raw}}$ and $W$) with conflicting `ref`/`extends` resolution, introducing unmodeled glue dynamics and double-counting errors.
  * *Optimal (Weaver-first):* One canonical resolution operator $W$ produces one materialized state $\mathcal{M}_{\text{mat}}$, projecting monotonically into `cue.mod/gen/otel_semconv/semconv_gen.cue` (plus optional Go constants and Markdown docs).

### 3.2 Loop 2 — Parallel Domain Projection Loop (Outer, CI/Sync)

* **Derived Inputs:**
  * `allGoSubPackages` $\xrightarrow{\text{cue get go}}$ `cue.mod/gen/{github.com,cuelang.org,go.opentelemetry.io}/...`
  * `allJsonSchemas` $\xrightarrow{\text{curl + cue import jsonschema}}$ `cue.mod/gen/upstream/{settings,plugin}_gen.cue`
  * `allWeaverUpstreams` $\xrightarrow{\text{weaver\_package + weaver\_generate}}$ `cue.mod/gen/otel_semconv/semconv_gen.cue`
* **Invariant:** Projections are **orthogonal inputs** merged strictly by CUE lattice unification ($\sqcap$) in `contracts/`—no mutable cross-domain post-processing.

### 3.3 Loop 3 — Runtime Execution & Interlock Loop (Inner, Online)

* **Forward Path:** `agy_cli` / `agy_desktop` command $\rightarrow$ `cue_go_api` (`Validate`) $\rightarrow$ actuator (`git` / `github` / `gh`).
* **Safety Interlocks (Hard Constraints):**
  1. **Schema Closure:** Non-`_|_` lattice evaluation required before actuation.
  2. **Redaction Gate:** `#ValidateSpanExport` (with `@experiment(functions, openlists, try, shortcircuit)`) blocks export if restricted keys (`gen_ai.prompt`, `gen_ai.completion`, `gen_ai.tool.call.arguments`) leak when redaction is enabled.
  3. **Permission Review Gate:** Desktop plugins carrying `agent_permissions` or `arguments` install in `Disabled` state (open-loop fail-safe until operator enables them).
  4. **Plugin Manifest Gate:** `agy plugin validate --strict` validates Draft 2020-12 `plugin.json` before loading MCP servers or hooks.

### 3.4 Loop 4 — Telemetry Live-Check Feedback (Outer, Verification/CI)

* **Sensor Stream:** OTLP spans/metrics/logs emitted via `otel` + `otelhttp` + `genai`.
* **Comparator:** `weaver registry live-check` compares emitted samples against the packaged artifact produced in Loop 1.
* **Feedback Action:** Non-zero policy findings break CI or trigger contract updates—closing the loop against silent instrumentation bypass ("developer bypassed the constants").

---

## 4. Disturbance & Failure-Mode Rejection

| Disturbance $d(t)$ | Affected Domains | Control Mechanism | Residual Risk / Watch Item |
| --- | --- | --- | --- |
| **Upstream version skew** | `otel`, `genai`, `weaver` | Pin `otel_semconv.ref: "v1.46.0"` matching `semantic-conventions-genai`'s dependency; single direct dependency in `semconv/model/manifest.yaml`. | Track manifest updates whenever bumping `semantic-conventions-genai` (`main` pins `v1.46.0`; tag `v0.1.0` pinned `v1.45.0`). |
| **Deprecated CLI drift** | `weaver` | `rust_script_runner` (`cargo +nightly -Zscript`) enforces `check --v2 \| package --v2 \| generate --v2` (blocks `resolve`). | Keep `#RustRunner` aligned with actual runner (`"cargo-script"` vs `"rust-script"`). |
| **Malformed registry URLs** | `genai`, `agy_cli`, `agy_desktop` | `#RepoURL` and `url` regexes enforced by `cue vet -c` (v0.0.5 strips Markdown wrappers). | Ensure sync scripts fail fast if `allJsonSchemas` yields 0 entries. |
| **CUE experiment churn** | `cue`, `cue_go_api` | Explicit `cueExperiments` list (`functions`, `openlists`, `try`, `shortcircuit`) in `registry.cue`; per-file `@experiment(...)` opt-in. | `embed` is global/stable since `v0.14.0` (never use `@experiment(embed)`); `aliasv2` (`~(K,V)`) and `explicitopen` (`#A...`) are stable in `v0.18.0+`. |
| **V1/V2 Weaver template mismatch** | `weaver`, `otel` | Pass `--v2` and match `semconv.cue.j2` context keys (`ctx.registry.attributes` + `ctx.registry.spans` with inlined definitions in materialized V2 schema vs `ctx.groups` in V1). | Pin Weaver binary version (`v0.30.0`) in CI to prevent silent template breaks. |
| **Telemetry feedback loop (self-ingestion)** | `weaver`, `otel` | Separate OTLP log export destination from `live-check` listener endpoint. | Current Weaver enforces startup check against self-looping logs endpoint. |
| **Unredacted GenAI payload leak** | `genai`, `otel` | Feedforward `#DefaultRedactedKeys` + `#ValidateSpanExport` gate prior to span export. | Audit `execute_tool` span attributes in `live-check` integration tests. |

---

## 5. Stability, Observability & Controllability Criteria

1. **Observability (Full State Reconstruction):**

   * Every actuation across `git`, `github`, `gh`, `agy_cli`, and `agy_desktop` must emit either an `otel`/`genai` span or a structured `agy -p --output-format stream-json` NDJSON event (`init`, `step_update`, `result`) carrying `conversation_id` and status.
   * Structural state of the registry itself is completely observable through the three derived views (`allGoSubPackages`, `allJsonSchemas`, `allWeaverUpstreams`).

2. **Controllability (Bounded Authority):**

   * Every actuator is gated by a deterministic pre-flight check (`cue vet -c` at build/sync time, `cue_go_api` at runtime, `agy plugin validate --strict` at plugin install, permission presets for `agy_desktop`).
   * Sidecars with elevated capabilities (`agent_permissions` or `arguments`) default to `Disabled` (zero-gain safe state).

3. **Bounded-Input Bounded-Output (BIBO) Stability:**

   * **No algebraic loops in projection:** Dependency graph is strictly a DAG:

     $$
     \text{Upstreams} \rightarrow \text{Weaver} \rightarrow \text{cue.mod/gen/} \rightarrow \text{contracts/} \rightarrow \text{cue\_go\_api}
     $$
   * **Monotonicity of CUE unification:** Adding constraints in `contracts/` can only narrow the feasible set (never silently widen or overwrite an upstream schema constraint).
   * **Fail-closed error handling:** Any contradiction resolves to `_|_`, halting actuation instead of falling back to an unvalidated default.
   * **Dead-time / Transport-lag budget:** Cache the packaged Weaver artifact (`"weaver_package"` in `#IngestionTool`) so runtime validation and repeated `generate` runs execute locally without network round-trips.

4. **Anti-Windup (Retry & Automation Protection):**

   * Scheduled sidecars (`builtin:'schedule'` + `agentapi new-conversation`) and `gh` merge gates must separate health checks from mutation retries so transient API/CI failures do not accumulate unbounded queued automations.

---

## 6. Verification Gates (Step-Response Tests)

| Gate | Command / Harness | Expected Steady-State Outcome |
| --- | --- | --- |
| **G1 — Registry Structural Gate** | `cue vet -c ./contracts/...` | Exit `0`; `_domainCount == 10`; all regexes pass; `allJsonSchemas` & `allWeaverUpstreams` non-empty. |
| **G2 — Weaver Static & Policy Gate** | `weaver registry check --v2 -r ./semconv/model -p ./upstream/opentelemetry-weaver-packages/policies --diagnostic-format json` | Exit `0`; zero blocking naming, stability, or backwards-compatibility violations. |
| **G3 — Package & Projection Gate** | `cargo +nightly -Zscript scripts/weaver_resolve_and_check.rs` | `#WeaverBridgeResponse.ok == true`; emits packaged artifact (`semconv/dist/`) + `cue.mod/gen/otel_semconv/semconv_gen.cue`. |
| **G4 — Runtime Parity Gate** | `just test` (`go test -v ./...`, `cuelang.org/go v0.18.1`, `pkg/guard` native `load.Config.FS`) | Runtime validation verdicts match `just vet` (`cue vet -c ./...`, including `integrity.cue`) identically on valid and failing fixtures (e.g., redaction leak test). |
| **G5 — Live-Check Closed-Loop Gate** | `weaver registry live-check` against integration test OTLP stream | Zero unmapped required attributes or invalid enum values on `execute_tool` spans. |
| **G6 — CLI Plugin Gate** | `agy plugin validate --strict` | Draft 2020-12 manifest, `mcp_config.json`, and `hooks.json` conform to projected `plugin_gen.cue`. |