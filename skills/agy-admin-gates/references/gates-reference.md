# AGY Admin Embedded Contract Gates Reference

## Embedded Contract Stack

The `agy-admin` binary embeds the entire CUE `v0.18.1` module via `embed.FS` and evaluates it with native `cuelang.org/go/cue/load` (`load.Config.FS`). The workflow contract stack lives in `contracts/basic_workflow` (`main.cue`), composing 6 schema-delimited sibling fragments (`conversation`, `planning`, `git_worktree`, `pull_request`, `ci_checks`, `telemetry`) alongside `contracts/agy` and Weaver-generated `#WorkflowStage` / `#WorkflowStageSpan` contracts in `cue.mod/gen/otel_semconv/semconv_gen.cue`:

| Gate | Command | CUE Entrypoint | Fail-Closed Guarantees |
| --- | --- | --- | --- |
| Worktree Seed | `agy-admin guard seed` | `basic_workflow.admitSeed` (delegating to `git_worktree.admitSeed`) | Enforces `main` HEAD -> locked `integration/main`, `integration/main` HEAD -> unlocked worker worktree, pinned `baseCommit`, `~/src/worktrees/*` root, allowed roots, no `.env`/secrets, clean tracked tree. |
| Worktree Topology | `agy-admin guard topology` | `basic_workflow.validateWorktreeTopology` | Enforces locked `integration/main`, `~/src/worktrees/*` root, valid branch naming, clean/non-prunable worktrees, and immediate post-merge worker worktree deletion/pruning. |
| Basic Workflow | `agy-admin guard workflow` | `basic_workflow.validateBasicWorkflow` | Validates `#BasicWorkflowEnvelope`: conversation execution, required OPEN milestone (`integration/main` PR represents the parent issue; each worker worktree/PR from `integration/main` HEAD represents a milestone sub-issue), cleanup deletion verification, PR lifecycle parity, and workflow/stage OTel spans with redaction. |
| CI Merge Gate | `agy-admin guard merge` | `basic_workflow.evaluateMergeReadiness` | Validates `#MergeEvidence`, required check contexts, branch protection, current-commit approvals, promotion gate, and fresh redacted telemetry sign-off. |
| Span Redaction | `agy-admin guard span` | `agy.#ValidateSpanExport` | Blocks export of `gen_ai.prompt`, `gen_ai.completion`, and `gen_ai.tool.call.arguments` when redaction is enabled. |

## Plugin Health Verification

In the `agy-admin-golang` repository itself, verify Weaver projection, manifest sync, CUE/Go parity, and Antigravity plugin validity:

```bash
just show-sync
just weaver-gen
just plugin-gen
just vet
just test
just plugin-validate
just check
agy plugin validate --strict .
```
