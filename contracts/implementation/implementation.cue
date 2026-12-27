// contracts/implementation/implementation.cue
// Conversation -> worktree seed -> GitHub issue/sub-issue/discussion/comment/PR/review lifecycle contracts.
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package implementation

import (
	"list"
	"strings"
	"github.com/agy-admin/agy-admin-go/contracts/agy"
	"github.com/agy-admin/agy-admin-go/contracts/tree"
	"github.com/agy-admin/agy-admin-go/contracts/worktree"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/gh_cli"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/graphql"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/rest"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/otel_semconv"
)

// ---------------------------------------------------------------------------
// Core Lifecycle Primitives & Enums
// ---------------------------------------------------------------------------

#NonEmptyString: string & !=""

#SHA256Digest: string & =~"^[0-9a-f]{64}$"

#RepoSlug: string & =~"^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$"

#BaseBranch: "main" | "integration/main"

#RestMergeMethod: "merge" | "squash" | "rebase"

#ImplementationStage:
	"seeded" |
		"executing" |
		"tracked" |
		"pr_opened" |
		"in_review" |
		"approved" |
		"changes_requested" |
		"blocked" |
		"merged"

#ReviewVerdict: graphql.#PullRequestReviewState

#CommentTargetKind: "issue" | "pull_request" | "discussion"

#RunStatus: "success" | "error" | "cancelled" | "timeout"

// ---------------------------------------------------------------------------
// Conversation Execution & Seed Binding
// ---------------------------------------------------------------------------

#RunTranscript: #{
	conversationId: #NonEmptyString
	surface:        agy.#Surface
	promptDigest:   #SHA256Digest
	events:         [...agy.#AgyNDJSONEvent] & [_, ...]
	result: agy.#AgyHeadlessResult & {
		conversation_id: #NonEmptyString
		status:          #RunStatus
	}
}

#SeedExecutionBinding: #{
	execution:  #RunTranscript
	seed:       worktree.#SyntheticHeadSeed
	policy:     tree.#TreePolicy | *tree.defaultAgyTreePolicy
	headCommit: tree.#CommitOID
}

// ---------------------------------------------------------------------------
// GitHub Work-Item, Discussion & Comment Contracts
// ---------------------------------------------------------------------------

#IssueCreateRequest: rest.#SchemaMap."request-issues_create" & {
	title: string & !=""
}

#SubIssueAddRequest: rest.#SchemaMap."request-issues_add-sub-issue" & {
	sub_issue_id: int & >0
}

#IssueSnapshot: #{
	graphqlIssue: graphql.#Issue & {
		id:                        #NonEmptyString
		number:                    int & >0
		state:                     graphql.#IssueState
		title:                     #NonEmptyString
		subIssuesSummary?:         graphql.#SubIssuesSummary
		issueDependenciesSummary?: graphql.#IssueDependenciesSummary
	}
	restIssue?: rest.#issue & {
		number: int & >0
		state:  "open" | "closed"
		title:  #NonEmptyString
	}
	createRequest?:     #IssueCreateRequest
	subIssueRequest?:   #SubIssueAddRequest
	parentIssueNumber?: int & >0
	milestone?: graphql.#Milestone & {
		number: int & >0
		state:  graphql.#MilestoneState
		title:  #NonEmptyString
	}
	restMilestone?: rest.#milestone & {
		number: int & >0
		state:  "open" | "closed"
		title:  #NonEmptyString
	}
}

#DiscussionRecord: #{
	discussion: graphql.#Discussion & {
		id:     #NonEmptyString
		number: int & >0
		title:  #NonEmptyString
		closed: bool
		locked: bool
	}
	comments: *[] | [...graphql.#DiscussionComment & {
		id:        #NonEmptyString
		body:      #NonEmptyString
		createdAt: #NonEmptyString
	}]
}

