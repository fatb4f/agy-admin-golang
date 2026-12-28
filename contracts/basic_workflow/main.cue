// contracts/basic_workflow/main.cue
// End-to-end basic workflow envelope, 8-stage ordered pipeline graph, and unified
// fail-closed evaluators composing the six schema-delimited sibling fragments.
// Imports ONLY stdlib + the 6 sibling fragments (zero direct cue.mod/gen imports).
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package basic_workflow

import (
	"list"
	ciPkg "github.com/agy-admin/agy-admin-go/contracts/basic_workflow/ci_checks"
	convPkg "github.com/agy-admin/agy-admin-go/contracts/basic_workflow/conversation"
	wtPkg "github.com/agy-admin/agy-admin-go/contracts/basic_workflow/git_worktree"
	planPkg "github.com/agy-admin/agy-admin-go/contracts/basic_workflow/planning"
	prPkg "github.com/agy-admin/agy-admin-go/contracts/basic_workflow/pull_request"
	telPkg "github.com/agy-admin/agy-admin-go/contracts/basic_workflow/telemetry"
)

// ---------------------------------------------------------------------------
// Pipeline Stage Graph (8 Weaver Stages) vs. Workflow Lifecycle Status
// ---------------------------------------------------------------------------

// #WorkflowStage enumerates the 8 concrete pipeline/telemetry stages derived
// from Weaver V2 (`semconv/model/agy.yaml`), spanning phases 1-7 (with phase 6
// split into pull_request -> ci_checks).
#WorkflowStage: telPkg.#WorkflowStage

#StageEdge: #{
	from: #WorkflowStage
	to:   #WorkflowStage
}

workflowStageOrder: [...#WorkflowStage] & [
	"conversation",
	"milestone",
	"parent_issue",
	"sub_issue",
	"worktree",
	"pull_request",
	"ci_checks",
	"cleanup",
]

workflowStageGraph: [...#StageEdge] & [
	{from: "conversation", to: "milestone"},
	{from: "milestone", to: "parent_issue"},
	{from: "parent_issue", to: "sub_issue"},
	{from: "sub_issue", to: "worktree"},
	{from: "worktree", to: "pull_request"},
	{from: "pull_request", to: "ci_checks"},
	{from: "ci_checks", to: "cleanup"},
]

// #WorkflowLifecycleStatus tracks runtime execution/review/cleanup state
// separately from #WorkflowStage so lifecycle checks never collide with stage enums.
#WorkflowLifecycleStatus:
	"seeded" |
		"executing" |
		"tracked" |
		"pr_opened" |
		"in_review" |
		"approved" |
		"changes_requested" |
		"blocked" |
		"merged" |
		"cleaned_up"

// ---------------------------------------------------------------------------
// Re-Exported Fragment Contracts, Defaults & Standalone Evaluators
// ---------------------------------------------------------------------------

#TreePolicy: wtPkg.#TreePolicy

#TreeSnapshot: wtPkg.#TreeSnapshot

#TreeVerdict: wtPkg.#TreeVerdict

defaultAgyTreePolicy: wtPkg.defaultAgyTreePolicy

validateTree: wtPkg.validateTree

// Unifies git_worktree.#SyntheticHeadSeed with conversation.#ConversationRef so
// the closed 4-field conversation identity is enforced identically across both fragments.
#SyntheticHeadSeed: wtPkg.#SyntheticHeadSeed & {
	conversation: convPkg.#ConversationRef
}

#SeedAdmissionVerdict: wtPkg.#SeedAdmissionVerdict

admitSeed: wtPkg.admitSeed

#WorktreeTopologySnapshot: wtPkg.#WorktreeTopologySnapshot

#WorktreeHygienePolicy: wtPkg.#WorktreeHygienePolicy

#WorktreeHygieneVerdict: wtPkg.#WorktreeHygieneVerdict

defaultWorktreeHygienePolicy: wtPkg.defaultWorktreeHygienePolicy

validateWorktreeTopology: wtPkg.validateWorktreeTopology

#IntegrationPromotionGate: wtPkg.#IntegrationPromotionGate & ciPkg.#PromotionGateSummary

#PlanningPolicy: planPkg.#PlanningPolicy

defaultPlanningPolicy: planPkg.defaultPlanningPolicy

#CheckGatePolicy: ciPkg.#CheckGatePolicy

