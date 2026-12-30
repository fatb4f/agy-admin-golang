# AGY Admin — Contract-First Governance & Guardrail Rules

When the `agy-admin` plugin is active, follow these invariants across every workspace:

## 1. Contract-First CUE v0.18.1 Authority
- Treat CUE (`v0.18.1`) schemas as the single semantic and policy authority. Never hand-edit generated files (such as `cue.mod/gen/**`, projected JSON manifests, or Weaver outputs); edit the owning `.cue` or Weaver `.yaml` model and regenerate.
- Enable per-file experiments explicitly with `@experiment(functions, openlists, try, shortcircuit)` where needed. Never add `"embed"` to `@experiment(...)` (`@extern(embed)` is global and stable since CUE `v0.14.0`).
- Use CUE `v0.18.0+` postfix aliases (`~X` / `~(K,V)`) and explicit open embeddings (`#Def...`).

## 2. Per-Workspace Guard Policy (No Cross-Repo Hook Projection)
- Guard policies are enforced automatically by `agy-admin`'s embedded CUE Go hooks (`hooks.json`). Do **not** copy or project `hooks.json` or Python hook scripts across repositories (e.g., from `dotfiles/swarm.cue`).
- To tune limits or command blocks for a specific project (such as raising `maxSwarmSteps`, enabling `gdriveMode: "readonly-only"`, or adding `PreToolUse` `blockedCommands` rules), edit that project's own local overlay:
  1. `<workspace>/.agents/agy-admin.cue` (highest precedence)
  2. `<workspace>/.agents/agy-admin.json`
  3. `<workspace>/.admin/contracts/agy/swarm/profile.cue` (`profile.guardPolicy` compatibility)
- Use the `agy-admin-policy` skill to inspect (`policy show`) and validate (`policy check`) workspace overlays.

## 3. Swarm, Model, Read & Command Discipline
- Respect the active workspace's worker cap (`maxSubagents`), turn ceiling (`maxTurnInvocations`), and swarm step ceiling (`maxSwarmSteps`). Finish each wave before spawning new workers.
- Never request blocked models (default: `claude-opus`, `claude-sonnet`) or idle polling roles (`monitor`, `poller`, `watcher`).
- Pass explicit `StartLine`/`EndLine` ranges when reading large text files (`> largeFileBytes`), rather than relying on unbounded reads.
- When `gdriveMode` is `"readonly-only"`, use `gdrive readonly` commands exclusively and never attempt `gdrive mutate` or bypass workarounds.

## 4. Telemetry & Redaction Gate
- Never emit or export unredacted GenAI payload attributes (`gen_ai.prompt`, `gen_ai.completion`, `gen_ai.tool.call.arguments`) on OTel spans when redaction is enabled.
- Run fail-closed contract gates (`agy-admin-gates` skill, backed by `contracts/basic_workflow` and its `conversation`, `planning`, `git_worktree`, `pull_request`, `ci_checks`, and `telemetry` fragments) before admitting worktree seeds (`guard seed`), verifying worktree topology hygiene (`guard topology`), validating basic workflow envelopes (`guard workflow`), or approving CI merge readiness transitions (`guard merge`).
- Runtime `PreToolUse` hooks enforce `enableWorkflowGate: true` by default (blocking direct edits/commits on `main`/`integration/*`, direct pushes to `main`, and out-of-root `git worktree add`); tune per-workspace via `.agents/agy-admin.cue` (`enableWorkflowGate`) if needed.
