@experiment(functions, openlists, try, shortcircuit)

package agy

// ---------------------------------------------------------------------------
// 1. Dual MCP Path Resolution (legacy CLI vs. shared ~/.gemini/config/)
// ---------------------------------------------------------------------------

#MCPPathResolutionInput: #{
	legacyCLI?: #AgyMCPConfig
	shared?:    #AgyMCPConfig
}

#MCPPathResolutionResult: #{
	ok:        bool
	conflicts: [...string]
}

#CheckMCPPathsFn: func(input: #MCPPathResolutionInput) -> #MCPPathResolutionResult

checkMCPPaths: #CheckMCPPathsFn & (func(input: #MCPPathResolutionInput) -> #MCPPathResolutionResult: {
	let _conflicts = {
		try {
			let _l = input.legacyCLI?.mcpServers
			let _s = input.shared?.mcpServers
			c: [
				for name, lCfg in _l
				for sName, sCfg in _s
				if name == sName && lCfg != sCfg {
					name
				},
			]
		}
		c: *[] | [...string]
	}.c
	conflicts: _conflicts
	ok:        len(_conflicts) == 0
})

// ---------------------------------------------------------------------------
// 2. Desktop-Only Sidecar Admission Gate
// ---------------------------------------------------------------------------

#SidecarAdmissionInput: #{
	id:           string & !=""
	surface:      #Surface
	isPlugin:     *false | bool
	isWorkspace:  *false | bool
	spec:         #AgySidecarSpec
	globalConfig: #AgyGlobalConfig
}

#SidecarAdmissionVerdict: #{
	admitted:       bool
	requiresReview: bool
	reason?:        string
}

#AdmitSidecarFn: func(input: #SidecarAdmissionInput) -> #SidecarAdmissionVerdict

admitSidecar: #AdmitSidecarFn & (func(input: #SidecarAdmissionInput) -> #SidecarAdmissionVerdict: {
	let _hasPerms = {
		try {
			let _p = input.spec.agent_permissions?
			v: _p != _|_
		}
		v: *false | bool
	}.v
	let _hasArgs = {
		try {
			v: len(input.spec.arguments?) > 0
		}
		v: *false | bool
	}.v
	let _needsReview = _hasPerms || _hasArgs
	let _enabled = {
		try {
			v: input.globalConfig.sidecars?[input.id]?.enabled?
		}
		v: *false | bool
	}.v

	requiresReview: _needsReview
	if input.surface != "desktop" {
		admitted: false
		reason:   "sidecars are supported on Antigravity App (desktop) only"
	}
	if input.surface == "desktop" && input.isWorkspace {
		admitted: false
		reason:   "workspace plugins (.agents/plugins/) do not run sidecars"
	}
	if input.surface == "desktop" && !input.isWorkspace && input.isPlugin && _needsReview && !_enabled {
		admitted: false
		reason:   "plugin sidecar declares agent_permissions or arguments and is not enabled in config.json"
	}
	if input.surface == "desktop" && !input.isWorkspace && (!input.isPlugin || !_needsReview || _enabled) {
		admitted: true
	}
})

// ---------------------------------------------------------------------------
// 3. OTel / Weaver Resource Attribute Bindings
// ---------------------------------------------------------------------------

#AgyOTelResource: #{
	"service.name":           "agy-admin-go" | string & !=""
	"agy.surface":            #Surface
	"agy.project.id"?:        string & !=""
	"gen_ai.system":          "google.antigravity"
	"gen_ai.operation.name"?: "execute_tool" | "chat" | string & !=""
}

// Self-checks enforced during `cue vet -c ./...`
_mcpNoConflict: checkMCPPaths({
	legacyCLI: mcpServers: gh: {command: "gh"}
	shared: mcpServers: gh:    {command: "gh"}
}) & {ok: true, conflicts: []}

_mcpConflict: checkMCPPaths({
	legacyCLI: mcpServers: gh: {command: "gh-old"}
	shared: mcpServers: gh:    {command: "gh-new"}
}) & {ok: false, conflicts: ["gh"]}

_mcpOnlyLegacy: checkMCPPaths({
	legacyCLI: mcpServers: gh: {command: "gh"}
}) & {ok: true, conflicts: []}

_sidecarBlockedOnCLI: admitSidecar({
	id:           "sched"
	surface:      "cli"
	spec:         {builtin: "schedule"}
	globalConfig: {}
}) & {admitted: false, requiresReview: false}

_sidecarPluginNeedsReview: admitSidecar({
	id:           "priv"
	surface:      "desktop"
	isPlugin:     true
	spec:         {command: "/bin/sidecar", agent_permissions: {access_grants: ["repo:read"]}}
	globalConfig: {}
}) & {admitted: false, requiresReview: true}

_sidecarPluginEnabled: admitSidecar({
	id:           "priv"
	surface:      "desktop"
	isPlugin:     true
	spec:         {command: "/bin/sidecar", agent_permissions: {access_grants: ["repo:read"]}}
	globalConfig: {sidecars: priv: {enabled: true}}
}) & {admitted: true, requiresReview: true}