#CommentRecord: #{
	targetKind:   #CommentTargetKind
	targetNumber: int & >0
	graphqlComment: graphql.#IssueComment & {
		id:        #NonEmptyString
		body:      #NonEmptyString
		createdAt: #NonEmptyString
	}
	restComment?: rest.#SchemaMap."issue-comment" & {
		body: #NonEmptyString
	}
	restCreateComment?: rest.#SchemaMap."request-issues_create-comment" & {
		body: #NonEmptyString
	}
	cliComment?: gh_cli.#Comment & {
		id:   #NonEmptyString
		body: #NonEmptyString
	}
}

// ---------------------------------------------------------------------------
// Pull Request & Review Lifecycle Contracts
// ---------------------------------------------------------------------------

#PullRequestCreateRequest: rest.#SchemaMap."request-pulls_create" & {
	base:  #BaseBranch
	head:  worktree.#WorktreeBranch
	title: #NonEmptyString
}

#PullRequestUpdateRequest: rest.#SchemaMap."request-pulls_update"

#PullRequestMergeRequest: rest.#SchemaMap."request-pulls_merge" & {
	sha:          tree.#CommitOID
	merge_method: #RestMergeMethod
}

#PullRequestMergeResult: rest.#SchemaMap."pull-request-merge-result" & {
	sha: tree.#CommitOID
}

#PullRequestReviewCreateRequest: rest.#SchemaMap."request-pulls_create-review" & {
	commit_id: tree.#CommitOID
	event:     "APPROVE" | "REQUEST_CHANGES" | "COMMENT"
}

#PullRequestReviewRecord: #{
	review: graphql.#PullRequestReview & {
		id:    #NonEmptyString
		state: #ReviewVerdict
		commit: {
			oid: tree.#CommitOID
		}
	}
	restReview?: rest.#SchemaMap."pull-request-review" & {
		state:     #ReviewVerdict
		commit_id: tree.#CommitOID
	}
	cliReview?: gh_cli.#Review & {
		id:    #NonEmptyString
		state: #ReviewVerdict
		commit: {
			oid: tree.#CommitOID
		}
	}
	createRequest?: #PullRequestReviewCreateRequest
}

#PullRequestLifecycle: #{
	repository: #RepoSlug
	number:     int & >0
	headBranch: worktree.#WorktreeBranch
	baseBranch: #BaseBranch
	headCommit: tree.#CommitOID
	baseCommit: tree.#CommitOID
	draft:      bool
	state:      graphql.#PullRequestState
	let _num = number
	let _headBranch = headBranch
	let _baseBranch = baseBranch
	let _headCommit = headCommit
	let _baseCommit = baseCommit
	let _draft = draft
	let _state = state
	graphqlPR: graphql.#PullRequest & {
		number:           _num
		title:            #NonEmptyString
		state:            _state
		headRefName:      _headBranch
		baseRefName:      _baseBranch
		headRefOid:       _headCommit
		baseRefOid:       _baseCommit
		isDraft:          _draft
		mergeable:        graphql.#MergeableState
		mergeStateStatus: graphql.#MergeStateStatus
	}
	cliView: gh_cli.#PrView & {
		number:      _num
		title:       #NonEmptyString
		state:       _state
		headRefName: _headBranch
		baseRefName: _baseBranch
		headRefOid:  _headCommit
		baseRefOid:  _baseCommit
		isDraft:     _draft
	}
	restPR?: rest.#SchemaMap."pull-request" & {
		number: int & >0
		title:  #NonEmptyString
		state:  "open" | "closed"
		head: {
			ref: worktree.#WorktreeBranch
			sha: tree.#CommitOID
		}
		base: {
			ref: #BaseBranch
			sha: tree.#CommitOID
		}
	}
	createRequest?:      #PullRequestCreateRequest
	updateRequest?:      #PullRequestUpdateRequest
	reviews:             *[] | [...#PullRequestReviewRecord]
	comments:            *[] | [...#CommentRecord]
	closingIssueNumbers: [...int & >0] & [_, ...]
	mergeRequest?:       #PullRequestMergeRequest
	mergeResult?:        #PullRequestMergeResult
}

// ---------------------------------------------------------------------------
// Telemetry Span & End-to-End Implementation Envelope
// ---------------------------------------------------------------------------

#ImplementationContractSpan: otel_semconv.#SpanSpec."agy.contract.validate" & {
	spanName: #NonEmptyString
	attributes: {
		"agy.surface":           agy.#Surface
		"agy.contract.package":  "contracts/implementation"
		"agy.contract.admitted": bool
		"agy.conversation.id":   #NonEmptyString
	}
	_valid: agy.#ValidateSpanExport(attributes, true)
	_valid: true
}