defaultCheckGatePolicy: ciPkg.defaultCheckGatePolicy

#MergeReadinessVerdict: ciPkg.#MergeReadinessVerdict

#WorktreeSeedSpan: telPkg.#WorktreeSeedSpan

#WorkflowContractSpan: telPkg.#WorkflowContractSpan

#StageSpanRecord: telPkg.#StageSpanRecord

#TelemetrySignOff: telPkg.#TelemetrySignOff

// ---------------------------------------------------------------------------
// End-to-End Basic Workflow Envelope & Unified Evaluator
// ---------------------------------------------------------------------------

#WorktreeStageBinding: #{
	seed:          #SyntheticHeadSeed
	policy:        wtPkg.#TreePolicy | *wtPkg.defaultAgyTreePolicy
	topology?:     wtPkg.#WorktreeTopologySnapshot
	hygienePolicy: wtPkg.#WorktreeHygienePolicy | *wtPkg.defaultWorktreeHygienePolicy
}

#BasicWorkflowEnvelope: #{
	conversation:   convPkg.#SeedExecutionBinding
	planning:       planPkg.#PlanningEnvelope
	planningPolicy: planPkg.#PlanningPolicy | *planPkg.defaultPlanningPolicy
	worktree:       #WorktreeStageBinding
	pullRequest:    prPkg.#PullRequestLifecycle
	status:         #WorkflowLifecycleStatus
	telemetrySpan?: telPkg.#WorkflowContractSpan
	stageSpans:     *[] | [...telPkg.#StageSpanRecord]
}

#BasicWorkflowVerdict: #{
	ok:         bool
	violations: [...string]
}

#ValidateBasicWorkflowFn: func(env: #BasicWorkflowEnvelope) -> #BasicWorkflowVerdict

