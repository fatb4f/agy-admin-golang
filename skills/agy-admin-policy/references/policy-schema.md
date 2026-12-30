# AGY Admin Guard Policy Reference (`#WorkspacePolicyOverlay`)

All overlay files are strictly closed against `contracts/agy/swarm_guard.cue` (`#WorkspacePolicyOverlay`). Unknown keys fail closed.

## Supported Fields

| Field | Type & Bounds | Default | Purpose |
| --- | --- | --- | --- |
| `blockedModels` | `[...string & !=""]` | `["claude-opus", "claude-sonnet"]` | Model patterns blocked in `PreInvocation`, `invoke_subagent`, and `swarm`. |
| `blockedRoles` | `[...string & !=""]` | `["monitor", "poller", "watcher"]` | Normalized role/worker name tokens blocked in `invoke_subagent` and `swarm add`. |
| `maxTurnInvocations` | `int & >=1 & <=200` | `25` | Maximum model invocations within a single turn (`PreInvocation`). |
| `maxSwarmSteps` | `int & >=1 & <=500` | `80` | Maximum invocations across a turn/wave once a subagent or swarm worker is active. |
| `maxSubagents` | `int & >=1 & <=32` | `3` | Maximum workers/subagents reserved per user prompt wave. |
| `maxReadLines` | `int & >=50 & <=800` | `300` | Line cap applied via `overwrite` when `read_file` runs unbounded on a large text file. |
| `largeFileBytes` | `int & >=4096 & <=1048576` | `32768` | Byte size threshold triggering `read_file` line capping on non-binary files. |
| `timeout` | `int & >=3 & <=60` | `5` | Policy timeout budget metadata in seconds. |
| `disableSubagentMcp` | `bool` | `true` | Rewrites `EnableMCPTools: true` to `false` on `define_subagent` calls. |
| `dotfilesGuard` | `bool` | `true` | Blocks direct `write_file`/`edit_file`/`run_command` mutations to live `$HOME` paths managed by `dotfiles/dist/manifest.json` (or managed drop-ins). |
| `enableWorkflowGate` | `bool` | `true` | Enforces `basic_workflow` runtime invariants in `pre-write` and `pre-command` (blocks direct edits/commits on `main`/`integration/*`, direct `git push` to `main`, force pushes to `main`/`integration/*`, and `git worktree add` outside `~/src/worktrees/*`; override with `AGY_WORKFLOW_GATE=0` or workspace overlay). |
| `gdriveMode` | `"unrestricted" \| "readonly-only"` | `"unrestricted"` | When `"readonly-only"`, `pre-command` denies any `run_command` invoking `gdrive mutate` (including env prefixes, paths, chains, and subshells) without false positives on `gdrive readonly` or text mentions inside other commands. |
| `blockedCommands` | `[...#CommandRule]` | `[]` | Custom Go RE2 regex rules evaluated against `run_command` `CommandLine`. |

## `#CommandRule` Schema

```cue
#CommandRule: #{
	id:            string & =~"^[a-z0-9][a-z0-9_-]*$"
	pattern:       string & !=""
	decision:      "deny" | "ask" | "force_ask" | *"deny"
	reason:        string & !=""
	caseSensitive: *false | bool
}
```

## Example `.agents/agy-admin.json`

```json
{
  "maxSwarmSteps": 120,
  "gdriveMode": "readonly-only",
  "blockedCommands": [
    {
      "id": "no-rm-rf-root",
      "pattern": "\\brm\\s+-[a-z]*r[a-z]*f\\b.*\\s+/\\s*$",
      "decision": "deny",
      "reason": "Refusing destructive recursive delete against filesystem root."
    }
  ]
}
```
