// contracts/basic_workflow/ci_checks/fragment.cue
// Stage 6 (PR merge gate): CI check runs, check suites, status contexts, `gh pr checks`,
// branch protection, and check/review/promotion merge readiness contracts.
// Schema boundary: cue.mod/gen/github_api/{rest,graphql,gh_cli} only (zero sibling imports).
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package ci_checks

import (
	"list"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/gh_cli"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/graphql"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/rest"
)

// ---------------------------------------------------------------------------
// Local Primitives & Policy Enums
// ---------------------------------------------------------------------------

#NonEmptyString: string & !=""

#CommitOID: string & =~"^[0-9a-f]{40}$" & !~"^0{40}$"

#BaseBranch: "main" | "integration/main"

#RestMergeMethod: "merge" | "squash" | "rebase"

#WorktreeBranch: string & =~"^(integration/main|integration/[a-z0-9][a-z0-9._/-]*|feat/[a-z0-9][a-z0-9._/-]*|fix/[a-z0-9][a-z0-9._/-]*|test/[a-z0-9][a-z0-9._/-]*)$"

#GateDecision: "ALLOW_MERGE" | "HOLD" | "REJECT"

#CheckGatePolicy: #{
	requiredContexts:             [...#NonEmptyString] & [_, ...]
	requireAllObservedChecksPass: *true | bool
	requireStrictUpToDate:        *true | bool
	requireBranchProtection:      *true | bool
	requireConversationResolved:  *true | bool
	requireLinearHistory:         *false | bool
	requireSignedCommits:         *false | bool
	requireAdminEnforced:         *true | bool
	minApprovingReviews:          int & >=1 | *1
	requireLastPushApproval:      *true | bool
	disallowDraft:                *true | bool
	requireNoChangesRequested:    *true | bool
	requireTelemetrySignOff:      *true | bool
	requireRedactionClean:        *true | bool
	allowedMergeMethods:          [...#RestMergeMethod] & [_, ...] | *["merge"]
	expectedChecksExitCode:       0
}

defaultCheckGatePolicy: #CheckGatePolicy & {
	requiredContexts:             ["cue-vet", "go-test", "weaver-check"]
	requireAllObservedChecksPass: true
	requireStrictUpToDate:        true
	requireBranchProtection:      true
	requireConversationResolved:  true
	requireLinearHistory:         false
	requireSignedCommits:         false
	requireAdminEnforced:         true
	minApprovingReviews:          1
	requireLastPushApproval:      true
	disallowDraft:                true
	requireNoChangesRequested:    true
	requireTelemetrySignOff:      true
	requireRedactionClean:        true
	allowedMergeMethods:          ["merge"]
	expectedChecksExitCode:       0
}

// ---------------------------------------------------------------------------
// Schema-Bound Check, Suite, Status & Branch Protection Records
// ---------------------------------------------------------------------------

#RestCheckRunRecord: rest.#SchemaMap."check-run" & {
	head_sha: #CommitOID
	name:     #NonEmptyString
}

#RestCheckSuiteRecord: rest.#SchemaMap."check-suite" & {
	head_sha: #CommitOID
}

#GraphQLCheckRunRecord: #{
	headSha: #CommitOID
	checkRun: graphql.#CheckRun & {
		name:   #NonEmptyString
		status: graphql.#CheckStatusState
	}
}

#GraphQLCheckSuiteRecord: #{
	headSha: #CommitOID
	checkSuite: graphql.#CheckSuite & {
		status: graphql.#CheckStatusState
	}
}

#GraphQLStatusContextRecord: #{
	headSha: #CommitOID
	statusContext: graphql.#StatusContext & {
		context: #NonEmptyString
		state:   graphql.#StatusState
	}
}

#StatusCheckRollup: graphql.#StatusCheckRollup

#CliPrChecksSnapshot: #{
	headSha:  #CommitOID
	exitCode: int & >=0
	checks:   gh_cli.#PrChecksOutput
}

#BranchProtectionSnapshot: #{
	branch:              #BaseBranch
	restProtection?:     rest.#SchemaMap."branch-protection"
	restRequiredChecks?: rest.#SchemaMap."status-check-policy"
	graphqlRule: graphql.#BranchProtectionRule & {
		pattern:                        #NonEmptyString
		requiresStatusChecks:           bool
		requiresStrictStatusChecks:     bool
		requiresApprovingReviews:       bool
		dismissesStaleReviews:          bool
		requiresConversationResolution: bool
		requiresLinearHistory:          bool
		requiresCommitSignatures:       bool
		isAdminEnforced:                bool
		requireLastPushApproval:        bool
	}
}

// ---------------------------------------------------------------------------
// Decoupled PR & Promotion Projections for Standalone Check Evaluation
// ---------------------------------------------------------------------------

#ReviewSummary: #{
	commitOid: #CommitOID
	state:     graphql.#PullRequestReviewState
}

#PromotionGateSummary: #{
	sourceBranch:              #WorktreeBranch & !="integration/main"
	integrationBranch:         "integration/main"
	integrationWorktreeLocked: true
	sourceWorktreePruned:      true
	targetBaseBranch:          "main"
	prHeadBranch:              "integration/main"
	prDraft:                   *true | bool
	mergeStrategy:             "no-ff"
	checksPassed:              true
}

#PRCheckTarget: #{
	state:            graphql.#PullRequestState
	draft:            bool
	headCommit:       #CommitOID
	baseCommit:       #CommitOID
	baseBranch:       #BaseBranch
	mergeable:        graphql.#MergeableState
	mergeStateStatus: graphql.#MergeStateStatus
	reviews:          *[] | [...#ReviewSummary]
}

