---
name: agy-admin-gates
description: >-
  Run fail-closed embedded CUE v0.18.1 contract gates for Git worktree seeds,
  GitHub implementation envelopes, CI merge readiness, and OpenTelemetry GenAI
  span redaction. Use when auditing worktree admission, PR/check merge gates,
  or OTel span export compliance.
---

# AGY Admin Contract Gates

Use this skill to evaluate payloads against `agy-admin`'s embedded CUE `v0.18.1` contract packages (`contracts/agy`, `contracts/tree`, `contracts/worktree`, `contracts/implementation`, `contracts/ci`) via `cuelang.org/go v0.18.1`.

## Available Gates

Run `agy-admin guard <subcommand>` (or `../../scripts/agy-admin.sh guard <subcommand>` from this skill directory):

1. **Worktree Seed Admission (`guard seed`)** — Validates `worktree.#SyntheticHeadSeed` and `tree.#TreePolicy`, then evaluates `worktree.admitSeed`:
   ```bash
   agy-admin guard seed --input seed.json [--policy tree-policy.json]
   ```
2. **Implementation Envelope (`guard implementation`)** — Validates `implementation.#ImplementationEnvelope` (including GitHub REST/GraphQL/CLI schema parity and span redaction) and evaluates `implementation.validateImplementation`:
   ```bash
   agy-admin guard implementation --input envelope.json
   ```
3. **CI Merge Readiness (`guard merge`)** — Validates `ci.#CIEvidence` and `ci.#CheckGatePolicy`, enforces span redaction, and evaluates `ci.evaluateMergeReadiness` (`ALLOW_MERGE`, `HOLD`, or `REJECT`):
   ```bash
   agy-admin guard merge --input evidence.json [--policy gate-policy.json]
   ```
4. **Telemetry Span Redaction (`guard span`)** — Validates OTel span attributes against `agy.#ValidateSpanExport` (`gen_ai.prompt`, `gen_ai.completion`, `gen_ai.tool.call.arguments` fail closed when `--redaction=true`):
   ```bash
   printf '{"gen_ai.operation.name":"execute_tool","gen_ai.tool.name":"git_status"}\n' \
     | agy-admin guard span --redaction=true
   ```

## Verification & Exit Semantics
- Every gate reads strictly validated JSON (from `--input` or `stdin`) and prints a structured JSON verdict to `stdout`.
- Exit code `0` means admitted/eligible (`admitted: true`, `ok: true`, or `decision: "ALLOW_MERGE"`).
- Non-zero exit code means rejected, held, schema-invalid, or redacted-key leak.

See [references/gates-reference.md](references/gates-reference.md) for contract package details and plugin validation commands.
