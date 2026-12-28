---
name: agy-admin-gates
description: >-
  Run fail-closed embedded CUE v0.18.1 contract gates for Git worktree seeds
  and topology hygiene, basic workflow envelopes, CI merge readiness, and
  OpenTelemetry GenAI span redaction. Use when auditing worktree admission,
  worktree cleanup/pruning, end-to-end workflow compliance, PR/check merge
  gates, or OTel span export compliance.
---

# AGY Admin Contract Gates

Use this skill to evaluate payloads against `agy-admin`'s embedded CUE `v0.18.1` contract packages (`contracts/agy` and `contracts/basic_workflow`, composing its 6 schema-delimited fragments: `conversation`, `planning`, `git_worktree`, `pull_request`, `ci_checks`, and `telemetry`) via `cuelang.org/go v0.18.1`.

## Available Gates

Run `agy-admin guard <subcommand>` (or `../../scripts/agy-admin.sh guard <subcommand>` from this skill directory):

1. **Worktree Seed Admission (`guard seed`)** — Validates `basic_workflow.#SyntheticHeadSeed` and `basic_workflow.#TreePolicy`, then evaluates `basic_workflow.admitSeed` (integration worktree seeded locked from `main` HEAD; worker worktrees seeded unlocked from `integration/main` HEAD):
   ```bash
   agy-admin guard seed --input seed.json [--policy tree-policy.json]
   ```
2. **Worktree Topology Hygiene (`guard topology`)** — Validates `basic_workflow.#WorktreeTopologySnapshot` and `basic_workflow.#WorktreeHygienePolicy`, then evaluates `basic_workflow.validateWorktreeTopology` (enforcing locked `integration/main`, `~/src/worktrees/*` root, and immediate deletion/pruning of worker worktrees merged into `integration/main`):
   ```bash
   agy-admin guard topology --input topology.json [--policy hygiene-policy.json]
   ```
3. **Basic Workflow Envelope (`guard workflow`)** — Validates `basic_workflow.#BasicWorkflowEnvelope` (conversation execution, required OPEN milestone where `integration/main` represents the parent issue and each worker worktree/PR from `integration/main` HEAD represents a milestone sub-issue, worktree seed/cleanup topology, PR lifecycle across REST/GraphQL/`gh` CLI/`go-gh` schemas, and workflow/stage OTel spans with redaction) and evaluates `basic_workflow.validateBasicWorkflow`:
   ```bash
   agy-admin guard workflow --input workflow.json
   ```
4. **CI Merge Readiness (`guard merge`)** — Validates `basic_workflow.#MergeEvidence` and `basic_workflow.#CheckGatePolicy`, enforces required checks, branch protection, promotion gate, and telemetry sign-off with span redaction, and evaluates `basic_workflow.evaluateMergeReadiness` (`ALLOW_MERGE`, `HOLD`, or `REJECT`):
   ```bash
   agy-admin guard merge --input evidence.json [--policy gate-policy.json]
   ```
5. **Telemetry Span Redaction (`guard span`)** — Validates OTel span attributes against `agy.#ValidateSpanExport` (`gen_ai.prompt`, `gen_ai.completion`, `gen_ai.tool.call.arguments` fail closed when `--redaction=true`):
   ```bash
   printf '{"gen_ai.operation.name":"execute_tool","gen_ai.tool.name":"git_status"}\n' \
     | agy-admin guard span --redaction=true
   ```

## Verification & Exit Semantics
- Every gate reads strictly validated JSON (from `--input` or `stdin`) and prints a structured JSON verdict to `stdout`.
- Exit code `0` means admitted/eligible (`admitted: true`, `ok: true`, or `decision: "ALLOW_MERGE"`).
- Non-zero exit code means rejected, held, schema-invalid, or redacted-key leak.

See [references/gates-reference.md](references/gates-reference.md) for contract package details and plugin validation commands.