validateBasicWorkflow: #ValidateBasicWorkflowFn & (func(env: #BasicWorkflowEnvelope) -> #BasicWorkflowVerdict: {
	let _conv = env.conversation
	let _seed = env.worktree.seed
	let _pr = env.pullRequest
	let _advancing = env.status == "approved" || env.status == "merged" || env.status == "cleaned_up"
	let _isWorkerRole = _seed.targetRole == "feature" || _seed.targetRole == "test"
	let _hasActiveSubIssue = {
		try {
			_s: env.planning.activeSubIssueNumber?
			v:  _s != _|_
		}
		v: *false | bool
	}.v

	// 1. Fragment-level evaluations
	let _convRes = convPkg.validateConversation(_conv)
	let _planRes = planPkg.validatePlanning(env.planning, env.planningPolicy, _advancing)
	let _seedRes = wtPkg.admitSeed(_seed, env.worktree.policy)
	let _prBinding = {
		repositoryURL:     _seed.repository
		targetRole:        _seed.targetRole
		baseCommit:        _seed.baseCommit
		headCommit:        _conv.headCommit
		headBranch:        _seed.targetBranch
		parentIssueNumber: env.planning.parentIssue.graphqlIssue.number
		if _hasActiveSubIssue {
			subIssueNumber: env.planning.activeSubIssueNumber
		}
	}
	let _prRes = prPkg.validatePullRequest(_pr, _prBinding)

	// 2. Cross-stage bindings (conversation <-> worktree seed, worktree role <-> milestone parent/sub-issue)
	let _crossSeedViolations = [
		if _seed.seedId != _conv.seedId {
			"worktree.seed.seedId '\(_seed.seedId)' does not match conversation.seedId '\(_conv.seedId)'"
		},
		if _seed.conversation.conversationId != _conv.conversation.conversationId {
			"worktree.seed.conversation.conversationId does not match conversation.conversation.conversationId"
		},
		if _seed.conversation.surface != _conv.conversation.surface {
			"worktree.seed.conversation.surface does not match conversation.conversation.surface"
		},
		if _seed.conversation.promptDigest != _conv.conversation.promptDigest {
			"worktree.seed.conversation.promptDigest does not match conversation.conversation.promptDigest"
		},
		if _isWorkerRole && !_hasActiveSubIssue {
			"worker worktree (role '\(_seed.targetRole)') must bind planning.activeSubIssueNumber to a milestone sub-issue"
		},
		if _seed.targetRole == "integration" && _hasActiveSubIssue {
			"integration worktree represents parent issue #\(env.planning.parentIssue.graphqlIssue.number) and must not set planning.activeSubIssueNumber"
		},
	]

	// 3. Worktree cleanup / topology verification (stage 7)
	let _hasTopology = {
		try {
			_t: env.worktree.topology?
			v:  _t != _|_
		}
		v: *false | bool
	}.v
	let _topologyViolations = {
		if _hasTopology {
			let _topoRes = wtPkg.validateWorktreeTopology(env.worktree.topology, env.worktree.hygienePolicy)
			let _retainedWorkerViolations = [
				if env.status == "cleaned_up" && _isWorkerRole
				for w in env.worktree.topology.worktrees
				if w.branch == _seed.targetBranch || w.path == _seed.worktreePath {
					"cleaned_up worker worktree '\(_seed.worktreePath)' (branch '\(_seed.targetBranch)') must be deleted after merge into integration/main"
				},
			]
			list.Concat([_topoRes.violations, _retainedWorkerViolations])
		}
		if !_hasTopology && env.status == "cleaned_up" {
			["status 'cleaned_up' requires worktree.topology verification"]
		}
		if !_hasTopology && env.status != "cleaned_up" {
			[]
		}
	}

	// 4. Telemetry contract span & per-stage span parity
	let _hasContractSpan = {
		try {
			_sp: env.telemetrySpan?
			v:   _sp != _|_
		}
		v: *false | bool
	}.v
	let _contractSpanViolations = {
		if _hasContractSpan {
			telPkg.validateContractSpan(
				env.telemetrySpan,
				_conv.execution.conversationId,
				_conv.execution.surface,
				"contracts/basic_workflow",
			).violations
		}
		if !_hasContractSpan {
			[]
		}
	}
	let _stageSpanLink = {
		conversationId:    _conv.execution.conversationId
		surface:           _conv.execution.surface
		promptDigest:      _conv.execution.promptDigest
		milestoneNumber:   env.planning.milestone.graphqlMilestone.number
		parentIssueNumber: env.planning.parentIssue.graphqlIssue.number
		if _hasActiveSubIssue {
			subIssueNumber: env.planning.activeSubIssueNumber
		}
		seedId:         _seed.seedId
		worktreeRole:   _seed.targetRole
		worktreeBranch: _seed.targetBranch
		baseRef:        _seed.baseRef
		baseCommit:     _seed.baseCommit
		headCommit:     _conv.headCommit
		prNumber:       _pr.number
	}
	let _stageSpanRes = telPkg.validateStageSpanLinks(
		env.stageSpans,
		_stageSpanLink,
	)

	let _all = list.Concat([
		_convRes.violations,
		_planRes.violations,
		_seedRes.violations,
		_crossSeedViolations,
		_topologyViolations,
		_prRes.violations,
		_contractSpanViolations,
		_stageSpanRes.violations,
	])
	violations: _all
	ok:         len(_all) == 0
})

// ---------------------------------------------------------------------------
// End-to-End Merge Evidence, Unified Merge Evaluator & Closed Gate
// ---------------------------------------------------------------------------

