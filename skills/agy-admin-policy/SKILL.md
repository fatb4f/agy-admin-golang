---
name: agy-admin-policy
description: >-
  Inspect, author, tune, and validate per-workspace agy-admin guard policies
  (swarm caps, blocked models/roles, read caps, gdriveMode readonly-only, and
  PreToolUse command blocks). Use when installing agy-admin into a project or
  customizing guardrails in .agents/agy-admin.cue, .agents/agy-admin.json, or
  .admin/contracts/agy/swarm/profile.cue.
---

# AGY Admin Workspace Policy Management

Use this skill to inspect, create, or update a target project's local `agy-admin` guardrail policy without cross-repo projection.

## Resolution Precedence

`agy-admin` hooks discover the target project root from `cwd` / `workspacePaths` and load the first matching overlay file, unifying it against the plugin's embedded CUE `v0.19.0` `#WorkspacePolicyOverlay` schema and merging onto `defaultSwarmGuardPolicy`:

1. `<workspace>/.agents/agy-admin.cue` (recommended for CUE-native projects)
2. `<workspace>/.agents/agy-admin.json` (lightweight JSON alternative)
3. `<workspace>/.admin/contracts/agy/swarm/profile.cue` (`profile.guardPolicy` block — backwards-compatible with existing `.admin` repos)
4. Embedded defaults (`defaultSwarmGuardPolicy`) when no overlay exists

Environment overrides (`AGY_BLOCKED_MODELS`, `AGY_BLOCKED_ROLES`, `AGY_MAX_WORKER_STEPS`, `AGY_MAX_SWARM_STEPS`, `AGY_MAX_SUBAGENTS`, `AGY_MAX_READ_LINES`, `AGY_LARGE_FILE_BYTES`, `AGY_GDRIVE_MODE`) apply on top at runtime.

## Steps

### 1. Inspect the Active Policy
Run `agy-admin policy show` (or `../../scripts/agy-admin.sh policy show` from this skill directory) against the target workspace:

```bash
agy-admin policy show --workspace /path/to/project
```

Confirm `workspaceRoot`, `sourceKind`, `sourcePath`, and the merged `policy` fields.

### 2. Author or Tune a Workspace Overlay
Create or edit `<workspace>/.agents/agy-admin.cue` (only specify the fields you want to override — all other fields inherit plugin defaults):

```cue
// <workspace>/.agents/agy-admin.cue
maxSwarmSteps: 120
gdriveMode:    "readonly-only"
blockedCommands: [
	{
		id:       "block-force-push"
		pattern:  "git\\s+push\\b.*(--force|-f\\b)"
		decision: "deny"
		reason:   "Force pushes are disallowed in this repository."
	},
]
```

See [references/policy-schema.md](references/policy-schema.md) for all supported fields, bounds, and `PreToolUse` command rule semantics.

### 3. Validate Strictly (Fail-Closed Check)
Always validate after editing so malformed CUE, unknown keys, out-of-range integers, or invalid regexes are caught immediately (hooks fail closed on invalid overlays):

```bash
agy-admin policy check --workspace /path/to/project
```

### 4. Smoke-Test a Hook Payload
Verify a `PreToolUse` command gate (for example, `gdrive mutate` under `gdriveMode: "readonly-only"`):

```bash
printf '{"cwd":"/path/to/project","toolCall":{"name":"run_command","args":{"CommandLine":"gdrive mutate trash FILE_ID"}}}\n' \
  | agy-admin hook pre-command
```

Confirm stdout returns `{"decision":"deny",...}` with exit code `0`.