#ChecksEvidence: #{
	targetCommit:            #CommitOID
	baseCommit:              #CommitOID
	expectedBaseRef:         #BaseBranch
	pullRequest:             #PRCheckTarget
	restCheckRuns:           *[] | [...#RestCheckRunRecord]
	restCheckSuites:         *[] | [...#RestCheckSuiteRecord]
	graphqlCheckRuns:        *[] | [...#GraphQLCheckRunRecord]
	graphqlCheckSuites:      *[] | [...#GraphQLCheckSuiteRecord]
	graphqlStatusContexts:   *[] | [...#GraphQLStatusContextRecord]
	graphqlRollup?:          graphql.#StatusCheckRollup
	cliChecks:               #CliPrChecksSnapshot
	branchProtection:        #BranchProtectionSnapshot
	requestedMergeMethod:    #RestMergeMethod
	promotionGate?:          #PromotionGateSummary
	unresolvedReviewThreads: *0 | int & >=0
	behindBase:              *false | bool
}

#MergeReadinessVerdict: #{
	eligible:                  bool
	decision:                  #GateDecision
	holdReasons:               [...string]
	rejectReasons:             [...string]
	reasons:                   [...string]
	missingRequiredContexts:   [...string]
	duplicateRequiredContexts: [...string]
}

#EvaluateChecksFn: func(ev: #ChecksEvidence, policy: #CheckGatePolicy) -> #MergeReadinessVerdict

evaluateChecks: #EvaluateChecksFn & (func(ev: #ChecksEvidence, policy: #CheckGatePolicy) -> #MergeReadinessVerdict: {
	let _pr = ev.pullRequest
	let _bp = ev.branchProtection
	let _rule = _bp.graphqlRule

	// 1. Commit SHA integrity across every check source
	let _shaRejects = [
		if ev.targetCommit != _pr.headCommit {
			"targetCommit does not match pullRequest.headCommit"
		},
		if ev.baseCommit != _pr.baseCommit {
			"baseCommit does not match pullRequest.baseCommit"
		},
		if ev.expectedBaseRef != _pr.baseBranch {
			"expectedBaseRef does not match pullRequest.baseBranch"
		},
		if ev.cliChecks.headSha != ev.targetCommit {
			"cliChecks.headSha does not match targetCommit"
		},
		for r in ev.restCheckRuns
		if r.head_sha != ev.targetCommit {
			"REST check-run '\(r.name)' head_sha does not match targetCommit"
		},
		for s in ev.restCheckSuites
		if s.head_sha != ev.targetCommit {
			"REST check-suite \(s.id) head_sha does not match targetCommit"
		},
		for r in ev.graphqlCheckRuns
		if r.headSha != ev.targetCommit || {
			try {
				_oid: r.checkRun.checkSuite?.commit?.oid?
				v:    _oid != _|_ && _oid != ev.targetCommit
			}
			v: *false | bool
		}.v {
			"GraphQL CheckRun '\(r.checkRun.name)' commit SHA does not match targetCommit"
		},
		for s in ev.graphqlCheckSuites
		if s.headSha != ev.targetCommit || {
			try {
				_oid: s.checkSuite.commit?.oid?
				v:    _oid != _|_ && _oid != ev.targetCommit
			}
			v: *false | bool
		}.v {
			"GraphQL CheckSuite commit SHA does not match targetCommit"
		},
		for c in ev.graphqlStatusContexts
		if c.headSha != ev.targetCommit || {
			try {
				_oid: c.statusContext.commit?.oid?
				v:    _oid != _|_ && _oid != ev.targetCommit
			}
			v: *false | bool
		}.v {
			"GraphQL StatusContext '\(c.statusContext.context)' commit SHA does not match targetCommit"
		},
		if {
			try {
				_oid: ev.graphqlRollup?.commit?.oid?
				v:    _oid != _|_ && _oid != ev.targetCommit
			}
			v: *false | bool
		}.v {
			"GraphQL StatusCheckRollup commit.oid does not match targetCommit"
		},
	]

	// 2. Pull request state, mergeability & promotion gate
	let _prRejects = [
		if _pr.state != "OPEN" {
			"pull request must be OPEN, got '\(_pr.state)'"
		},
		if _pr.mergeable == "CONFLICTING" {
			"pull request has merge conflicts (mergeable=CONFLICTING)"
		},
		if _pr.mergeStateStatus == "DIRTY" {
			"pull request mergeStateStatus is DIRTY"
		},
		if !list.Contains(policy.allowedMergeMethods, ev.requestedMergeMethod) {
			"merge method '\(ev.requestedMergeMethod)' is not allowed by policy"
		},
		if {
			try {
				_pg: ev.promotionGate?
				v: _pg != _|_ && ev.expectedBaseRef == "main" && (
					_pg.targetBaseBranch != "main" ||
						_pg.prHeadBranch != "integration/main" ||
						!_pg.integrationWorktreeLocked ||
						!_pg.sourceWorktreePruned ||
						!_pg.checksPassed)
			}
			v: *false | bool
		}.v {
			"promotionGate violates integration/main -> main policy"
		},
	]
	let _prHolds = [
		if policy.disallowDraft && _pr.draft {
			"pull request is still a draft"
		},
		if _pr.mergeable == "UNKNOWN" {
			"pull request mergeability is UNKNOWN"
		},
		if list.Contains(["BEHIND", "BLOCKED", "DRAFT", "UNKNOWN", "UNSTABLE"], _pr.mergeStateStatus) {
			"pull request mergeStateStatus is '\(_pr.mergeStateStatus)'"
		},
		if policy.requireStrictUpToDate && ev.behindBase {
			"pull request head is behind base branch"
		},
		if policy.requireConversationResolved && ev.unresolvedReviewThreads > 0 {
			"\(ev.unresolvedReviewThreads) unresolved review thread(s) remain"
		},
		if ev.expectedBaseRef == "main" && {
			try {
				_pg: ev.promotionGate?
				v:   _pg == _|_
			}
			v: *true | bool
		}.v {
			"promotion to 'main' requires an IntegrationPromotionGate"
		},
	]

	// 3. Reviews evaluated strictly against targetCommit
	let _currentApprovals = [
		for r in _pr.reviews
		if r.commitOid == ev.targetCommit && r.state == "APPROVED" {
			r
		},
	]
	let _changesRequested = [
		for r in _pr.reviews
		if r.commitOid == ev.targetCommit && r.state == "CHANGES_REQUESTED" {
			r
		},
	]
	let _reviewRejects = [
		if policy.requireNoChangesRequested && len(_changesRequested) > 0 {
			"pull request has unresolved CHANGES_REQUESTED review on targetCommit"
		},
	]
	let _reviewHolds = [
		if len(_currentApprovals) < policy.minApprovingReviews {
			"need \(policy.minApprovingReviews) current-commit APPROVED review(s), got \(len(_currentApprovals))"
		},
	]

	// 4. Observed checks across REST, GraphQL, StatusContext, Rollup & `gh pr checks`
	let _restRunHolds = [
		for r in ev.restCheckRuns
		if r.status != "completed" {
			"REST check-run '\(r.name)' is not completed (status=\(r.status))"
		},
		for r in ev.restCheckRuns
		if r.status == "completed" && (r.conclusion == null || r.conclusion == "stale") {
			"REST check-run '\(r.name)' has missing or stale conclusion"
		},
	]
	let _restRunRejects = [
		for r in ev.restCheckRuns
		if r.status == "completed" && r.conclusion != null && r.conclusion != "success" && r.conclusion != "stale" &&
			(policy.requireAllObservedChecksPass || list.Contains(policy.requiredContexts, r.name)) {
			"REST check-run '\(r.name)' failed or non-success (conclusion=\(r.conclusion))"
		},
	]

	let _restSuiteHolds = [
		for s in ev.restCheckSuites
		if s.status == null {
			"REST check-suite \(s.id) has missing status"
		},
		for s in ev.restCheckSuites
		if s.status != null && s.status != "completed" {
			"REST check-suite \(s.id) is not completed (status=\(s.status))"
		},
		for s in ev.restCheckSuites
		if s.status == "completed" && (s.conclusion == null || s.conclusion == "stale") {
			"REST check-suite \(s.id) has missing or stale conclusion"
		},
	]
	let _restSuiteRejects = [
		for s in ev.restCheckSuites
		if policy.requireAllObservedChecksPass && s.status == "completed" &&
			s.conclusion != null && s.conclusion != "success" && s.conclusion != "stale" {
			"REST check-suite \(s.id) failed or non-success (conclusion=\(s.conclusion))"
		},
	]

	let _gqlRunHolds = [
		for r in ev.graphqlCheckRuns
		if r.checkRun.status != "COMPLETED" {
			"GraphQL CheckRun '\(r.checkRun.name)' is not COMPLETED (status=\(r.checkRun.status))"
		},
		for r in ev.graphqlCheckRuns
		if r.checkRun.status == "COMPLETED" && {
			try {
				_c: r.checkRun.conclusion?
				v:  _c == _|_ || _c == null || _c == "STALE"
			}
			v: *true | bool
		}.v {
			"GraphQL CheckRun '\(r.checkRun.name)' has missing or STALE conclusion"
		},
	]
	let _gqlRunRejects = [
		for r in ev.graphqlCheckRuns
		let _req = {
			try {
				_f: r.checkRun.isRequired?
				v:  _f == true
			}
			v: *false | bool
		}.v || list.Contains(policy.requiredContexts, r.checkRun.name)
		if r.checkRun.status == "COMPLETED" && {
			try {
				_c: r.checkRun.conclusion?
				v:  _c != _|_ && _c != null && _c != "SUCCESS" && _c != "STALE"
			}
			v: *false | bool
		}.v && (policy.requireAllObservedChecksPass || _req) {
			"GraphQL CheckRun '\(r.checkRun.name)' failed or non-success"
		},
	]

	let _gqlSuiteHolds = [
		for s in ev.graphqlCheckSuites
		if s.checkSuite.status != "COMPLETED" {
			"GraphQL CheckSuite is not COMPLETED (status=\(s.checkSuite.status))"
		},
		for s in ev.graphqlCheckSuites
		if s.checkSuite.status == "COMPLETED" && {
			try {
				_c: s.checkSuite.conclusion?
				v:  _c == _|_ || _c == null || _c == "STALE"
			}
			v: *true | bool
		}.v {
			"GraphQL CheckSuite has missing or STALE conclusion"
		},
	]
	let _gqlSuiteRejects = [
		for s in ev.graphqlCheckSuites
		if policy.requireAllObservedChecksPass && s.checkSuite.status == "COMPLETED" && {
			try {
				_c: s.checkSuite.conclusion?
				v:  _c != _|_ && _c != null && _c != "SUCCESS" && _c != "STALE"
			}
			v: *false | bool
		}.v {
			"GraphQL CheckSuite failed or non-success"
		},
	]

	let _statusHolds = [
		for c in ev.graphqlStatusContexts
		if c.statusContext.state == "PENDING" || c.statusContext.state == "EXPECTED" {
			"GraphQL StatusContext '\(c.statusContext.context)' is \(c.statusContext.state)"
		},
	]
	let _statusRejects = [
		for c in ev.graphqlStatusContexts
		let _req = {
			try {
				_f: c.statusContext.isRequired?
				v:  _f == true
			}
			v: *false | bool
		}.v || list.Contains(policy.requiredContexts, c.statusContext.context)
		if (c.statusContext.state == "FAILURE" || c.statusContext.state == "ERROR") &&
			(policy.requireAllObservedChecksPass || _req) {
			"GraphQL StatusContext '\(c.statusContext.context)' is \(c.statusContext.state)"
		},
	]

	let _rollupHolds = [
		if {
			try {
				_st: ev.graphqlRollup?.state?
				v:   _st == "PENDING" || _st == "EXPECTED"
			}
			v: *false | bool
		}.v {
			"GraphQL StatusCheckRollup is pending"
		},
	]
	let _rollupRejects = [
		if {
			try {
				_st: ev.graphqlRollup?.state?
				v:   _st == "FAILURE" || _st == "ERROR"
			}
			v: *false | bool
		}.v {
			"GraphQL StatusCheckRollup failed"
		},
	]

	let _cliHolds = [
		if ev.cliChecks.exitCode == 8 {
			"gh pr checks exited with code 8 (pending)"
		},
		for c in ev.cliChecks.checks
		if {
			try {
				_b: c.bucket?
				v:  _b == _|_ || _b == "pending"
			}
			v: *true | bool
		}.v {
			"gh pr checks item has missing or pending bucket"
		},
	]
	let _cliRejects = [
		if ev.cliChecks.exitCode != policy.expectedChecksExitCode && ev.cliChecks.exitCode != 8 {
			"gh pr checks exited with unexpected code \(ev.cliChecks.exitCode)"
		},
		for c in ev.cliChecks.checks
		let _name = {
			try {
				_n: c.name?
				if _n != _|_ && _n != null && _n != "" {
					v: _n
				}
			}
			v: *"<unnamed>" | string
		}.v
		if {
			try {
				_b: c.bucket?
				v:  _b == "fail" || _b == "cancel" || (policy.requireAllObservedChecksPass && _b == "skipping")
			}
			v: *false | bool
		}.v {
			"gh pr checks item '\(_name)' is non-passing"
		},
	]

	// 5. Required check contexts: must be present & passing, and unique within each source
	let _bpContexts = {
		try {
			_rc: _rule.requiredStatusCheckContexts?
			v:   [for x in _rc if x != null && x != "" {x}]
		}
		v: *[] | [...string]
	}.v
	let _restBpContexts = {
		try {
			_rc: _bp.restRequiredChecks?.contexts?
			v:   [for x in _rc if x != "" {x}]
		}
		v: *[] | [...string]
	}.v
	let _allRequiredSet = {
		for x in list.Concat([policy.requiredContexts, _bpContexts, _restBpContexts]) {
			(x): true
		}
	}
	let _allRequiredContexts = [for k, _ in _allRequiredSet {k}]

	let _missingRequired = [
		for ctx in _allRequiredContexts
		let _restPass = len([for r in ev.restCheckRuns if r.name == ctx && r.status == "completed" && r.conclusion == "success" {r}])
		let _gqlPass = len([for r in ev.graphqlCheckRuns if r.checkRun.name == ctx && r.checkRun.status == "COMPLETED" && {
			try {
				_c: r.checkRun.conclusion?
				v:  _c == "SUCCESS"
			}
			v: *false | bool
		}.v {r}])
		let _scPass = len([for c in ev.graphqlStatusContexts if c.statusContext.context == ctx && c.statusContext.state == "SUCCESS" {c}])
		let _cliPass = len([for c in ev.cliChecks.checks if {
			try {
				v: c.name? == ctx && c.bucket? == "pass"
			}
			v: *false | bool
		}.v {c}])
		if _restPass == 0 && _gqlPass == 0 && _scPass == 0 && _cliPass == 0 {
			ctx
		},
	]
	let _duplicateRequired = [
		for ctx in _allRequiredContexts
		let _restCount = len([for r in ev.restCheckRuns if r.name == ctx {r}])
		let _gqlCount = len([for r in ev.graphqlCheckRuns if r.checkRun.name == ctx {r}])
		let _scCount = len([for c in ev.graphqlStatusContexts if c.statusContext.context == ctx {c}])
		let _cliCount = len([for c in ev.cliChecks.checks if {
			try {
				v: c.name? == ctx
			}
			v: *false | bool
		}.v {c}])
		if _restCount > 1 || _gqlCount > 1 || _scCount > 1 || _cliCount > 1 {
			ctx
		},
	]
	let _reqContextHolds = [
		for ctx in _missingRequired {
			"missing passing required check context '\(ctx)'"
		},
		for ctx in _duplicateRequired {
			"duplicate/conflicting entries for required check context '\(ctx)'"
		},
	]

	// 6. Branch protection gates
	let _bpRejects = [
		if _bp.branch != ev.expectedBaseRef {
			"branchProtection.branch '\(_bp.branch)' does not match expectedBaseRef '\(ev.expectedBaseRef)'"
		},
		if policy.requireBranchProtection && !_rule.requiresStatusChecks {
			"branch protection must require status checks"
		},
		if policy.requireBranchProtection && policy.requireStrictUpToDate && !_rule.requiresStrictStatusChecks {
			"branch protection must require strict up-to-date status checks"
		},
		if policy.requireBranchProtection && policy.minApprovingReviews > 0 && !_rule.requiresApprovingReviews {
			"branch protection must require approving reviews"
		},
		if policy.requireBranchProtection && policy.minApprovingReviews > 0 && {
			try {
				_n: _rule.requiredApprovingReviewCount?
				v:  _n == _|_ || _n == null || _n < policy.minApprovingReviews
			}
			v: *true | bool
		}.v {
			"branch protection requiredApprovingReviewCount is below policy.minApprovingReviews"
		},
		if policy.requireBranchProtection && policy.requireConversationResolved && !_rule.requiresConversationResolution {
			"branch protection must require conversation resolution"
		},
		if policy.requireBranchProtection && policy.requireLinearHistory && !_rule.requiresLinearHistory {
			"branch protection must require linear history"
		},
		if policy.requireBranchProtection && policy.requireSignedCommits && !_rule.requiresCommitSignatures {
			"branch protection must require commit signatures"
		},
		if policy.requireBranchProtection && policy.requireAdminEnforced && !_rule.isAdminEnforced {
			"branch protection must enforce rules for admins"
		},
		if policy.requireBranchProtection && policy.requireLastPushApproval && !_rule.requireLastPushApproval {
			"branch protection must require last push approval"
		},
		if policy.requireBranchProtection && {
			try {
				_rp: _bp.restProtection?
				v:   _rp != _|_ && _rp.enabled? == false
			}
			v: *false | bool
		}.v {
			"REST branch protection reports enabled=false"
		},
		if policy.requireBranchProtection && policy.requireAdminEnforced && {
			try {
				_rp: _bp.restProtection?
				v:   _rp != _|_ && _rp.enforce_admins?.enabled? == false
			}
			v: *false | bool
		}.v {
			"REST branch protection reports enforce_admins.enabled=false"
		},
		if policy.requireBranchProtection && policy.requireConversationResolved && {
			try {
				_rp: _bp.restProtection?
				v:   _rp != _|_ && _rp.required_conversation_resolution?.enabled? == false
			}
			v: *false | bool
		}.v {
			"REST branch protection reports required_conversation_resolution.enabled=false"
		},
		if policy.requireBranchProtection && policy.requireLinearHistory && {
			try {
				_rp: _bp.restProtection?
				v:   _rp != _|_ && _rp.required_linear_history?.enabled? == false
			}
			v: *false | bool
		}.v {
			"REST branch protection reports required_linear_history.enabled=false"
		},
		if policy.requireBranchProtection && policy.requireSignedCommits && {
			try {
				_rp: _bp.restProtection?
				v:   _rp != _|_ && _rp.required_signatures?.enabled? == false
			}
			v: *false | bool
		}.v {
			"REST branch protection reports required_signatures.enabled=false"
		},
		if policy.requireBranchProtection && policy.requireStrictUpToDate && {
			try {
				_rp: _bp.restProtection?
				v:   _rp != _|_ && _rp.required_status_checks?.strict? == false
			}
			v: *false | bool
		}.v {
			"REST branch protection reports required_status_checks.strict=false"
		},
	]

	let _rejects = list.Concat([
		_shaRejects,
		_prRejects,
		_reviewRejects,
		_restRunRejects,
		_restSuiteRejects,
		_gqlRunRejects,
		_gqlSuiteRejects,
		_statusRejects,
		_rollupRejects,
		_cliRejects,
		_bpRejects,
	])
	let _holds = list.Concat([
		_prHolds,
		_reviewHolds,
		_restRunHolds,
		_restSuiteHolds,
		_gqlRunHolds,
		_gqlSuiteHolds,
		_statusHolds,
		_rollupHolds,
		_cliHolds,
		_reqContextHolds,
	])
	let _allReasons = list.Concat([_rejects, _holds])

	rejectReasons:             _rejects
	holdReasons:               _holds
	reasons:                   _allReasons
	missingRequiredContexts:   _missingRequired
	duplicateRequiredContexts: _duplicateRequired
	eligible:                  len(_rejects) == 0 && len(_holds) == 0
	decision: {
		if len(_rejects) > 0 {"REJECT"}
		if len(_rejects) == 0 && len(_holds) > 0 {"HOLD"}
		if len(_rejects) == 0 && len(_holds) == 0 {"ALLOW_MERGE"}
	}
})

// ---------------------------------------------------------------------------
// Self-Checks Enforced During `cue vet -c ./...` (synthetic data)
// ---------------------------------------------------------------------------

_sampleBaseCommit: "1111111111111111111111111111111111111111"
_sampleHeadCommit: "2222222222222222222222222222222222222222"

_sampleChecksEvidence: {
	targetCommit:    _sampleHeadCommit
	baseCommit:      _sampleBaseCommit
	expectedBaseRef: "integration/main"
	pullRequest: {
		state:            "OPEN"
		draft:            false
		headCommit:       _sampleHeadCommit
		baseCommit:       _sampleBaseCommit
		baseBranch:       "integration/main"
		mergeable:        "MERGEABLE"
		mergeStateStatus: "CLEAN"
		reviews: [
			{commitOid: _sampleHeadCommit, state: "APPROVED"},
		]
	}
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
	graphqlStatusContexts: [
		{
			headSha: _sampleHeadCommit
			statusContext: {
				context: "policy-gate"
				state:   "SUCCESS"
				commit:  {oid: _sampleHeadCommit}
			}
		},
	]
	graphqlRollup: {
		state:  "SUCCESS"
		commit: {oid: _sampleHeadCommit}
	}
	cliChecks: {
		headSha:  _sampleHeadCommit
		exitCode: 0
		checks: [
			{name: "cue-vet", bucket: "pass", state: "SUCCESS"},
			{name: "go-test", bucket: "pass", state: "SUCCESS"},
			{name: "weaver-check", bucket: "pass", state: "SUCCESS"},
			{name: "policy-gate", bucket: "pass", state: "SUCCESS"},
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
	requestedMergeMethod:    "merge"
	unresolvedReviewThreads: 0
	behindBase:              false
}

_allowChecksPass: evaluateChecks(_sampleChecksEvidence, defaultCheckGatePolicy) & {
	eligible: true
	decision: "ALLOW_MERGE"
}

_pendingCliHolds: evaluateChecks({
	targetCommit:            _sampleChecksEvidence.targetCommit
	baseCommit:              _sampleChecksEvidence.baseCommit
	expectedBaseRef:         _sampleChecksEvidence.expectedBaseRef
	pullRequest:             _sampleChecksEvidence.pullRequest
	graphqlCheckRuns:        _sampleChecksEvidence.graphqlCheckRuns
	graphqlStatusContexts:   _sampleChecksEvidence.graphqlStatusContexts
	graphqlRollup:           _sampleChecksEvidence.graphqlRollup
	branchProtection:        _sampleChecksEvidence.branchProtection
	requestedMergeMethod:    _sampleChecksEvidence.requestedMergeMethod
	unresolvedReviewThreads: _sampleChecksEvidence.unresolvedReviewThreads
	behindBase:              _sampleChecksEvidence.behindBase
	cliChecks: {
		headSha:  _sampleHeadCommit
		exitCode: 8
		checks: [
			{name: "cue-vet", bucket: "pass", state: "SUCCESS"},
			{name: "go-test", bucket: "pending", state: "IN_PROGRESS"},
			{name: "weaver-check", bucket: "pass", state: "SUCCESS"},
		]
	}
}, defaultCheckGatePolicy) & {
	eligible: false
	decision: "HOLD"
}

_shaMismatchRejects: evaluateChecks({
	targetCommit:          _sampleChecksEvidence.targetCommit
	baseCommit:            _sampleChecksEvidence.baseCommit
	expectedBaseRef:       _sampleChecksEvidence.expectedBaseRef
	pullRequest:           _sampleChecksEvidence.pullRequest
	graphqlCheckRuns:      _sampleChecksEvidence.graphqlCheckRuns
	graphqlStatusContexts: _sampleChecksEvidence.graphqlStatusContexts
	graphqlRollup:         _sampleChecksEvidence.graphqlRollup
	branchProtection:      _sampleChecksEvidence.branchProtection
	requestedMergeMethod:  _sampleChecksEvidence.requestedMergeMethod
	cliChecks: {
		headSha:  "3333333333333333333333333333333333333333"
		exitCode: 0
		checks:   _sampleChecksEvidence.cliChecks.checks
	}
}, defaultCheckGatePolicy) & {
	eligible: false
	decision: "REJECT"
}

_failedCheckRejects: evaluateChecks({
	targetCommit:          _sampleChecksEvidence.targetCommit
	baseCommit:            _sampleChecksEvidence.baseCommit
	expectedBaseRef:       _sampleChecksEvidence.expectedBaseRef
	pullRequest:           _sampleChecksEvidence.pullRequest
	graphqlStatusContexts: _sampleChecksEvidence.graphqlStatusContexts
	graphqlRollup:         _sampleChecksEvidence.graphqlRollup
	cliChecks:             _sampleChecksEvidence.cliChecks
	branchProtection:      _sampleChecksEvidence.branchProtection
	requestedMergeMethod:  _sampleChecksEvidence.requestedMergeMethod
	graphqlCheckRuns: [
		{
			headSha: _sampleHeadCommit
			checkRun: {
				name:       "cue-vet"
				status:     "COMPLETED"
				conclusion: "FAILURE"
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
}, defaultCheckGatePolicy) & {
	eligible: false
	decision: "REJECT"
}

_missingWeaverCheckHolds: evaluateChecks({
	targetCommit:          _sampleChecksEvidence.targetCommit
	baseCommit:            _sampleChecksEvidence.baseCommit
	expectedBaseRef:       _sampleChecksEvidence.expectedBaseRef
	pullRequest:           _sampleChecksEvidence.pullRequest
	graphqlStatusContexts: _sampleChecksEvidence.graphqlStatusContexts
	graphqlRollup:         _sampleChecksEvidence.graphqlRollup
	branchProtection:      _sampleChecksEvidence.branchProtection
	requestedMergeMethod:  _sampleChecksEvidence.requestedMergeMethod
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
	]
	cliChecks: {
		headSha:  _sampleHeadCommit
		exitCode: 0
		checks: [
			{name: "cue-vet", bucket: "pass", state: "SUCCESS"},
			{name: "go-test", bucket: "pass", state: "SUCCESS"},
		]
	}
}, defaultCheckGatePolicy) & {
	eligible:                false
	decision:                "HOLD"
	missingRequiredContexts: ["weaver-check"]
}

_duplicateCheckHolds: evaluateChecks({
	targetCommit:          _sampleChecksEvidence.targetCommit
	baseCommit:            _sampleChecksEvidence.baseCommit
	expectedBaseRef:       _sampleChecksEvidence.expectedBaseRef
	pullRequest:           _sampleChecksEvidence.pullRequest
	graphqlCheckRuns:      _sampleChecksEvidence.graphqlCheckRuns
	graphqlStatusContexts: _sampleChecksEvidence.graphqlStatusContexts
	graphqlRollup:         _sampleChecksEvidence.graphqlRollup
	branchProtection:      _sampleChecksEvidence.branchProtection
	requestedMergeMethod:  _sampleChecksEvidence.requestedMergeMethod
	cliChecks: {
		headSha:  _sampleHeadCommit
		exitCode: 0
		checks: [
			{name: "cue-vet", bucket: "pass", state: "SUCCESS"},
			{name: "cue-vet", bucket: "pass", state: "SUCCESS"},
			{name: "go-test", bucket: "pass", state: "SUCCESS"},
			{name: "weaver-check", bucket: "pass", state: "SUCCESS"},
		]
	}
}, defaultCheckGatePolicy) & {
	eligible:                  false
	decision:                  "HOLD"
	duplicateRequiredContexts: ["cue-vet"]
}

_cliNamedFailRejects: evaluateChecks({
	targetCommit:          _sampleChecksEvidence.targetCommit
	baseCommit:            _sampleChecksEvidence.baseCommit
	expectedBaseRef:       _sampleChecksEvidence.expectedBaseRef
	pullRequest:           _sampleChecksEvidence.pullRequest
	graphqlCheckRuns:      _sampleChecksEvidence.graphqlCheckRuns
	graphqlStatusContexts: _sampleChecksEvidence.graphqlStatusContexts
	graphqlRollup:         _sampleChecksEvidence.graphqlRollup
	branchProtection:      _sampleChecksEvidence.branchProtection
	requestedMergeMethod:  _sampleChecksEvidence.requestedMergeMethod
	cliChecks: {
		headSha:  _sampleHeadCommit
		exitCode: 1
		checks: [
			{name: "cue-vet", bucket: "fail", state: "FAILURE"},
			{name: "go-test", bucket: "pass", state: "SUCCESS"},
			{name: "weaver-check", bucket: "pass", state: "SUCCESS"},
		]
	}
}, defaultCheckGatePolicy) & {
	eligible: false
	decision: "REJECT"
	rejectReasons: [
		"gh pr checks exited with unexpected code 1",
		"gh pr checks item 'cue-vet' is non-passing",
	]
}

_cliUnnamedFailRejects: evaluateChecks({
	targetCommit:          _sampleChecksEvidence.targetCommit
	baseCommit:            _sampleChecksEvidence.baseCommit
	expectedBaseRef:       _sampleChecksEvidence.expectedBaseRef
	pullRequest:           _sampleChecksEvidence.pullRequest
	graphqlCheckRuns:      _sampleChecksEvidence.graphqlCheckRuns
	graphqlStatusContexts: _sampleChecksEvidence.graphqlStatusContexts
	graphqlRollup:         _sampleChecksEvidence.graphqlRollup
	branchProtection:      _sampleChecksEvidence.branchProtection
	requestedMergeMethod:  _sampleChecksEvidence.requestedMergeMethod
	cliChecks: {
		headSha:  _sampleHeadCommit
		exitCode: 0
		checks: [
			{name: "cue-vet", bucket: "pass", state: "SUCCESS"},
			{name: "go-test", bucket: "pass", state: "SUCCESS"},
			{name: "weaver-check", bucket: "pass", state: "SUCCESS"},
			{bucket: "fail", state: "FAILURE"},
		]
	}
}, defaultCheckGatePolicy) & {
	eligible: false
	decision: "REJECT"
	rejectReasons: [
		"gh pr checks item '<unnamed>' is non-passing",
	]
}

_sampleRestRepo: {
	archive_url:       "https://api.github.com/repos/example-org/example-repo/{archive_format}{/ref}"
	assignees_url:     "https://api.github.com/repos/example-org/example-repo/assignees{/user}"
	blobs_url:         "https://api.github.com/repos/example-org/example-repo/git/blobs{/sha}"
	branches_url:      "https://api.github.com/repos/example-org/example-repo/branches{/branch}"
	collaborators_url: "https://api.github.com/repos/example-org/example-repo/collaborators{/collaborator}"
	comments_url:      "https://api.github.com/repos/example-org/example-repo/comments{/number}"
	commits_url:       "https://api.github.com/repos/example-org/example-repo/commits{/sha}"
	compare_url:       "https://api.github.com/repos/example-org/example-repo/compare/{base}...{head}"
	contents_url:      "https://api.github.com/repos/example-org/example-repo/contents/{+path}"
	contributors_url:  "https://api.github.com/repos/example-org/example-repo/contributors"
	deployments_url:   "https://api.github.com/repos/example-org/example-repo/deployments"
	description:       null
	downloads_url:     "https://api.github.com/repos/example-org/example-repo/downloads"
	events_url:        "https://api.github.com/repos/example-org/example-repo/events"
	fork:              false
	forks_url:         "https://api.github.com/repos/example-org/example-repo/forks"
	full_name:         "example-org/example-repo"
	git_commits_url:   "https://api.github.com/repos/example-org/example-repo/git/commits{/sha}"
	git_refs_url:      "https://api.github.com/repos/example-org/example-repo/git/refs{/sha}"
	git_tags_url:      "https://api.github.com/repos/example-org/example-repo/git/tags{/sha}"
	hooks_url:         "https://api.github.com/repos/example-org/example-repo/hooks"
	html_url:          "https://github.com/example-org/example-repo"
	id:                1
	issue_comment_url: "https://api.github.com/repos/example-org/example-repo/issues/comments{/number}"
	issue_events_url:  "https://api.github.com/repos/example-org/example-repo/issues/events{/number}"
	issues_url:        "https://api.github.com/repos/example-org/example-repo/issues{/number}"
	keys_url:          "https://api.github.com/repos/example-org/example-repo/keys{/key_id}"
	labels_url:        "https://api.github.com/repos/example-org/example-repo/labels{/name}"
	languages_url:     "https://api.github.com/repos/example-org/example-repo/languages"
	merges_url:        "https://api.github.com/repos/example-org/example-repo/merges"
	milestones_url:    "https://api.github.com/repos/example-org/example-repo/milestones{/number}"
	name:              "example-repo"
	node_id:           "R_synth_001"
	notifications_url: "https://api.github.com/repos/example-org/example-repo/notifications{?since,all,participating}"
	owner: {
		avatar_url:          "https://avatars.githubusercontent.com/u/1"
		events_url:          "https://api.github.com/users/example-org/events{/privacy}"
		followers_url:       "https://api.github.com/users/example-org/followers"
		following_url:       "https://api.github.com/users/example-org/following{/other_user}"
		gists_url:           "https://api.github.com/users/example-org/gists{/gist_id}"
		gravatar_id:         null
		html_url:            "https://github.com/example-org"
		id:                  1
		login:               "example-org"
		node_id:             "O_synth_001"
		organizations_url:   "https://api.github.com/users/example-org/orgs"
		received_events_url: "https://api.github.com/users/example-org/received_events"
		repos_url:           "https://api.github.com/users/example-org/repos"
		site_admin:          false
		starred_url:         "https://api.github.com/users/example-org/starred{/owner}{/repo}"
		subscriptions_url:   "https://api.github.com/users/example-org/subscriptions"
		type:                "Organization"
		url:                 "https://api.github.com/users/example-org"
	}
	private:          true
	pulls_url:        "https://api.github.com/repos/example-org/example-repo/pulls{/number}"
	releases_url:     "https://api.github.com/repos/example-org/example-repo/releases{/id}"
	stargazers_url:   "https://api.github.com/repos/example-org/example-repo/stargazers"
	statuses_url:     "https://api.github.com/repos/example-org/example-repo/statuses/{sha}"
	subscribers_url:  "https://api.github.com/repos/example-org/example-repo/subscribers"
	subscription_url: "https://api.github.com/repos/example-org/example-repo/subscription"
	tags_url:         "https://api.github.com/repos/example-org/example-repo/tags"
	teams_url:        "https://api.github.com/repos/example-org/example-repo/teams"
	trees_url:        "https://api.github.com/repos/example-org/example-repo/git/trees{/sha}"
	url:              "https://api.github.com/repos/example-org/example-repo"
}

_restRunNullConclusionHolds: evaluateChecks({
	targetCommit:          _sampleChecksEvidence.targetCommit
	baseCommit:            _sampleChecksEvidence.baseCommit
	expectedBaseRef:       _sampleChecksEvidence.expectedBaseRef
	pullRequest:           _sampleChecksEvidence.pullRequest
	graphqlCheckRuns:      _sampleChecksEvidence.graphqlCheckRuns
	graphqlStatusContexts: _sampleChecksEvidence.graphqlStatusContexts
	graphqlRollup:         _sampleChecksEvidence.graphqlRollup
	cliChecks:             _sampleChecksEvidence.cliChecks
	branchProtection:      _sampleChecksEvidence.branchProtection
	requestedMergeMethod:  _sampleChecksEvidence.requestedMergeMethod
	restCheckRuns: [
		{
			app:          null
			check_suite:  null
			completed_at: "2026-01-01T00:00:00Z"
			conclusion:   null
			details_url:  null
			external_id:  null
			head_sha:     _sampleHeadCommit
			html_url:     null
			id:           101
			name:         "rest-null-check"
			node_id:      "CR_synth_101"
			output: {
				annotations_count: 0
				annotations_url:   "https://api.github.com/repos/example-org/example-repo/check-runs/101/annotations"
				summary:           null
				text:              null
				title:             null
			}
			pull_requests: []
			started_at:    "2026-01-01T00:00:00Z"
			status:        "completed"
			url:           "https://api.github.com/repos/example-org/example-repo/check-runs/101"
		},
	]
}, defaultCheckGatePolicy) & {
	eligible: false
	decision: "HOLD"
	holdReasons: [
		"REST check-run 'rest-null-check' has missing or stale conclusion",
	]
	rejectReasons: []
}

_restSuiteNullConclusionHolds: evaluateChecks({
	targetCommit:          _sampleChecksEvidence.targetCommit
	baseCommit:            _sampleChecksEvidence.baseCommit
	expectedBaseRef:       _sampleChecksEvidence.expectedBaseRef
	pullRequest:           _sampleChecksEvidence.pullRequest
	graphqlCheckRuns:      _sampleChecksEvidence.graphqlCheckRuns
	graphqlStatusContexts: _sampleChecksEvidence.graphqlStatusContexts
	graphqlRollup:         _sampleChecksEvidence.graphqlRollup
	cliChecks:             _sampleChecksEvidence.cliChecks
	branchProtection:      _sampleChecksEvidence.branchProtection
	requestedMergeMethod:  _sampleChecksEvidence.requestedMergeMethod
	restCheckSuites: [
		{
			after:          null
			app:            null
			before:         null
			check_runs_url: "https://api.github.com/repos/example-org/example-repo/check-suites/201/check-runs"
			conclusion:     null
			created_at:     "2026-01-01T00:00:00Z"
			head_branch:    "feat/ci-contracts"
			head_commit: {
				author:    null
				committer: null
				id:        _sampleHeadCommit
				message:   "feat: ci contracts"
				timestamp: "2026-01-01T00:00:00Z"
				tree_id:   _sampleBaseCommit
			}
			head_sha:                _sampleHeadCommit
			id:                      201
			latest_check_runs_count: 1
			node_id:                 "CS_synth_201"
			pull_requests:           []
			repository:              _sampleRestRepo
			status:                  "completed"
			updated_at:              "2026-01-01T00:00:00Z"
			url:                     "https://api.github.com/repos/example-org/example-repo/check-suites/201"
		},
	]
}, defaultCheckGatePolicy) & {
	eligible: false
	decision: "HOLD"
	holdReasons: [
		"REST check-suite 201 has missing or stale conclusion",
	]
	rejectReasons: []
}