#MergeEvidence: #{
	targetCommit:            wtPkg.#CommitOID
	baseCommit:              wtPkg.#CommitOID
	expectedBaseRef:         ciPkg.#BaseBranch
	workflow:                #BasicWorkflowEnvelope
	restCheckRuns:           *[] | [...ciPkg.#RestCheckRunRecord]
	restCheckSuites:         *[] | [...ciPkg.#RestCheckSuiteRecord]
	graphqlCheckRuns:        *[] | [...ciPkg.#GraphQLCheckRunRecord]
	graphqlCheckSuites:      *[] | [...ciPkg.#GraphQLCheckSuiteRecord]
	graphqlStatusContexts:   *[] | [...ciPkg.#GraphQLStatusContextRecord]
	graphqlRollup?:          ciPkg.#StatusCheckRollup
	cliChecks:               ciPkg.#CliPrChecksSnapshot
	branchProtection:        ciPkg.#BranchProtectionSnapshot
	telemetry?:              telPkg.#TelemetrySignOff
	requestedMergeMethod:    ciPkg.#RestMergeMethod
	promotionGate?:          #IntegrationPromotionGate
	unresolvedReviewThreads: *0 | int & >=0
	behindBase:              *false | bool
}

#EvaluateMergeReadinessFn: func(ev: #MergeEvidence, policy: #CheckGatePolicy) -> #MergeReadinessVerdict

evaluateMergeReadiness: #EvaluateMergeReadinessFn & (func(ev: #MergeEvidence, policy: #CheckGatePolicy) -> #MergeReadinessVerdict: {
	let _wfRes = validateBasicWorkflow(ev.workflow)
	let _pr = ev.workflow.pullRequest
	let _exec = ev.workflow.conversation.execution

	let _hasRollup = {
		try {
			_r: ev.graphqlRollup?
			v:  _r != _|_
		}
		v: *false | bool
	}.v
	let _hasPromotionGate = {
		try {
			_pg: ev.promotionGate?
			v:   _pg != _|_
		}
		v: *false | bool
	}.v

	let _checksEv = {
		targetCommit:    ev.targetCommit
		baseCommit:      ev.baseCommit
		expectedBaseRef: ev.expectedBaseRef
		pullRequest: {
			state:            _pr.state
			draft:            _pr.draft
			headCommit:       _pr.headCommit
			baseCommit:       _pr.baseCommit
			baseBranch:       _pr.baseBranch
			mergeable:        _pr.graphqlPR.mergeable
			mergeStateStatus: _pr.graphqlPR.mergeStateStatus
			reviews: [
				for r in _pr.reviews {
					commitOid: r.review.commit.oid
					state:     r.review.state
				},
			]
		}
		restCheckRuns:         ev.restCheckRuns
		restCheckSuites:       ev.restCheckSuites
		graphqlCheckRuns:      ev.graphqlCheckRuns
		graphqlCheckSuites:    ev.graphqlCheckSuites
		graphqlStatusContexts: ev.graphqlStatusContexts
		if _hasRollup {
			graphqlRollup: ev.graphqlRollup
		}
		cliChecks:            ev.cliChecks
		branchProtection:     ev.branchProtection
		requestedMergeMethod: ev.requestedMergeMethod
		if _hasPromotionGate {
			promotionGate: ev.promotionGate
		}
		unresolvedReviewThreads: ev.unresolvedReviewThreads
		behindBase:              ev.behindBase
	}
	let _checksRes = ciPkg.evaluateChecks(_checksEv, policy)

	let _hasTelemetry = {
		try {
			_t: ev.telemetry?
			v:  _t != _|_
		}
		v: *false | bool
	}.v
	let _telRes = {
		if _hasTelemetry {
			telPkg.validateTelemetrySignOff(ev.telemetry, {
				commitOID:               ev.targetCommit
				conversationId:          _exec.conversationId
				promptDigest:            _exec.promptDigest
				surface:                 _exec.surface
				expectedContractPackage: "contracts/basic_workflow"
			}, policy.requireTelemetrySignOff, policy.requireRedactionClean)
		}
		if !_hasTelemetry {
			ok: false
			holds: [
				if policy.requireTelemetrySignOff || policy.requireRedactionClean {
					"missing telemetry/redaction sign-off"
				},
			]
			rejects: []
		}
	}

	let _rejects = list.Concat([
		_wfRes.violations,
		_checksRes.rejectReasons,
		_telRes.rejects,
	])
	let _holds = list.Concat([
		_checksRes.holdReasons,
		_telRes.holds,
	])
	let _allReasons = list.Concat([_rejects, _holds])

	rejectReasons:             _rejects
	holdReasons:               _holds
	reasons:                   _allReasons
	missingRequiredContexts:   _checksRes.missingRequiredContexts
	duplicateRequiredContexts: _checksRes.duplicateRequiredContexts
	eligible:                  len(_rejects) == 0 && len(_holds) == 0
	decision: {
		if len(_rejects) > 0 {"REJECT"}
		if len(_rejects) == 0 && len(_holds) > 0 {"HOLD"}
		if len(_rejects) == 0 && len(_holds) == 0 {"ALLOW_MERGE"}
	}
})

// Closed gate binding merge evidence + policy and requiring ALLOW_MERGE via unification.
#MergeEligibleGate: #{
	evidence: #MergeEvidence
	policy:   #CheckGatePolicy | *defaultCheckGatePolicy
	_verdict: evaluateMergeReadiness(evidence, policy)
	_verdict: {
		eligible: true
		decision: "ALLOW_MERGE"
	}
}

// ---------------------------------------------------------------------------
// Self-Checks Enforced During `cue vet -c ./...` (synthetic data)
// ---------------------------------------------------------------------------

_stageCountCheck: len(workflowStageOrder) & 8
_edgeCountCheck:  len(workflowStageGraph) & 7

_sampleDigest:     "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
_sampleBaseCommit: "1111111111111111111111111111111111111111"
_sampleHeadCommit: "2222222222222222222222222222222222222222"

_sampleResult: {
	conversation_id:  "conv-bw-001"
	status:           "success"
	response:         "implemented basic workflow contracts"
	duration_seconds: 9.5
	num_turns:        2
	usage: {
		input_tokens:      100
		output_tokens:     50
		thinking_tokens:   10
		cache_read_tokens: 0
		total_tokens:      160
	}
}

_sampleMilestone: {
	number: 1
	state:  "OPEN"
	title:  "Basic Workflow Contracts"
}

_sampleEnvelope: {
	conversation: {
		seedId: "seed-feature-042"
		conversation: {
			conversationId: "conv-bw-001"
			surface:        "cli"
			promptDigest:   _sampleDigest
		}
		execution: {
			conversationId: "conv-bw-001"
			surface:        "cli"
			promptDigest:   _sampleDigest
			events: [
				{event: "init", init: {phase: "start"}},
				{event: "result", result: _sampleResult},
			]
			result: _sampleResult
		}
		headCommit: _sampleHeadCommit
	}
	planning: {
		milestone: {
			graphqlMilestone: _sampleMilestone
		}
		parentIssue: {
			graphqlIssue: {
				id:     "I_bw_042"
				number: 42
				state:  "OPEN"
				title:  "Restructure basic workflow contracts"
				subIssuesSummary: {
					total:            1
					completed:        0
					percentCompleted: 0
				}
				issueDependenciesSummary: {
					blockedBy:      0
					blocking:       0
					totalBlockedBy: 0
					totalBlocking:  0
				}
			}
			milestone: _sampleMilestone
		}
		subIssues: [
			{
				parentIssueNumber: 42
				graphqlIssue: {
					id:     "I_bw_043"
					number: 43
					state:  "OPEN"
					title:  "Implement workflow fragments"
				}
				milestone: _sampleMilestone
			},
		]
		activeSubIssueNumber: 43
	}
	worktree: {
		seed: {
			seedId: "seed-feature-042"
			conversation: {
				conversationId: "conv-bw-001"
				surface:        "cli"
				promptDigest:   _sampleDigest
			}
			repository:   "https://github.com/example-org/example-repo.git"
			baseRef:      "refs/heads/integration/main"
			baseCommit:   _sampleBaseCommit
			targetRole:   "feature"
			targetBranch: "feat/basic-workflow"
			worktreePath: "/home/dev/src/worktrees/example-repo/feat-basic-workflow"
			locked:       false
			storage:      "memory"
			treeSnapshot: {
				repo:      "https://github.com/example-org/example-repo.git"
				ref:       "refs/heads/integration/main"
				commitOID: _sampleBaseCommit
				entries: [
					{path: "contracts/basic_workflow/main.cue", kind: "file", mode: "0644"},
				]
			}
		}
		policy: defaultAgyTreePolicy
	}
	pullRequest: {
		repository: "example-org/example-repo"
		number:     101
		headBranch: "feat/basic-workflow"
		baseBranch: "integration/main"
		headCommit: _sampleHeadCommit
		baseCommit: _sampleBaseCommit
		draft:      false
		state:      "OPEN"
		graphqlPR: {
			number:           101
			title:            "feat: basic workflow contracts"
			state:            "OPEN"
			headRefName:      "feat/basic-workflow"
			baseRefName:      "integration/main"
			headRefOid:       _sampleHeadCommit
			baseRefOid:       _sampleBaseCommit
			isDraft:          false
			mergeable:        "MERGEABLE"
			mergeStateStatus: "CLEAN"
		}
		cliView: {
			number:      101
			title:       "feat: basic workflow contracts"
			state:       "OPEN"
			headRefName: "feat/basic-workflow"
			baseRefName: "integration/main"
			headRefOid:  _sampleHeadCommit
			baseRefOid:  _sampleBaseCommit
			isDraft:     false
		}
		reviews: [
			{
				review: {
					id:     "PRR_bw_001"
					state:  "APPROVED"
					commit: {oid: _sampleHeadCommit}
				}
			},
		]
		closingIssueNumbers: [43]
	}
	status: "approved"
	telemetrySpan: {
		spanName: "agy.contract.validate contracts/basic_workflow"
		attributes: {
			"agy.surface":           "cli"
			"agy.contract.package":  "contracts/basic_workflow"
			"agy.contract.admitted": true
			"agy.conversation.id":   "conv-bw-001"
		}
	}
	stageSpans: [
		{
			stage: "conversation"
			span: {
				spanName: "agy.workflow.conversation conv-bw-001"
				attributes: {
					"agy.surface":                    "cli"
					"agy.conversation.id":            "conv-bw-001"
					"agy.conversation.prompt_digest": _sampleDigest
					"agy.workflow.stage":             "conversation"
				}
			}
		},
		{
			stage: "milestone"
			span: {
				spanName: "agy.workflow.milestone #1"
				attributes: {
					"agy.surface":                   "cli"
					"agy.conversation.id":           "conv-bw-001"
					"agy.workflow.stage":            "milestone"
					"agy.workflow.milestone_number": 1
				}
			}
		},
	]
}

_validWorkflowCheck: validateBasicWorkflow(_sampleEnvelope) & {ok: true, violations: []}

_validIntegrationWorkflowCheck: validateBasicWorkflow({
	conversation: {
		seedId:       "seed-integration-main"
		conversation: _sampleEnvelope.conversation.conversation
		execution:    _sampleEnvelope.conversation.execution
		headCommit:   _sampleHeadCommit
	}
	planning: {
		milestone:   _sampleEnvelope.planning.milestone
		parentIssue: _sampleEnvelope.planning.parentIssue
		subIssues:   _sampleEnvelope.planning.subIssues
	}
	worktree: {
		seed: {
			seedId:       "seed-integration-main"
			conversation: _sampleEnvelope.conversation.conversation
			repository:   "https://github.com/example-org/example-repo.git"
			baseRef:      "refs/heads/main"
			baseCommit:   _sampleBaseCommit
			targetRole:   "integration"
			targetBranch: "integration/main"
			worktreePath: "/home/dev/src/worktrees/example-repo/integration-main"
			locked:       true
			storage:      "filesystem"
			treeSnapshot: {
				repo:      "https://github.com/example-org/example-repo.git"
				ref:       "refs/heads/main"
				commitOID: _sampleBaseCommit
				entries: [
					{path: "contracts/basic_workflow/main.cue", kind: "file", mode: "0644"},
				]
			}
		}
		policy: defaultAgyTreePolicy
	}
	pullRequest: {
		repository: "example-org/example-repo"
		number:     102
		headBranch: "integration/main"
		baseBranch: "main"
		headCommit: _sampleHeadCommit
		baseCommit: _sampleBaseCommit
		draft:      false
		state:      "OPEN"
		graphqlPR: {
			number:           102
			title:            "feat: promote integration/main (parent issue #42)"
			state:            "OPEN"
			headRefName:      "integration/main"
			baseRefName:      "main"
			headRefOid:       _sampleHeadCommit
			baseRefOid:       _sampleBaseCommit
			isDraft:          false
			mergeable:        "MERGEABLE"
			mergeStateStatus: "CLEAN"
		}
		cliView: {
			number:      102
			title:       "feat: promote integration/main (parent issue #42)"
			state:       "OPEN"
			headRefName: "integration/main"
			baseRefName: "main"
			headRefOid:  _sampleHeadCommit
			baseRefOid:  _sampleBaseCommit
			isDraft:     false
		}
		reviews:             _sampleEnvelope.pullRequest.reviews
		closingIssueNumbers: [42]
	}
	status:        "approved"
	telemetrySpan: _sampleEnvelope.telemetrySpan
}) & {ok: true, violations: []}

_missingParentMilestoneRejected: validateBasicWorkflow({
	conversation: _sampleEnvelope.conversation
	planning: {
		milestone: _sampleEnvelope.planning.milestone
		parentIssue: {
			graphqlIssue: _sampleEnvelope.planning.parentIssue.graphqlIssue
		}
		subIssues:            _sampleEnvelope.planning.subIssues
		activeSubIssueNumber: 43
	}
	worktree:      _sampleEnvelope.worktree
	pullRequest:   _sampleEnvelope.pullRequest
	status:        _sampleEnvelope.status
	telemetrySpan: _sampleEnvelope.telemetrySpan
}) & {ok: false}

_cleanedUpWithRetainedWorkerRejected: validateBasicWorkflow({
	conversation: _sampleEnvelope.conversation
	planning:     _sampleEnvelope.planning
	worktree: {
		seed:   _sampleEnvelope.worktree.seed
		policy: _sampleEnvelope.worktree.policy
		topology: {
			repository:        "https://github.com/example-org/example-repo.git"
			integrationBranch: "integration/main"
			worktrees: [
				{
					path:       "/srv/repos/example-repo"
					role:       "main"
					branch:     "main"
					headCommit: _sampleBaseCommit
					locked:     false
					clean:      true
				},
				{
					path:       "/home/dev/src/worktrees/example-repo/integration-main"
					role:       "integration"
					branch:     "integration/main"
					headCommit: _sampleHeadCommit
					locked:     true
					clean:      true
				},
				{
					path:       "/home/dev/src/worktrees/example-repo/feat-basic-workflow"
					role:       "feature"
					branch:     "feat/basic-workflow"
					headCommit: _sampleHeadCommit
					locked:     false
					clean:      true
				},
			]
		}
	}
	pullRequest:   _sampleEnvelope.pullRequest
	status:        "cleaned_up"
	telemetrySpan: _sampleEnvelope.telemetrySpan
}) & {
	ok: false
	violations: [
		"cleaned_up worker worktree '/home/dev/src/worktrees/example-repo/feat-basic-workflow' (branch 'feat/basic-workflow') must be deleted after merge into integration/main",
	]
}

_cleanedUpWithoutTopologyRejected: validateBasicWorkflow({
	conversation:  _sampleEnvelope.conversation
	planning:      _sampleEnvelope.planning
	worktree:      _sampleEnvelope.worktree
	pullRequest:   _sampleEnvelope.pullRequest
	status:        "cleaned_up"
	telemetrySpan: _sampleEnvelope.telemetrySpan
}) & {
	ok: false
	violations: [
		"status 'cleaned_up' requires worktree.topology verification",
	]
}

_cleanedUpWithValidTopologyPasses: validateBasicWorkflow({
	conversation: _sampleEnvelope.conversation
	planning:     _sampleEnvelope.planning
	worktree: {
		seed:   _sampleEnvelope.worktree.seed
		policy: _sampleEnvelope.worktree.policy
		topology: {
			repository:        "https://github.com/example-org/example-repo.git"
			integrationBranch: "integration/main"
			worktrees: [
				{
					path:       "/srv/repos/example-repo"
					role:       "main"
					branch:     "main"
					headCommit: _sampleBaseCommit
					locked:     false
					clean:      true
				},
				{
					path:       "/home/dev/src/worktrees/example-repo/integration-main"
					role:       "integration"
					branch:     "integration/main"
					headCommit: _sampleHeadCommit
					locked:     true
					clean:      true
				},
			]
		}
	}
	pullRequest:   _sampleEnvelope.pullRequest
	status:        "cleaned_up"
	telemetrySpan: _sampleEnvelope.telemetrySpan
}) & {ok: true, violations: []}

_sampleMergeEvidence: {
	targetCommit:    _sampleHeadCommit
	baseCommit:      _sampleBaseCommit
	expectedBaseRef: "integration/main"
	workflow:        _sampleEnvelope
	graphqlCheckRuns: [
		{
			headSha: _sampleHeadCommit
			checkRun: {
				name:       "cue-vet"
				status:     "COMPLETED"
				conclusion: "SUCCESS"
				isRequired: true
				checkSuite: {commit: {oid: _sampleHeadCommit}}
			}
		},
		{
			headSha: _sampleHeadCommit
			checkRun: {
				name:       "go-test"
				status:     "COMPLETED"
				conclusion: "SUCCESS"
				isRequired: true
				checkSuite: {commit: {oid: _sampleHeadCommit}}
			}
		},
		{
			headSha: _sampleHeadCommit
			checkRun: {
				name:       "weaver-check"
				status:     "COMPLETED"
				conclusion: "SUCCESS"
				isRequired: true
				checkSuite: {commit: {oid: _sampleHeadCommit}}
			}
		},
	]
	cliChecks: {
		headSha:  _sampleHeadCommit
		exitCode: 0
		checks: [
			{name: "cue-vet", bucket: "pass", state: "SUCCESS"},
			{name: "go-test", bucket: "pass", state: "SUCCESS"},
			{name: "weaver-check", bucket: "pass", state: "SUCCESS"},
		]
	}
	branchProtection: {
		branch: "integration/main"
		graphqlRule: {
			pattern:                        "integration/main"
			requiresStatusChecks:           true
			requiresStrictStatusChecks:     true
			requiresApprovingReviews:       true
			requiredApprovingReviewCount:   1
			requiredStatusCheckContexts:    ["cue-vet", "go-test", "weaver-check"]
			dismissesStaleReviews:          true
			requiresConversationResolution: true
			requiresLinearHistory:          false
			requiresCommitSignatures:       false
			isAdminEnforced:                true
			requireLastPushApproval:        true
		}
	}
	telemetry: {
		commitOID:          _sampleHeadCommit
		conversationId:     "conv-bw-001"
		promptDigest:       _sampleDigest
		surface:            "cli"
		contractPackage:    "contracts/basic_workflow"
		runId:              "run-bw-001"
		fresh:              true
		assignedChecksOnce: true
		redactionClean:     true
		contractSpan: {
			spanName: "agy.contract.validate contracts/basic_workflow"
			attributes: {
				"agy.surface":           "cli"
				"agy.contract.package":  "contracts/basic_workflow"
				"agy.contract.admitted": true
				"agy.conversation.id":   "conv-bw-001"
			}
		}
		stageSpans: _sampleEnvelope.stageSpans
	}
	requestedMergeMethod:    "merge"
	unresolvedReviewThreads: 0
	behindBase:              false
}

_allowMergeCheck: evaluateMergeReadiness(_sampleMergeEvidence, defaultCheckGatePolicy) & {
	eligible: true
	decision: "ALLOW_MERGE"
}

_validMergeGateCheck: #MergeEligibleGate & {
	evidence: _sampleMergeEvidence
}

