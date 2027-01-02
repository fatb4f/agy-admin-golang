// contracts/agy/swarm_guard.cue
// Authoritative CUE v0.19.0 guard policy contract for the agy-admin Antigravity plugin.
// Replaces cross-repo dotfiles/swarm.cue projection with plugin-embedded defaults
// unified at runtime against per-workspace overlays (.agents/agy-admin.{cue,json}
// or .admin/contracts/agy/swarm/profile.cue).
@experiment(functions, openlists, try, shortcircuit)

package agy

import "list"

#GdriveMode: "unrestricted" | "readonly-only"

#CommandDecision: "deny" | "ask" | "force_ask"

#CommandRule: #{
	id:            string & =~"^[a-z0-9][a-z0-9_-]*$"
	pattern:       string & !=""
	decision:      #CommandDecision | *"deny"
	reason:        string & !=""
	caseSensitive: *false | bool
}

#SwarmGuardPolicy: #{
	blockedModels:         [...string & !=""]
	blockedRoles:          [...string & !=""]
	maxTurnInvocations:    int & >=1 & <=200
	maxSwarmSteps:         int & >=1 & <=500
	maxSubagents:          int & >=1 & <=32
	maxReadLines:          int & >=50 & <=800
	largeFileBytes:        int & >=4096 & <=1048576
	timeout:               int & >=3 & <=60
	disableSubagentMcp:    *true | bool
	dotfilesGuard:         *true | bool
	enableWorkflowGate:    *true | bool
	enableRouterInterlock: *false | bool
	gdriveMode:            #GdriveMode | *"unrestricted"
	blockedCommands:       *[] | [...#CommandRule]
}

// Per-workspace policy overlay loaded from <workspace>/.agents/agy-admin.{cue,json}
// or <workspace>/.admin/contracts/agy/swarm/profile.cue (profile.guardPolicy).
// Every field is optional; unspecified fields inherit defaultSwarmGuardPolicy.
#WorkspacePolicyOverlay: #{
	blockedModels?:         [...string & !=""]
	blockedRoles?:          [...string & !=""]
	maxTurnInvocations?:    int & >=1 & <=200
	maxSwarmSteps?:         int & >=1 & <=500
	maxSubagents?:          int & >=1 & <=32
	maxReadLines?:          int & >=50 & <=800
	largeFileBytes?:        int & >=4096 & <=1048576
	timeout?:               int & >=3 & <=60
	disableSubagentMcp?:    bool
	dotfilesGuard?:         bool
	gdriveMode?:            #GdriveMode
	blockedCommands?:       [...#CommandRule]
	enableWorkflowGate?:    bool
	enableRouterInterlock?: bool
}

defaultSwarmGuardPolicy: #SwarmGuardPolicy & {
	blockedModels:         ["claude-opus", "claude-sonnet"]
	blockedRoles:          ["monitor", "poller", "watcher"]
	maxTurnInvocations:    25
	maxSwarmSteps:         80
	maxSubagents:          3
	maxReadLines:          300
	largeFileBytes:        32768
	timeout:               5
	disableSubagentMcp:    true
	dotfilesGuard:         true
	enableWorkflowGate:    true
	enableRouterInterlock: false
	gdriveMode:            "unrestricted"
	blockedCommands:       []
}

#MergeGuardPolicyFn: func(base: #SwarmGuardPolicy, overlay: #WorkspacePolicyOverlay) -> #SwarmGuardPolicy

