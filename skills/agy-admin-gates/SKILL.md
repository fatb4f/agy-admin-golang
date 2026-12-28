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

1. **Repository Tree Policy (`guard tree`)** — Validates `basic_workflow.#TreeSnapshot` and `basic_workflow.#TreePolicy`, then evaluates `basic_workflow.validateTree` (allowed roots, forbidden prefixes/`.env`/secrets, clean tracked tree):
   ```bash
   agy-admin guard tree --input tree.json [--policy tree-policy.json]
   ```
2. **Worktree Seed Admission (`guard seed`)** — Validates `basic_workflow.#SyntheticHeadSeed` and `basic_workflow.#TreePolicy`, then evaluates `basic_workflow.admitSeed` (integration worktree seeded locked from `main` HEAD; worker worktrees seeded unlocked from `integration/main` HEAD):
   ```bash
   agy-admin guard seed --input seed.json [--policy tree-policy.json]
   ```
3. **Worktree Topology Hygiene (`guard topology`)** — Validates `basic_workflow.#WorktreeTopologySnapshot` and `basic_workflow.#WorktreeHygienePolicy`, then evaluates `basic_workflow.validateWorktreeTopology` (enforcing locked `integration/main`, `~/src/worktrees/*` root, and immediate deletion/pruning of worker worktrees merged into `integration/main`):
   ```bash
   agy-admin guard topology --input topology.json [--policy hygiene-policy.json]
   ```
4. **Basic Workflow Envelope (`guard workflow`)** — Validates `basic_workflow.#BasicWorkflowEnvelope` (conversation execution, required OPEN milestone where `integration/main` represents the parent issue and each worker worktree/PR from `integration/main` HEAD represents a milestone sub-issue, worktree seed/cleanup topology, PR lifecycle across REST/GraphQL/`gh` CLI/`go-gh` schemas, and workflow/stage OTel spans with redaction) and evaluates `basic_workflow.validateBasicWorkflow`:
   ```bash
   agy-admin guard workflow --input workflow.json
   ```
5. **CI Merge Readiness (`guard merge`)** — Validates `basic_workflow.#MergeEvidence` and `basic_workflow.#CheckGatePolicy`, enforces required checks (`cue-vet`, `go-test`, `weaver-check`), branch protection, promotion gate, and telemetry sign-off with span redaction, and evaluates `basic_workflow.evaluateMergeReadiness` (`ALLOW_MERGE`, `HOLD`, or `REJECT`):
   ```bash
   agy-admin guard merge --input evidence.json [--policy gate-policy.json]
   ```
6. **Telemetry Span Redaction (`guard span`)** — Validates OTel span attributes against `agy.#ValidateSpanExport` (`gen_ai.prompt`, `gen_ai.completion`, `gen_ai.tool.call.arguments` fail closed when `--redaction=true`):
   ```bash
   printf '{"gen_ai.operation.name":"execute_tool","gen_ai.tool.name":"git_status"}\n' \
     | agy-admin guard span --redaction=true
   ```

## Workflow Orchestration & Cleanup Scripts

Drive the contracted `main` → locked `integration/main` → unlocked worker worktree → PR → post-merge cleanup flow using the fail-closed scripts under `scripts/` (each backed by `agy-admin guard <seed|topology|workflow>`):

1. **Seed/sync locked `integration/main` from `main` HEAD:**
   ```bash
   ./scripts/workflow_seed_integration.sh --parent-issue 5 --milestone 1 --verify-topology
   ```
2. **Create an unlocked worker worktree from `integration/main` HEAD for a milestone sub-issue:**
   ```bash
   ./scripts/workflow_create_worker.sh --branch feat/<slug> --sub-issue <num> --parent-issue 5 --verify-topology
   ```
3. **Open a worker PR (`-> integration/main`, `Closes #<sub-issue>`) or integration PR (`integration/main -> main`, `Closes #<parent-issue>`, default `--draft`):**
   ```bash
   ./scripts/workflow_open_pr.sh --repo-dir ~/src/worktrees/<repo>/feat-<slug> --sub-issue <num> --parent-issue 5 --title "feat: ..." --push
   ./scripts/workflow_open_pr.sh --repo-dir ~/src/worktrees/<repo>/integration-main --parent-issue 5 --title "Basic Workflow"
   ```
4. **Immediately remove/prune merged worker worktrees and verify topology/workflow:**
   ```bash
   ./scripts/workflow_cleanup_worktree.sh --all-merged [--sync-integration] [--workflow-input envelope.json]
   ```
5. **Inspect live tree/topology snapshots or run contract gates directly:**
   ```bash
   ./scripts/workflow_verify.sh tree
   ./scripts/workflow_verify.sh topology
   ./scripts/workflow_verify.sh seed --role feature --branch feat/<slug> --worktree-path ~/src/worktrees/<repo>/feat-<slug>
   ```

## Verification & Exit Semantics
- Every gate reads strictly validated JSON (from `--input` or `stdin`) and prints a structured JSON verdict to `stdout`.
- Exit code `0` means admitted/eligible (`admitted: true`, `ok: true`, or `decision: "ALLOW_MERGE"`).
- Non-zero exit code means rejected, held, schema-invalid, or redacted-key leak.

See [references/gates-reference.md](references/gates-reference.md) for contract package details and plugin validation commands.
