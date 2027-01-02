// contracts/brain_workflow/brain_workflow.cue
// Experiment-free CUE v0.19.0 contracts for decoupled brain-push actuation,
// discover-once bootstrap.env pinning, and MCP router safety invariants.
package brain_workflow

// #BrainPushInvocation validates arguments passed to $BRAIN_PUSH_BIN (schema-ownership boundary).
#BrainPushInvocation: {
	file:                  string & !=""
	brain:                 "kernel" | "agy"
	kind:                  "cross_brain_turn" | "ledger_entry" | "workspace_binding"
	stage_dir:             string & !=""
	dry_run:               *true | bool
	rclone_tpslimit:       4
	rclone_tpslimit_burst: 8
}

// #BootstrapEnvContract pins deterministic runtime versions and libedit/TTY crash guards.
#BootstrapEnvContract: {
	CUE_VERSION:          "v0.19.0-0.dev.0.20261225232148-95018159ac01"
	WEAVER_VERSION:       "v0.30.0"
	UV_PYTHON_PREFERENCE: "only-system"
	XONSH_NO_FG_TAKEOVER: "1"
	BRAIN_PUSH_BIN:       string & !=""
	KERNEL_CONTRACTS_DIR: string & !=""
	LEDGER_STAGE_ROOT:    string & !=""
}

// #RouterSafetyPolicy encodes the <=150ms cached EvalV3 gate and subagent bypass closure.
#RouterSafetyPolicy: {
	eval_timeout_ms:                 int & >=1 & <=150
	dry_run_default:                 true
	fail_closed:                     true
	block_subagent_direct_just:      true
	block_subagent_brain_push_apply: true
}