#ImplementationEnvelope: #{
	issue:          #IssueSnapshot
	subIssues:      *[] | [...#IssueSnapshot]
	discussions:    *[] | [...#DiscussionRecord]
	seedBinding:    #SeedExecutionBinding
	pullRequest:    #PullRequestLifecycle
	stage:          #ImplementationStage
	telemetrySpan?: #ImplementationContractSpan
}

#ImplementationVerdict: #{
	ok:         bool
	violations: [...string]
}

#ValidateImplementationFn: func(env: #ImplementationEnvelope) -> #ImplementationVerdict

validateImplementation: #ValidateImplementationFn & (func(env: #ImplementationEnvelope) -> #ImplementationVerdict: {
	let _exec = env.seedBinding.execution
	let _seed = env.seedBinding.seed
	let _pr = env.pullRequest
	let _seedRes = worktree.admitSeed(_seed, env.seedBinding.policy)

	let _convViolations = [
		if _exec.conversationId != _seed.conversation.conversationId {
			"execution.conversationId does not match seed.conversation.conversationId"
		},
		if _exec.surface != _seed.conversation.surface {
			"execution.surface does not match seed.conversation.surface"
		},
		if _exec.promptDigest != _seed.conversation.promptDigest {
			"execution.promptDigest does not match seed.conversation.promptDigest"
		},
		if _exec.result.conversation_id != _exec.conversationId {
			"execution.result.conversation_id does not match execution.conversationId"
		},
		if _exec.result.status != "success" {
			"execution.result.status must be 'success', got '\(_exec.result.status)'"
		},
		if {
			try {
				_e: _exec.result.error?
				v:  _e != _|_ && _e != ""
			}
			v: *false | bool
		}.v {
			"execution.result.error must be absent or empty on success"
		},
	]

	let _matchingResultEvents = [
		for ev in _exec.events
		if ev.event == "result" &&
			ev.result.conversation_id == _exec.conversationId &&
			ev.result.status == _exec.result.status {
			ev
		},
	]
	let _eventViolations = [
		if len(_matchingResultEvents) != 1 {
			"execution.events must contain exactly one matching 'result' event"
		},
	]

	let _normalizedRepo = strings.TrimSuffix(_seed.repository, ".git")
	let _prBindingViolations = [
		if !strings.HasSuffix(_normalizedRepo, "/"+_pr.repository) {
			"pullRequest.repository '\(_pr.repository)' does not match seed.repository"
		},
		if _pr.baseCommit != _seed.baseCommit {
			"pullRequest.baseCommit does not match seed.baseCommit"
		},
		if _pr.headCommit != env.seedBinding.headCommit {
			"pullRequest.headCommit does not match seedBinding.headCommit"
		},
		if _pr.headBranch != _seed.targetBranch {
			"pullRequest.headBranch does not match seed.targetBranch"
		},
		if _seed.targetRole == "integration" && (_pr.headBranch != "integration/main" || _pr.baseBranch != "main") {
			"integration PR must target 'main' from 'integration/main'"
		},
		if _seed.targetRole == "feature" && _pr.baseBranch != "integration/main" {
			"feature fragment PR must target 'integration/main'"
		},
	]

	let _issueViolations = [
		if !list.Contains(_pr.closingIssueNumbers, env.issue.graphqlIssue.number) {
			"pullRequest.closingIssueNumbers must include owning issue #\(env.issue.graphqlIssue.number)"
		},
		if {
			try {
				_ri: env.issue.restIssue?
				v:   _ri != _|_ && _ri.number != env.issue.graphqlIssue.number
			}
			v: *false | bool
		}.v {
			"issue.restIssue.number does not match issue.graphqlIssue.number"
		},
		if {
			try {
				_ri: env.issue.restIssue?
				v:   _ri != _|_ && strings.ToUpper(_ri.state) != env.issue.graphqlIssue.state
			}
			v: *false | bool
		}.v {
			"issue.restIssue.state does not match issue.graphqlIssue.state"
		},
		if {
			try {
				_dep: env.issue.graphqlIssue.issueDependenciesSummary?
				v:    _dep != _|_ && _dep.blockedBy > 0 && (env.stage == "approved" || env.stage == "merged")
			}
			v: *false | bool
		}.v {
			"blocked issue must not advance to stage '\(env.stage)'"
		},
		for sub in env.subIssues
		if {
			try {
				_p: sub.parentIssueNumber?
				v:  _p == _|_ || _p != env.issue.graphqlIssue.number
			}
			v: *true | bool
		}.v {
			"sub-issue #\(sub.graphqlIssue.number) must reference parentIssueNumber #\(env.issue.graphqlIssue.number)"
		},
	]

	let _expectedRestState = {
		if _pr.state == "OPEN" {"open"}
		if _pr.state != "OPEN" {"closed"}
	}
	let _restPRViolations = [
		if {
			try {
				_rp: _pr.restPR?
				v:   _rp != _|_ && _rp.number != _pr.number
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.number does not match pullRequest.number"
		},
		if {
			try {
				_rp: _pr.restPR?
				v:   _rp != _|_ && _rp.head.ref != _pr.headBranch
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.head.ref does not match pullRequest.headBranch"
		},
		if {
			try {
				_rp: _pr.restPR?
				v:   _rp != _|_ && _rp.head.sha != _pr.headCommit
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.head.sha does not match pullRequest.headCommit"
		},
		if {
			try {
				_rp: _pr.restPR?
				v:   _rp != _|_ && _rp.base.ref != _pr.baseBranch
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.base.ref does not match pullRequest.baseBranch"
		},
		if {
			try {
				_rp: _pr.restPR?
				v:   _rp != _|_ && _rp.base.sha != _pr.baseCommit
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.base.sha does not match pullRequest.baseCommit"
		},
		if {
			try {
				_rp: _pr.restPR?
				v:   _rp != _|_ && _rp.state != _expectedRestState
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.state does not match pullRequest.state"
		},
	]

	let _reqViolations = [
		if {
			try {
				_cr: _pr.createRequest?
				v:   _cr != _|_ && (_cr.head != _pr.headBranch || _cr.base != _pr.baseBranch)
			}
			v: *false | bool
		}.v {
			"pullRequest.createRequest head/base do not match pullRequest branches"
		},
		if {
			try {
				_mr: _pr.mergeRequest?
				v:   _mr != _|_ && _mr.sha != _pr.headCommit
			}
			v: *false | bool
		}.v {
			"pullRequest.mergeRequest.sha does not match pullRequest.headCommit"
		},
		if {
			try {
				_res: _pr.mergeResult?
				v:    _res != _|_ && _res.merged && _pr.state != "MERGED"
			}
			v: *false | bool
		}.v {
			"pullRequest.mergeResult.merged=true requires pullRequest.state='MERGED'"
		},
		if {
			try {
				_res: _pr.mergeResult?
				v:    _res != _|_ && _res.merged && _pr.mergeRequest == _|_
			}
			v: *false | bool
		}.v {
			"pullRequest.mergeResult.merged=true requires matching mergeRequest"
		},
	]

	let _reviewViolations = [
		for r in _pr.reviews
		if {
			try {
				_rr: r.restReview?
				v:   _rr != _|_ && (_rr.commit_id != r.review.commit.oid || _rr.state != r.review.state)
			}
			v: *false | bool
		}.v {
			"review '\(r.review.id)' restReview commit/state mismatch"
		},
		for r in _pr.reviews
		if {
			try {
				_cr: r.cliReview?
				v:   _cr != _|_ && (_cr.commit.oid != r.review.commit.oid || _cr.state != r.review.state)
			}
			v: *false | bool
		}.v {
			"review '\(r.review.id)' cliReview commit/state mismatch"
		},
		for r in _pr.reviews
		if {
			try {
				_req: r.createRequest?
				v:    _req != _|_ && _req.commit_id != r.review.commit.oid
			}
			v: *false | bool
		}.v {
			"review '\(r.review.id)' createRequest.commit_id mismatch"
		},
	]

	let _spanViolations = [
		if {
			try {
				_sp: env.telemetrySpan?
				v:   _sp != _|_ && _sp.attributes["agy.conversation.id"] != _exec.conversationId
			}
			v: *false | bool
		}.v {
			"telemetrySpan agy.conversation.id does not match execution.conversationId"
		},
		if {
			try {
				_sp: env.telemetrySpan?
				v:   _sp != _|_ && _sp.attributes["agy.surface"] != _exec.surface
			}
			v: *false | bool
		}.v {
			"telemetrySpan agy.surface does not match execution.surface"
		},
		if {
			try {
				_sp: env.telemetrySpan?
				v:   _sp != _|_ && !_sp.attributes["agy.contract.admitted"]
			}
			v: *false | bool
		}.v {
			"telemetrySpan agy.contract.admitted is false"
		},
	]

	let _all = list.Concat([
		_seedRes.violations,
		_convViolations,
		_eventViolations,
		_prBindingViolations,
		_issueViolations,
		_restPRViolations,
		_reqViolations,
		_reviewViolations,
		_spanViolations,
	])
	violations: _all
	ok:         len(_all) == 0
})

// ---------------------------------------------------------------------------
// Self-Checks Enforced During `cue vet -c ./contracts/...` (synthetic data)
// ---------------------------------------------------------------------------

_sampleDigest:     "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
_sampleBaseCommit: "1111111111111111111111111111111111111111"
_sampleHeadCommit: "2222222222222222222222222222222222222222"

_sampleResult: {
	conversation_id:  "conv-synth-001"
	status:           "success"
	response:         "implemented contracts"
	duration_seconds: 12.5
	num_turns:        3
	usage: {
		input_tokens:      100
		output_tokens:     50
		thinking_tokens:   10
		cache_read_tokens: 0
		total_tokens:      160
	}
}

_sampleEnvelope: {
	issue: {
		graphqlIssue: {
			id:     "I_synth_001"
			number: 42
			state:  "OPEN"
			title:  "Define domain contracts"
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
	}
	subIssues: [
		{
			parentIssueNumber: 42
			graphqlIssue: {
				id:     "I_synth_002"
				number: 43
				state:  "OPEN"
				title:  "Sub-issue task"
			}
		},
	]
	discussions: [
		{
			discussion: {
				id:     "D_synth_001"
				number: 7
				title:  "Design thread"
				closed: false
				locked: false
			}
		},
	]
	seedBinding: {
		execution: {
			conversationId: "conv-synth-001"
			surface:        "desktop"
			promptDigest:   _sampleDigest
			events: [
				{event: "init", init: {phase: "start"}},
				{event: "result", result: _sampleResult},
			]
			result: _sampleResult
		}
		seed: {
			seedId: "seed-feature-042"
			conversation: {
				conversationId: "conv-synth-001"
				surface:        "desktop"
				promptDigest:   _sampleDigest
			}
			repository:   "https://github.com/example-org/example-repo.git"
			baseRef:      "refs/heads/main"
			baseCommit:   _sampleBaseCommit
			targetRole:   "feature"
			targetBranch: "feat/domain-contracts"
			worktreePath: "/home/dev/src/worktrees/example-repo/feat-domain-contracts"
			locked:       false
			storage:      "memory"
			treeSnapshot: {
				repo:      "https://github.com/example-org/example-repo.git"
				ref:       "refs/heads/main"
				commitOID: _sampleBaseCommit
				entries: [
					{path: "contracts/implementation/implementation.cue", kind: "file", mode: "0644"},
				]
			}
		}
		policy:     tree.defaultAgyTreePolicy
		headCommit: _sampleHeadCommit
	}
	pullRequest: {
		repository: "example-org/example-repo"
		number:     101
		headBranch: "feat/domain-contracts"
		baseBranch: "integration/main"
		headCommit: _sampleHeadCommit
		baseCommit: _sampleBaseCommit
		draft:      true
		state:      "OPEN"
		graphqlPR: {
			number:           101
			title:            "feat: domain contracts"
			state:            "OPEN"
			headRefName:      "feat/domain-contracts"
			baseRefName:      "integration/main"
			headRefOid:       _sampleHeadCommit
			baseRefOid:       _sampleBaseCommit
			isDraft:          true
			mergeable:        "MERGEABLE"
			mergeStateStatus: "CLEAN"
		}
		cliView: {
			number:      101
			title:       "feat: domain contracts"
			state:       "OPEN"
			headRefName: "feat/domain-contracts"
			baseRefName: "integration/main"
			headRefOid:  _sampleHeadCommit
			baseRefOid:  _sampleBaseCommit
			isDraft:     true
		}
		createRequest: {
			base:  "integration/main"
			head:  "feat/domain-contracts"
			title: "feat: domain contracts"
			draft: true
		}
		reviews: [
			{
				review: {
					id:     "PRR_synth_001"
					state:  "APPROVED"
					commit: {oid: _sampleHeadCommit}
				}
				cliReview: {
					id:     "PRR_synth_001"
					state:  "APPROVED"
					commit: {oid: _sampleHeadCommit}
				}
			},
		]
		comments: [
			{
				targetKind:   "pull_request"
				targetNumber: 101
				graphqlComment: {
					id:        "IC_synth_001"
					body:      "Ready for review"
					createdAt: "2026-01-01T00:00:00Z"
				}
				restCreateComment: {body: "Ready for review"}
			},
		]
		closingIssueNumbers: [42]
	}
	stage: "in_review"
	telemetrySpan: {
		spanName: "agy.contract.validate contracts/implementation"
		attributes: {
			"agy.surface":           "desktop"
			"agy.contract.package":  "contracts/implementation"
			"agy.contract.admitted": true
			"agy.conversation.id":   "conv-synth-001"
		}
	}
}

_validImplementationCheck: validateImplementation(_sampleEnvelope) & {ok: true, violations: []}

_featureTargetingMainRejected: validateImplementation({
	issue:       _sampleEnvelope.issue
	subIssues:   _sampleEnvelope.subIssues
	discussions: _sampleEnvelope.discussions
	seedBinding: _sampleEnvelope.seedBinding
	pullRequest: {
		repository: _sampleEnvelope.pullRequest.repository
		number:     _sampleEnvelope.pullRequest.number
		headBranch: _sampleEnvelope.pullRequest.headBranch
		baseBranch: "main"
		headCommit: _sampleEnvelope.pullRequest.headCommit
		baseCommit: _sampleEnvelope.pullRequest.baseCommit
		draft:      _sampleEnvelope.pullRequest.draft
		state:      _sampleEnvelope.pullRequest.state
		graphqlPR: {
			number:           _sampleEnvelope.pullRequest.graphqlPR.number
			title:            _sampleEnvelope.pullRequest.graphqlPR.title
			state:            _sampleEnvelope.pullRequest.graphqlPR.state
			headRefName:      _sampleEnvelope.pullRequest.graphqlPR.headRefName
			baseRefName:      "main"
			headRefOid:       _sampleEnvelope.pullRequest.graphqlPR.headRefOid
			baseRefOid:       _sampleEnvelope.pullRequest.graphqlPR.baseRefOid
			isDraft:          _sampleEnvelope.pullRequest.graphqlPR.isDraft
			mergeable:        _sampleEnvelope.pullRequest.graphqlPR.mergeable
			mergeStateStatus: _sampleEnvelope.pullRequest.graphqlPR.mergeStateStatus
		}
		cliView: {
			number:      _sampleEnvelope.pullRequest.cliView.number
			title:       _sampleEnvelope.pullRequest.cliView.title
			state:       _sampleEnvelope.pullRequest.cliView.state
			headRefName: _sampleEnvelope.pullRequest.cliView.headRefName
			baseRefName: "main"
			headRefOid:  _sampleEnvelope.pullRequest.cliView.headRefOid
			baseRefOid:  _sampleEnvelope.pullRequest.cliView.baseRefOid
			isDraft:     _sampleEnvelope.pullRequest.cliView.isDraft
		}
		createRequest: {
			base:  "main"
			head:  _sampleEnvelope.pullRequest.createRequest.head
			title: _sampleEnvelope.pullRequest.createRequest.title
			draft: _sampleEnvelope.pullRequest.createRequest.draft
		}
		reviews:             _sampleEnvelope.pullRequest.reviews
		comments:            _sampleEnvelope.pullRequest.comments
		closingIssueNumbers: _sampleEnvelope.pullRequest.closingIssueNumbers
	}
	stage:         _sampleEnvelope.stage
	telemetrySpan: _sampleEnvelope.telemetrySpan
}) & {ok: false}

_missingClosingIssueRejected: validateImplementation({
	issue:       _sampleEnvelope.issue
	subIssues:   _sampleEnvelope.subIssues
	discussions: _sampleEnvelope.discussions
	seedBinding: _sampleEnvelope.seedBinding
	pullRequest: {
		repository:          _sampleEnvelope.pullRequest.repository
		number:              _sampleEnvelope.pullRequest.number
		headBranch:          _sampleEnvelope.pullRequest.headBranch
		baseBranch:          _sampleEnvelope.pullRequest.baseBranch
		headCommit:          _sampleEnvelope.pullRequest.headCommit
		baseCommit:          _sampleEnvelope.pullRequest.baseCommit
		draft:               _sampleEnvelope.pullRequest.draft
		state:               _sampleEnvelope.pullRequest.state
		graphqlPR:           _sampleEnvelope.pullRequest.graphqlPR
		cliView:             _sampleEnvelope.pullRequest.cliView
		createRequest:       _sampleEnvelope.pullRequest.createRequest
		reviews:             _sampleEnvelope.pullRequest.reviews
		comments:            _sampleEnvelope.pullRequest.comments
		closingIssueNumbers: [999]
	}
	stage:         _sampleEnvelope.stage
	telemetrySpan: _sampleEnvelope.telemetrySpan
}) & {ok: false}

_blockedIssueApprovedRejected: validateImplementation({
	issue: {
		graphqlIssue: {
			id:     "I_synth_blocked"
			number: 42
			state:  "OPEN"
			title:  "Blocked issue"
			issueDependenciesSummary: {
				blockedBy:      1
				blocking:       0
				totalBlockedBy: 1
				totalBlocking:  0
			}
		}
	}
	subIssues:     _sampleEnvelope.subIssues
	discussions:   _sampleEnvelope.discussions
	seedBinding:   _sampleEnvelope.seedBinding
	pullRequest:   _sampleEnvelope.pullRequest
	stage:         "approved"
	telemetrySpan: _sampleEnvelope.telemetrySpan
}) & {ok: false}
