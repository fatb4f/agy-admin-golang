# AGY Admin Embedded Contract Gates Reference

## Embedded Contract Stack

The `agy-admin` binary embeds the entire CUE `v0.18.1` module via `embed.FS` and evaluates it with native `cuelang.org/go/cue/load` (`load.Config.FS`):

| Gate | Command | CUE Entrypoint | Fail-Closed Guarantees |
| --- | --- | --- | --- |
| Worktree Seed | `agy-admin guard seed` | `worktree.admitSeed` | Enforces locked `integration/main` worktree, pinned `baseCommit`, allowed roots, no `.env`/secrets, clean tracked tree. |
| Implementation | `agy-admin guard implementation` | `implementation.validateImplementation` | Enforces conversation/seed/PR SHA parity across REST, GraphQL, and `gh` CLI schemas plus telemetry redaction. |
| CI Merge Gate | `agy-admin guard merge` | `ci.evaluateMergeReadiness` | Enforces required check contexts, branch protection, current-commit approvals, promotion gate, and fresh redacted telemetry sign-off. |
| Span Redaction | `agy-admin guard span` | `agy.#ValidateSpanExport` | Blocks export of `gen_ai.prompt`, `gen_ai.completion`, and `gen_ai.tool.call.arguments` when redaction is enabled. |

## Plugin Health Verification

In the `agy-admin-golang` repository itself, verify both CUE/Go parity and Antigravity plugin validity:

```bash
just check
agy plugin validate --strict .
```
