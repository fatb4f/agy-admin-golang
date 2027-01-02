// contracts/agy/plugin_manifest.cue
// Authoritative Antigravity plugin manifest & hooks definitions for agy-admin,
// unified against cue.mod/gen/upstream/plugin_gen.cue (Draft 2020-12).
package agy

import "github.com/agy-admin/agy-admin-go/cue.mod/gen/upstream"

#StrictAgyPluginManifest: upstream.#agy_cli_plugin_schema & {
	$schema!:     "https://antigravity.google/schemas/v1/plugin.json"
	name!:        =~"^[a-z0-9]+(-[a-z0-9]+)*$"
	displayName!: string & !=""
	version!:     string & =~"^[0-9]+\\.[0-9]+\\.[0-9]+(-[a-zA-Z0-9.-]+)?$"
	description!: string & !=""
	logo!:        string & =~"^[a-zA-Z0-9_./-]+\\.(svg|png|jpg|jpeg|webp)$"
	repository!:  string & =~"^https://github\\.com/.+"
	license!:     string & !=""
}

pluginManifest: #StrictAgyPluginManifest & {
	$schema:     "https://antigravity.google/schemas/v1/plugin.json"
	name:        "agy-admin"
	displayName: "AGY Admin"
	version:     "0.1.0"
	description: "Contract-first CUE v0.19.0-edge governance, swarm and command guardrails, worktree/CI gates, and per-workspace policy overlays."
	logo:        "assets/logo.svg"
	suggestedPrompts: [
		"Inspect the active agy-admin guard policy for this workspace",
		"Create a workspace .agents/agy-admin.cue policy overlay for this project",
		"Validate a worktree seed or CI merge readiness payload against agy-admin contracts",
	]
	author: {
		name: "fatb4f"
		url:  "https://github.com/fatb4f"
	}
	homepage:   "https://github.com/fatb4f/agy-admin-golang"
	repository: "https://github.com/fatb4f/agy-admin-golang"
	license:    "Apache-2.0"
	keywords: [
		"governance",
		"cue",
		"swarm",
		"guardrails",
		"opentelemetry",
		"weaver",
	]
}

pluginHooks: #AgyHooksConfig & {
	"agy-admin-model-and-step-gate": {
		PreInvocation: [
			{
				type:    "command"
				command: "./scripts/agy-admin-hook.sh pre-invocation"
				timeout: 15
			},
		]
	}
	"agy-admin-tool-gate": {
		PreToolUse: [
			{
				matcher: "invoke_subagent|define_subagent|swarm"
				hooks: [
					{
						type:    "command"
						command: "./scripts/agy-admin-hook.sh pre-subagent"
						timeout: 15
					},
				]
			},
			{
				matcher: "read_file"
				hooks: [
					{
						type:    "command"
						command: "./scripts/agy-admin-hook.sh pre-read"
						timeout: 15
					},
				]
			},
			{
				matcher: "write_file|edit_file"
				hooks: [
					{
						type:    "command"
						command: "./scripts/agy-admin-hook.sh pre-write"
						timeout: 15
					},
				]
			},
			{
				matcher: "run_command"
				hooks: [
					{
						type:    "command"
						command: "./scripts/agy-admin-hook.sh pre-command"
						timeout: 15
					},
				]
			},
		]
	}
	"agy-admin-ledger-stop": {
		Stop: [
			{
				type:    "command"
				command: "./scripts/agy-admin-hook.sh stop"
				timeout: 15
			},
		]
	}
}

pluginMCPConfig: #AgyMCPConfig & {
	mcpServers: {
		workflow: {
			command: "agy-admin"
			args: [
				"mcp",
				"serve",
				"--just-router",
				"--justfile",
				"workflow:./workflow/justfile",
			]
			env: {
				UV_PYTHON_PREFERENCE: "only-system"
				XONSH_NO_FG_TAKEOVER: "1"
			}
		}
	}
}

// Compile-time guardrail: require --just-router so mcp_config.json can never bypass CUE validation.
_mcpRequiresJustRouter: [for a in pluginMCPConfig.mcpServers.workflow.args if a == "--just-router" {a}] & ["--just-router"]
