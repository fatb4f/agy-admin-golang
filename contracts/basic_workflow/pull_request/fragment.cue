// contracts/basic_workflow/pull_request/fragment.cue
// Pull request, review, and comment lifecycle contracts bound to GitHub GraphQL, REST, gh CLI, and go-gh API schemas.
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package pull_request

import (
	"list"
	"strings"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/gh_cli"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/graphql"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/rest"
	"github.com/cli/go-gh/v2/pkg/api"
)

// ---------------------------------------------------------------------------
// Local Primitives & Enums
// ---------------------------------------------------------------------------

#NonEmptyString: string & !=""

#CommitOID: string & =~"^[0-9a-f]{40}$" & !~"^0{40}$"

#RepoSlug: string & =~"^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$"

#BaseBranch: "main" | "integration/main"

#RestMergeMethod: "merge" | "squash" | "rebase"

#WorktreeRole: "integration" | "feature" | "test" | "seed"

_worktreeBranchPattern: "^(integration/main|integration/[a-z0-9][a-z0-9._/-]*|feat/[a-z0-9][a-z0-9._/-]*|fix/[a-z0-9][a-z0-9._/-]*|test/[a-z0-9][a-z0-9._/-]*)$"

#WorktreeBranch: string & =~_worktreeBranchPattern

#ReviewVerdict: graphql.#PullRequestReviewState

#CommentTargetKind: "issue" | "pull_request" | "discussion"

// ---------------------------------------------------------------------------
// Comment, Pull Request & Review Lifecycle Contracts
// ---------------------------------------------------------------------------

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

#PullRequestCreateRequest: rest.#SchemaMap."request-pulls_create" & {
	base:  #BaseBranch
	head:  #WorktreeBranch
	title: #NonEmptyString
}

#PullRequestUpdateRequest: rest.#SchemaMap."request-pulls_update"

#PullRequestMergeRequest: rest.#SchemaMap."request-pulls_merge" & {
	sha:          #CommitOID
	merge_method: #RestMergeMethod
}

#PullRequestMergeResult: rest.#SchemaMap."pull-request-merge-result" & {
	sha: #CommitOID
}

#PullRequestReviewCreateRequest: rest.#SchemaMap."request-pulls_create-review" & {
	commit_id: #CommitOID
	event:     "APPROVE" | "REQUEST_CHANGES" | "COMMENT"
}

#PullRequestReviewRecord: #{
	review: graphql.#PullRequestReview & {
		id:    #NonEmptyString
		state: #ReviewVerdict
		commit: {
			oid: #CommitOID
		}
	}
	restReview?: rest.#SchemaMap."pull-request-review" & {
		state:     #ReviewVerdict
		commit_id: #CommitOID
	}
	cliReview?: gh_cli.#Review & {
		id:    #NonEmptyString
		state: #ReviewVerdict
		commit: {
			oid: #CommitOID
		}
	}
	createRequest?: #PullRequestReviewCreateRequest
}

#PullRequestLifecycle: #{
	repository: #RepoSlug
	number:     int & >0
	headBranch: #WorktreeBranch
	baseBranch: #BaseBranch
	headCommit: #CommitOID
	baseCommit: #CommitOID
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
			ref: #WorktreeBranch
			sha: #CommitOID
		}
		base: {
			ref: #BaseBranch
			sha: #CommitOID
		}
	}
	createRequest?:      #PullRequestCreateRequest
	updateRequest?:      #PullRequestUpdateRequest
	reviews:             *[] | [...#PullRequestReviewRecord]
	comments:            *[] | [...#CommentRecord]
	closingIssueNumbers: [...int & >0] & [_, ...]
	mergeRequest?:       #PullRequestMergeRequest
	mergeResult?:        #PullRequestMergeResult
	cliError?:           api.#HTTPError | api.#GraphQLError
}

#PullRequestBindingContext: #{
	repositoryURL:     string & !=""
	targetRole:        #WorktreeRole
	baseCommit:        #CommitOID
	headCommit:        #CommitOID
	headBranch:        #WorktreeBranch
	parentIssueNumber: int & >0
	subIssueNumber?:   int & >0
}

#PullRequestVerdict: #{
	ok:         bool
	violations: [...string]
}

