@experiment(openlists)
@experiment(try)

package agy

// Closed CUE v0.18.1 definitions for Antigravity config and CLI JSON payloads
// without official https://antigravity.google/schemas/v1/*.json endpoints.

#Surface: "cli" | "desktop"

#PermissionPreset: "Request Review" | "Auto" | "Turbo"

#RestartPolicy: "always" | "on-failure" | "never"

#AgySidecarArg: #{
	key:          string & !="" & !="PLUGIN_ROOT" & !="PLUGIN_DATA"
	description?: string
	string_arg?: #{
		default_value?: string
		placeholder?:   string
	}
	workspace_arg?: #{}
}

#AgyAgentPermissions: #{
	workspace_uris?: [...string & =~"^(file://|/).+"]
	access_grants?:  [...string & !=""]
}

#AgySidecarSpec: #{
	command?:       string & !=""
	builtin?:       "schedule"
	args?:          [...string]
	restart_policy: #RestartPolicy | *"always"
	description?:   string
	display_name?:  string
	env?: [string]: string
	agent_permissions?: #AgyAgentPermissions
	arguments?:         [...#AgySidecarArg]
} & ({command: string, builtin?: _|_} | {builtin: "schedule", command?: _|_})

#AgySidecarState: #{
	enabled:    bool
	projectId?: string & !=""
}

#AgyGlobalConfig: #{
	sidecars?: [string]: #AgySidecarState
	permissionPreset?: #PermissionPreset
	...
}

#AgyProjectConfig: #{
	id:              string & !=""
	name?:           string
	workspace_uris?: [...string]
	...
}

#AgyHookCommand: #{
	type:     "command"
	command:  string & !=""
	timeout?: int & >0
}

#AgyHookMatcherGroup: #{
	matcher?: string
	hooks:    [...#AgyHookCommand] & [_, ...]
}

#AgyHookEntry: #{
	enabled?:          bool
	PreToolUse?:       [...#AgyHookMatcherGroup]
	PostToolUse?:      [...#AgyHookMatcherGroup]
	SessionStart?:     [...#AgyHookMatcherGroup]
	Stop?:             [...#AgyHookMatcherGroup]
	UserPromptSubmit?: [...#AgyHookMatcherGroup]
}

#AgyHooksConfig: {
	[string]: #AgyHookEntry
}

#AgyMCPServer: #{
	command?: string & !=""
	args?:    [...string]
	env?: [string]: string
	url?:      string & =~"^https?://.+"
	disabled?: bool | *false
}

#AgyMCPConfig: #{
	mcpServers: [string]: #AgyMCPServer
}

#AgyTokenUsage: #{
	input_tokens:      int & >=0
	output_tokens:     int & >=0
	thinking_tokens:   int & >=0
	cache_read_tokens: int & >=0
	total_tokens:      int & >=0
}

#AgyHeadlessResult: #{
	conversation_id:    string & !=""
	status:             string & !=""
	response:           string
	error?:             string
	duration_seconds:   number & >=0
	num_turns:          int & >=0
	structured_output?: {...}
	json_schema?:       {...}
	usage:              #AgyTokenUsage
}

#AgyNDJSONEvent:
	#{event: "init", init: {...}} |
		#{event: "step_update", step_update: {...}} |
		#{event: "result", result: #AgyHeadlessResult}