mergeGuardPolicy: #MergeGuardPolicyFn & (func(base: #SwarmGuardPolicy, overlay: #WorkspacePolicyOverlay) -> #SwarmGuardPolicy: {
	blockedModels: {
		try {
			v: overlay.blockedModels?
		}
		v: *base.blockedModels | [...string & !=""]
	}.v
	blockedRoles: {
		try {
			v: overlay.blockedRoles?
		}
		v: *base.blockedRoles | [...string & !=""]
	}.v
	maxTurnInvocations: {
		try {
			v: overlay.maxTurnInvocations?
		}
		v: *base.maxTurnInvocations | int
	}.v
	maxSwarmSteps: {
		try {
			v: overlay.maxSwarmSteps?
		}
		v: *base.maxSwarmSteps | int
	}.v
	maxSubagents: {
		try {
			v: overlay.maxSubagents?
		}
		v: *base.maxSubagents | int
	}.v
	maxReadLines: {
		try {
			v: overlay.maxReadLines?
		}
		v: *base.maxReadLines | int
	}.v
	largeFileBytes: {
		try {
			v: overlay.largeFileBytes?
		}
		v: *base.largeFileBytes | int
	}.v
	timeout: {
		try {
			v: overlay.timeout?
		}
		v: *base.timeout | int
	}.v
	disableSubagentMcp: {
		try {
			v: overlay.disableSubagentMcp?
		}
		v: *base.disableSubagentMcp | bool
	}.v
	dotfilesGuard: {
		try {
			v: overlay.dotfilesGuard?
		}
		v: *base.dotfilesGuard | bool
	}.v
	enableWorkflowGate: {
		try {
			v: overlay.enableWorkflowGate?
		}
		v: *base.enableWorkflowGate | bool
	}.v
	enableRouterInterlock: {
		try {
			v: overlay.enableRouterInterlock?
		}
		v: *base.enableRouterInterlock | bool
	}.v
	gdriveMode: {
		try {
			v: overlay.gdriveMode?
		}
		v: *base.gdriveMode | #GdriveMode
	}.v
	blockedCommands: {
		try {
			v: overlay.blockedCommands?
		}
		v: *base.blockedCommands | [...#CommandRule]
	}.v
})

#GuardWorkerInput: #{
	role:  string & !=""
	model: string & !=""
}

#AdmitGuardWorkerFn: func(input: #GuardWorkerInput, policy: #SwarmGuardPolicy) -> bool

admitGuardWorker: #AdmitGuardWorkerFn & (func(input: #GuardWorkerInput, policy: #SwarmGuardPolicy) -> bool: !list.Contains(policy.blockedRoles, input.role) &&
	!list.Contains(policy.blockedModels, input.model))

// Compile-time self-checks enforced during `cue vet -c ./...`
_mergeEmptyOverlay: mergeGuardPolicy(defaultSwarmGuardPolicy, {}) & defaultSwarmGuardPolicy

_mergeIvacOverlay: mergeGuardPolicy(defaultSwarmGuardPolicy, {
	maxSwarmSteps: 120
	gdriveMode:    "readonly-only"
	blockedCommands: [
		{
			id:       "no-force-push"
			pattern:  "git\\s+push\\b.*--force"
			decision: "deny"
			reason:   "Force pushes are blocked by workspace policy."
		},
	]
}) & {
	maxSwarmSteps:      120
	maxTurnInvocations: 25
	maxSubagents:       3
	gdriveMode:         "readonly-only"
	blockedCommands:    [{id: "no-force-push", decision: "deny", caseSensitive: false, ...}]
}

_admitGeminiImplementer: admitGuardWorker({role: "implementer", model: "gemini-4-neon-medium"}, defaultSwarmGuardPolicy) & true
_blockMonitorRole:       admitGuardWorker({role: "monitor", model: "gemini-4-neon-medium"}, defaultSwarmGuardPolicy) & false
_blockOpusModel:         admitGuardWorker({role: "reviewer", model: "claude-opus"}, defaultSwarmGuardPolicy) & false
_disableWorkflowGate:    mergeGuardPolicy(defaultSwarmGuardPolicy, {enableWorkflowGate: false}) & {enableWorkflowGate: false, dotfilesGuard: true, ...}
_enableRouterInterlock:  mergeGuardPolicy(defaultSwarmGuardPolicy, {enableRouterInterlock: true}) & {enableRouterInterlock: true, enableWorkflowGate: true, ...}