_missingTelemetryHolds: evaluateMergeReadiness({
	targetCommit:         _sampleMergeEvidence.targetCommit
	baseCommit:           _sampleMergeEvidence.baseCommit
	expectedBaseRef:      _sampleMergeEvidence.expectedBaseRef
	workflow:             _sampleMergeEvidence.workflow
	graphqlCheckRuns:     _sampleMergeEvidence.graphqlCheckRuns
	cliChecks:            _sampleMergeEvidence.cliChecks
	branchProtection:     _sampleMergeEvidence.branchProtection
	requestedMergeMethod: _sampleMergeEvidence.requestedMergeMethod
}, defaultCheckGatePolicy) & {
	eligible: false
	decision: "HOLD"
	holdReasons: [
		"missing telemetry/redaction sign-off",
	]
}

_wrongTelemetryPkgRejects: evaluateMergeReadiness({
	targetCommit:         _sampleMergeEvidence.targetCommit
	baseCommit:           _sampleMergeEvidence.baseCommit
	expectedBaseRef:      _sampleMergeEvidence.expectedBaseRef
	workflow:             _sampleMergeEvidence.workflow
	graphqlCheckRuns:     _sampleMergeEvidence.graphqlCheckRuns
	cliChecks:            _sampleMergeEvidence.cliChecks
	branchProtection:     _sampleMergeEvidence.branchProtection
	requestedMergeMethod: _sampleMergeEvidence.requestedMergeMethod
	telemetry: {
		commitOID:          _sampleHeadCommit
		conversationId:     "conv-bw-001"
		promptDigest:       _sampleDigest
		surface:            "cli"
		contractPackage:    "contracts/ci"
		runId:              "run-bw-001"
		fresh:              true
		assignedChecksOnce: true
		redactionClean:     true
		contractSpan: {
			spanName: "agy.contract.validate contracts/ci"
			attributes: {
				"agy.surface":           "cli"
				"agy.contract.package":  "contracts/ci"
				"agy.contract.admitted": true
				"agy.conversation.id":   "conv-bw-001"
			}
		}
	}
}, defaultCheckGatePolicy) & {
	eligible: false
	decision: "REJECT"
}