#ValidatePullRequestFn: func(pr: #PullRequestLifecycle, binding: #PullRequestBindingContext) -> #PullRequestVerdict

validatePullRequest: #ValidatePullRequestFn & (func(pr: #PullRequestLifecycle, binding: #PullRequestBindingContext) -> #PullRequestVerdict: {
	let _normalizedRepo = strings.TrimSuffix(binding.repositoryURL, ".git")
	let _isWorkerRole = binding.targetRole == "feature" || binding.targetRole == "test"
	let _hasSubIssue = {
		try {
			_s: binding.subIssueNumber?
			v:  _s != _|_
		}
		v: *false | bool
	}.v
	let _bindingViolations = [
		if !strings.HasSuffix(_normalizedRepo, "/"+pr.repository) {
			"pullRequest.repository '\(pr.repository)' does not match binding.repositoryURL"
		},
		if pr.baseCommit != binding.baseCommit {
			"pullRequest.baseCommit does not match binding.baseCommit"
		},
		if pr.headCommit != binding.headCommit {
			"pullRequest.headCommit does not match binding.headCommit"
		},
		if pr.headBranch != binding.headBranch {
			"pullRequest.headBranch does not match binding.headBranch"
		},
		if binding.targetRole == "integration" && (pr.headBranch != "integration/main" || pr.baseBranch != "main") {
			"integration PR must target 'main' from 'integration/main'"
		},
		if _isWorkerRole && pr.baseBranch != "integration/main" {
			"worker PR (role '\(binding.targetRole)') must target 'integration/main'"
		},
		if binding.targetRole == "integration" && !list.Contains(pr.closingIssueNumbers, binding.parentIssueNumber) {
			"integration PR closingIssueNumbers must include parent issue #\(binding.parentIssueNumber)"
		},
		if binding.targetRole == "seed" && !list.Contains(pr.closingIssueNumbers, binding.parentIssueNumber) {
			"pullRequest.closingIssueNumbers must include owning issue #\(binding.parentIssueNumber)"
		},
		if _isWorkerRole && !_hasSubIssue {
			"worker PR (role '\(binding.targetRole)') must bind a milestone sub-issue number"
		},
		if _isWorkerRole && _hasSubIssue && !list.Contains(pr.closingIssueNumbers, binding.subIssueNumber) {
			"worker PR closingIssueNumbers must include milestone sub-issue #\(binding.subIssueNumber)"
		},
		if _isWorkerRole && list.Contains(pr.closingIssueNumbers, binding.parentIssueNumber) {
			"worker PR must not close parent issue #\(binding.parentIssueNumber) directly; parent issue is represented by integration/main"
		},
	]

	let _expectedRestState = {
		if pr.state == "OPEN" {"open"}
		if pr.state != "OPEN" {"closed"}
	}
	let _restPRViolations = [
		if {
			try {
				_rp: pr.restPR?
				v:   _rp != _|_ && _rp.number != pr.number
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.number does not match pullRequest.number"
		},
		if {
			try {
				_rp: pr.restPR?
				v:   _rp != _|_ && _rp.head.ref != pr.headBranch
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.head.ref does not match pullRequest.headBranch"
		},
		if {
			try {
				_rp: pr.restPR?
				v:   _rp != _|_ && _rp.head.sha != pr.headCommit
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.head.sha does not match pullRequest.headCommit"
		},
		if {
			try {
				_rp: pr.restPR?
				v:   _rp != _|_ && _rp.base.ref != pr.baseBranch
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.base.ref does not match pullRequest.baseBranch"
		},
		if {
			try {
				_rp: pr.restPR?
				v:   _rp != _|_ && _rp.base.sha != pr.baseCommit
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.base.sha does not match pullRequest.baseCommit"
		},
		if {
			try {
				_rp: pr.restPR?
				v:   _rp != _|_ && _rp.state != _expectedRestState
			}
			v: *false | bool
		}.v {
			"pullRequest.restPR.state does not match pullRequest.state"
		},
	]

	let _hasMergeRequest = {
		try {
			_mr: pr.mergeRequest?
			v:   true
		}
		v: *false | bool
	}.v

	let _reqViolations = [
		if {
			try {
				_cr: pr.createRequest?
				v:   _cr != _|_ && (_cr.head != pr.headBranch || _cr.base != pr.baseBranch)
			}
			v: *false | bool
		}.v {
			"pullRequest.createRequest head/base do not match pullRequest branches"
		},
		if {
			try {
				_mr: pr.mergeRequest?
				v:   _mr != _|_ && _mr.sha != pr.headCommit
			}
			v: *false | bool
		}.v {
			"pullRequest.mergeRequest.sha does not match pullRequest.headCommit"
		},
		if {
			try {
				_res: pr.mergeResult?
				v:    _res != _|_ && _res.merged && pr.state != "MERGED"
			}
			v: *false | bool
		}.v {
			"pullRequest.mergeResult.merged=true requires pullRequest.state='MERGED'"
		},
		if {
			try {
				_res: pr.mergeResult?
				v:    _res != _|_ && _res.merged && !_hasMergeRequest
			}
			v: *false | bool
		}.v {
			"pullRequest.mergeResult.merged=true requires matching mergeRequest"
		},
	]

	let _reviewViolations = [
		for r in pr.reviews
		if {
			try {
				_rr: r.restReview?
				v:   _rr != _|_ && (_rr.commit_id != r.review.commit.oid || _rr.state != r.review.state)
			}
			v: *false | bool
		}.v {
			"review '\(r.review.id)' restReview commit/state mismatch"
		},
		for r in pr.reviews
		if {
			try {
				_cr: r.cliReview?
				v:   _cr != _|_ && (_cr.commit.oid != r.review.commit.oid || _cr.state != r.review.state)
			}
			v: *false | bool
		}.v {
			"review '\(r.review.id)' cliReview commit/state mismatch"
		},
		for r in pr.reviews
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

	let _hasCLIError = {
		try {
			_err: pr.cliError?
			v:    true
		}
		v: *false | bool
	}.v

	let _cliErrorViolations = [
		if _hasCLIError {
			"pullRequest.cliError must be absent on valid pull request lifecycle"
		},
	]

	let _all = list.Concat([
		_bindingViolations,
		_restPRViolations,
		_reqViolations,
		_reviewViolations,
		_cliErrorViolations,
	])
	violations: _all
	ok:         len(_all) == 0
})

// ---------------------------------------------------------------------------
// Self-Checks Enforced During `cue vet -c ./...` (synthetic data)
// ---------------------------------------------------------------------------

_sampleBaseCommit:  "1111111111111111111111111111111111111111"
_sampleHeadCommit:  "2222222222222222222222222222222222222222"
_sampleOtherCommit: "3333333333333333333333333333333333333333"
_sampleMergeCommit: "4444444444444444444444444444444444444444"

_sampleFeatureBinding: {
	repositoryURL:     "https://github.com/example-org/example-repo.git"
	targetRole:        "feature"
	baseCommit:        _sampleBaseCommit
	headCommit:        _sampleHeadCommit
	headBranch:        "feat/domain-contracts"
	parentIssueNumber: 42
	subIssueNumber:    43
}

_sampleIntegrationBinding: {
	repositoryURL:     "https://github.com/example-org/example-repo.git"
	targetRole:        "integration"
	baseCommit:        _sampleBaseCommit
	headCommit:        _sampleHeadCommit
	headBranch:        "integration/main"
	parentIssueNumber: 42
}

_sampleFeaturePR: {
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
	closingIssueNumbers: [43]
}

_validPRCheck: validatePullRequest(_sampleFeaturePR, _sampleFeatureBinding) & {ok: true, violations: []}

_validMergedIntegrationPRCheck: validatePullRequest({
	repository: "example-org/example-repo"
	number:     102
	headBranch: "integration/main"
	baseBranch: "main"
	headCommit: _sampleHeadCommit
	baseCommit: _sampleBaseCommit
	draft:      false
	state:      "MERGED"
	graphqlPR: {
		number:           102
		title:            "feat: promote integration/main"
		state:            "MERGED"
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
		title:       "feat: promote integration/main"
		state:       "MERGED"
		headRefName: "integration/main"
		baseRefName: "main"
		headRefOid:  _sampleHeadCommit
		baseRefOid:  _sampleBaseCommit
		isDraft:     false
	}
	createRequest: {
		base:  "main"
		head:  "integration/main"
		title: "feat: promote integration/main"
		draft: false
	}
	reviews:             _sampleFeaturePR.reviews
	comments:            _sampleFeaturePR.comments
	closingIssueNumbers: [42]
	mergeRequest: {
		sha:          _sampleHeadCommit
		merge_method: "merge"
	}
	mergeResult: {
		merged:  true
		message: "Pull Request successfully merged"
		sha:     _sampleMergeCommit
	}
}, _sampleIntegrationBinding) & {ok: true, violations: []}

_featureTargetingMainRejected: validatePullRequest({
	repository: _sampleFeaturePR.repository
	number:     _sampleFeaturePR.number
	headBranch: _sampleFeaturePR.headBranch
	baseBranch: "main"
	headCommit: _sampleFeaturePR.headCommit
	baseCommit: _sampleFeaturePR.baseCommit
	draft:      _sampleFeaturePR.draft
	state:      _sampleFeaturePR.state
	graphqlPR: {
		number:           _sampleFeaturePR.graphqlPR.number
		title:            _sampleFeaturePR.graphqlPR.title
		state:            _sampleFeaturePR.graphqlPR.state
		headRefName:      _sampleFeaturePR.graphqlPR.headRefName
		baseRefName:      "main"
		headRefOid:       _sampleFeaturePR.graphqlPR.headRefOid
		baseRefOid:       _sampleFeaturePR.graphqlPR.baseRefOid
		isDraft:          _sampleFeaturePR.graphqlPR.isDraft
		mergeable:        _sampleFeaturePR.graphqlPR.mergeable
		mergeStateStatus: _sampleFeaturePR.graphqlPR.mergeStateStatus
	}
	cliView: {
		number:      _sampleFeaturePR.cliView.number
		title:       _sampleFeaturePR.cliView.title
		state:       _sampleFeaturePR.cliView.state
		headRefName: _sampleFeaturePR.cliView.headRefName
		baseRefName: "main"
		headRefOid:  _sampleFeaturePR.cliView.headRefOid
		baseRefOid:  _sampleFeaturePR.cliView.baseRefOid
		isDraft:     _sampleFeaturePR.cliView.isDraft
	}
	createRequest: {
		base:  "main"
		head:  _sampleFeaturePR.createRequest.head
		title: _sampleFeaturePR.createRequest.title
		draft: _sampleFeaturePR.createRequest.draft
	}
	reviews:             _sampleFeaturePR.reviews
	comments:            _sampleFeaturePR.comments
	closingIssueNumbers: _sampleFeaturePR.closingIssueNumbers
}, _sampleFeatureBinding) & {
	ok: false
	violations: [
		"worker PR (role 'feature') must target 'integration/main'",
	]
}

_integrationNotTargetingMainRejected: validatePullRequest({
	repository: "example-org/example-repo"
	number:     103
	headBranch: "integration/main"
	baseBranch: "integration/main"
	headCommit: _sampleHeadCommit
	baseCommit: _sampleBaseCommit
	draft:      true
	state:      "OPEN"
	graphqlPR: {
		number:           103
		title:            "feat: bad integration target"
		state:            "OPEN"
		headRefName:      "integration/main"
		baseRefName:      "integration/main"
		headRefOid:       _sampleHeadCommit
		baseRefOid:       _sampleBaseCommit
		isDraft:          true
		mergeable:        "MERGEABLE"
		mergeStateStatus: "CLEAN"
	}
	cliView: {
		number:      103
		title:       "feat: bad integration target"
		state:       "OPEN"
		headRefName: "integration/main"
		baseRefName: "integration/main"
		headRefOid:  _sampleHeadCommit
		baseRefOid:  _sampleBaseCommit
		isDraft:     true
	}
	reviews:             []
	comments:            []
	closingIssueNumbers: [42]
}, _sampleIntegrationBinding) & {
	ok: false
	violations: [
		"integration PR must target 'main' from 'integration/main'",
	]
}

_missingClosingIssueRejected: validatePullRequest({
	repository:          _sampleFeaturePR.repository
	number:              _sampleFeaturePR.number
	headBranch:          _sampleFeaturePR.headBranch
	baseBranch:          _sampleFeaturePR.baseBranch
	headCommit:          _sampleFeaturePR.headCommit
	baseCommit:          _sampleFeaturePR.baseCommit
	draft:               _sampleFeaturePR.draft
	state:               _sampleFeaturePR.state
	graphqlPR:           _sampleFeaturePR.graphqlPR
	cliView:             _sampleFeaturePR.cliView
	createRequest:       _sampleFeaturePR.createRequest
	reviews:             _sampleFeaturePR.reviews
	comments:            _sampleFeaturePR.comments
	closingIssueNumbers: [999]
}, _sampleFeatureBinding) & {
	ok: false
	violations: [
		"worker PR closingIssueNumbers must include milestone sub-issue #43",
	]
}

_workerClosingParentIssueRejected: validatePullRequest({
	repository:          _sampleFeaturePR.repository
	number:              _sampleFeaturePR.number
	headBranch:          _sampleFeaturePR.headBranch
	baseBranch:          _sampleFeaturePR.baseBranch
	headCommit:          _sampleFeaturePR.headCommit
	baseCommit:          _sampleFeaturePR.baseCommit
	draft:               _sampleFeaturePR.draft
	state:               _sampleFeaturePR.state
	graphqlPR:           _sampleFeaturePR.graphqlPR
	cliView:             _sampleFeaturePR.cliView
	createRequest:       _sampleFeaturePR.createRequest
	reviews:             _sampleFeaturePR.reviews
	comments:            _sampleFeaturePR.comments
	closingIssueNumbers: [42, 43]
}, _sampleFeatureBinding) & {
	ok: false
	violations: [
		"worker PR must not close parent issue #42 directly; parent issue is represented by integration/main",
	]
}

_mergedWithoutMergeRequestRejected: validatePullRequest({
	repository: "example-org/example-repo"
	number:     104
	headBranch: "integration/main"
	baseBranch: "main"
	headCommit: _sampleHeadCommit
	baseCommit: _sampleBaseCommit
	draft:      false
	state:      "MERGED"
	graphqlPR: {
		number:           104
		title:            "feat: merged without mergeRequest"
		state:            "MERGED"
		headRefName:      "integration/main"
		baseRefName:      "main"
		headRefOid:       _sampleHeadCommit
		baseRefOid:       _sampleBaseCommit
		isDraft:          false
		mergeable:        "MERGEABLE"
		mergeStateStatus: "CLEAN"
	}
	cliView: {
		number:      104
		title:       "feat: merged without mergeRequest"
		state:       "MERGED"
		headRefName: "integration/main"
		baseRefName: "main"
		headRefOid:  _sampleHeadCommit
		baseRefOid:  _sampleBaseCommit
		isDraft:     false
	}
	reviews:             _sampleFeaturePR.reviews
	comments:            []
	closingIssueNumbers: [42]
	mergeResult: {
		merged:  true
		message: "Pull Request successfully merged"
		sha:     _sampleMergeCommit
	}
}, _sampleIntegrationBinding) & {
	ok: false
	violations: [
		"pullRequest.mergeResult.merged=true requires matching mergeRequest",
	]
}

_mergedStateMismatchRejected: validatePullRequest({
	repository:          _sampleFeaturePR.repository
	number:              _sampleFeaturePR.number
	headBranch:          _sampleFeaturePR.headBranch
	baseBranch:          _sampleFeaturePR.baseBranch
	headCommit:          _sampleFeaturePR.headCommit
	baseCommit:          _sampleFeaturePR.baseCommit
	draft:               _sampleFeaturePR.draft
	state:               _sampleFeaturePR.state
	graphqlPR:           _sampleFeaturePR.graphqlPR
	cliView:             _sampleFeaturePR.cliView
	createRequest:       _sampleFeaturePR.createRequest
	reviews:             _sampleFeaturePR.reviews
	comments:            _sampleFeaturePR.comments
	closingIssueNumbers: _sampleFeaturePR.closingIssueNumbers
	mergeRequest: {
		sha:          _sampleHeadCommit
		merge_method: "squash"
	}
	mergeResult: {
		merged:  true
		message: "Pull Request successfully merged"
		sha:     _sampleMergeCommit
	}
}, _sampleFeatureBinding) & {
	ok: false
	violations: [
		"pullRequest.mergeResult.merged=true requires pullRequest.state='MERGED'",
	]
}

_reviewCommitStateMismatchRejected: validatePullRequest({
	repository:    _sampleFeaturePR.repository
	number:        _sampleFeaturePR.number
	headBranch:    _sampleFeaturePR.headBranch
	baseBranch:    _sampleFeaturePR.baseBranch
	headCommit:    _sampleFeaturePR.headCommit
	baseCommit:    _sampleFeaturePR.baseCommit
	draft:         _sampleFeaturePR.draft
	state:         _sampleFeaturePR.state
	graphqlPR:     _sampleFeaturePR.graphqlPR
	cliView:       _sampleFeaturePR.cliView
	createRequest: _sampleFeaturePR.createRequest
	reviews: [
		{
			review: {
				id:     "PRR_synth_mismatch"
				state:  "APPROVED"
				commit: {oid: _sampleHeadCommit}
			}
			cliReview: {
				id:     "PRR_synth_mismatch"
				state:  "CHANGES_REQUESTED"
				commit: {oid: _sampleOtherCommit}
			}
			createRequest: {
				commit_id: _sampleOtherCommit
				event:     "APPROVE"
			}
		},
	]
	comments:            _sampleFeaturePR.comments
	closingIssueNumbers: _sampleFeaturePR.closingIssueNumbers
}, _sampleFeatureBinding) & {
	ok: false
	violations: [
		"review 'PRR_synth_mismatch' cliReview commit/state mismatch",
		"review 'PRR_synth_mismatch' createRequest.commit_id mismatch",
	]
}

_cliHTTPErrorRejected: validatePullRequest({
	repository:          _sampleFeaturePR.repository
	number:              _sampleFeaturePR.number
	headBranch:          _sampleFeaturePR.headBranch
	baseBranch:          _sampleFeaturePR.baseBranch
	headCommit:          _sampleFeaturePR.headCommit
	baseCommit:          _sampleFeaturePR.baseCommit
	draft:               _sampleFeaturePR.draft
	state:               _sampleFeaturePR.state
	graphqlPR:           _sampleFeaturePR.graphqlPR
	cliView:             _sampleFeaturePR.cliView
	createRequest:       _sampleFeaturePR.createRequest
	reviews:             _sampleFeaturePR.reviews
	comments:            _sampleFeaturePR.comments
	closingIssueNumbers: _sampleFeaturePR.closingIssueNumbers
	cliError: {
		Errors: [
			{
				Code:     "custom"
				Field:    "base"
				Message:  "Validation Failed"
				Resource: "PullRequest"
			},
		]
		Headers:    {}
		Message:    "Validation Failed"
		StatusCode: 422
	}
}, _sampleFeatureBinding) & {
	ok: false
	violations: [
		"pullRequest.cliError must be absent on valid pull request lifecycle",
	]
}

_cliGraphQLErrorRejected: validatePullRequest({
	repository:          _sampleFeaturePR.repository
	number:              _sampleFeaturePR.number
	headBranch:          _sampleFeaturePR.headBranch
	baseBranch:          _sampleFeaturePR.baseBranch
	headCommit:          _sampleFeaturePR.headCommit
	baseCommit:          _sampleFeaturePR.baseCommit
	draft:               _sampleFeaturePR.draft
	state:               _sampleFeaturePR.state
	graphqlPR:           _sampleFeaturePR.graphqlPR
	cliView:             _sampleFeaturePR.cliView
	createRequest:       _sampleFeaturePR.createRequest
	reviews:             _sampleFeaturePR.reviews
	comments:            _sampleFeaturePR.comments
	closingIssueNumbers: _sampleFeaturePR.closingIssueNumbers
	cliError: {
		Errors: [
			{
				Message:    "Could not resolve to a PullRequest"
				Locations:  [{Line: 1, Column: 1}]
				Path:       ["repository", "pullRequest"]
				Extensions: {}
				Type:       "NOT_FOUND"
			},
		]
	}
}, _sampleFeatureBinding) & {
	ok: false
	violations: [
		"pullRequest.cliError must be absent on valid pull request lifecycle",
	]
}
