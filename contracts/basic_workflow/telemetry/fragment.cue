// contracts/basic_workflow/telemetry/fragment.cue
// All workflow stages (1-7): thin Weaver-generated OpenTelemetry span bindings
// and fail-closed redaction/sign-off evaluators.
// Schema boundary: contracts/agy + cue.mod/gen/otel_semconv only (zero sibling imports).
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package telemetry

import (
	"list"
	"github.com/agy-admin/agy-admin-go/contracts/agy"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/otel_semconv"
)

// ---------------------------------------------------------------------------
// Local Primitives & Weaver-Derived Workflow Stage Enum
// ---------------------------------------------------------------------------

#NonEmptyString: string & !=""

#SHA256Digest: string & =~"^[0-9a-f]{64}$"

#CommitOID: string & =~"^[0-9a-f]{40}$" & !~"^0{40}$"

#WorktreeRole: "integration" | "feature" | "test" | "seed"

#WorktreeBranch: string & =~"^(integration/main|integration/[a-z0-9][a-z0-9._/-]*|feat/[a-z0-9][a-z0-9._/-]*|fix/[a-z0-9][a-z0-9._/-]*|test/[a-z0-9][a-z0-9._/-]*)$"

#WorkflowStage: otel_semconv.#WorkflowStage

// ---------------------------------------------------------------------------
// Weaver-Bound Span Contracts (Fail-Closed Redaction on Every Span)
// ---------------------------------------------------------------------------

#WorktreeSeedSpan: otel_semconv.#SpanSpec."agy.worktree.seed" & {
	spanName: #NonEmptyString
	attributes: {
		"agy.surface":                    agy.#Surface
		"agy.conversation.id":            #NonEmptyString
		"agy.conversation.prompt_digest": #SHA256Digest
		"agy.worktree.seed_id":           #NonEmptyString
		"agy.worktree.role":              #WorktreeRole
		"agy.worktree.branch":            #WorktreeBranch
		"agy.worktree.base_commit":       #CommitOID
		"agy.worktree.locked":            bool
	}
	_valid: agy.#ValidateSpanExport(attributes, true)
	_valid: true
}

#WorkflowContractSpan: otel_semconv.#SpanSpec."agy.contract.validate" & {
	spanName: #NonEmptyString
	attributes: {
		"agy.surface":           agy.#Surface
		"agy.contract.package":  #NonEmptyString
		"agy.contract.admitted": bool
		"agy.conversation.id":   #NonEmptyString
	}
	_valid: agy.#ValidateSpanExport(attributes, true)
	_valid: true
}

#StageSpanRecord:
	#{
		stage: "conversation"
		span: otel_semconv.#WorkflowStageSpan.conversation & {
			spanName: #NonEmptyString
			attributes: {
				"agy.surface":                    agy.#Surface
				"agy.conversation.id":            #NonEmptyString
				"agy.conversation.prompt_digest": #SHA256Digest
				"agy.workflow.stage":             "conversation"
			}
			_valid: agy.#ValidateSpanExport(attributes, true)
			_valid: true
		}
	} |
		#{
			stage: "milestone"
			span: otel_semconv.#WorkflowStageSpan.milestone & {
				spanName: #NonEmptyString
				attributes: {
					"agy.surface":                   agy.#Surface
					"agy.conversation.id":           #NonEmptyString
					"agy.workflow.stage":            "milestone"
					"agy.workflow.milestone_number": int & >0
				}
				_valid: agy.#ValidateSpanExport(attributes, true)
				_valid: true
			}
		} |
		#{
			stage: "parent_issue"
			span: otel_semconv.#WorkflowStageSpan.parent_issue & {
				spanName: #NonEmptyString
				attributes: {
					"agy.surface":                   agy.#Surface
					"agy.conversation.id":           #NonEmptyString
					"agy.workflow.stage":            "parent_issue"
					"agy.workflow.milestone_number": int & >0
					"agy.workflow.issue_number":     int & >0
				}
				_valid: agy.#ValidateSpanExport(attributes, true)
				_valid: true
			}
		} |
		#{
			stage: "sub_issue"
			span: otel_semconv.#WorkflowStageSpan.sub_issue & {
				spanName: #NonEmptyString
				attributes: {
					"agy.surface":                      agy.#Surface
					"agy.conversation.id":              #NonEmptyString
					"agy.workflow.stage":               "sub_issue"
					"agy.workflow.parent_issue_number": int & >0
					"agy.workflow.issue_number":        int & >0
				}
				_valid: agy.#ValidateSpanExport(attributes, true)
				_valid: true
			}
		} |
		#{
			stage: "worktree"
			span: otel_semconv.#WorkflowStageSpan.worktree & {
				spanName: #NonEmptyString
				attributes: {
					"agy.surface":              agy.#Surface
					"agy.conversation.id":      #NonEmptyString
					"agy.workflow.stage":       "worktree"
					"agy.worktree.seed_id":     #NonEmptyString
					"agy.worktree.role":        #WorktreeRole
					"agy.worktree.branch":      #WorktreeBranch
					"agy.worktree.base_commit": #CommitOID
					"agy.worktree.locked":      bool
				}
				_valid: agy.#ValidateSpanExport(attributes, true)
				_valid: true
			}
		} |
		#{
			stage: "pull_request"
			span: otel_semconv.#WorkflowStageSpan.pull_request & {
				spanName: #NonEmptyString
				attributes: {
					"agy.surface":              agy.#Surface
					"agy.conversation.id":      #NonEmptyString
					"agy.workflow.stage":       "pull_request"
					"agy.workflow.pr_number":   int & >0
					"agy.workflow.head_commit": #CommitOID
				}
				_valid: agy.#ValidateSpanExport(attributes, true)
				_valid: true
			}
		} |
		#{
			stage: "ci_checks"
			span: otel_semconv.#WorkflowStageSpan.ci_checks & {
				spanName: #NonEmptyString
				attributes: {
					"agy.surface":                 agy.#Surface
					"agy.conversation.id":         #NonEmptyString
					"agy.workflow.stage":          "ci_checks"
					"agy.workflow.head_commit":    #CommitOID
					"agy.workflow.merge_decision": "ALLOW_MERGE" | "HOLD" | "REJECT"
				}
				_valid: agy.#ValidateSpanExport(attributes, true)
				_valid: true
			}
		} |
		#{
			stage: "cleanup"
			span: otel_semconv.#WorkflowStageSpan.cleanup & {
				spanName: #NonEmptyString
				attributes: {
					"agy.surface":                        agy.#Surface
					"agy.conversation.id":                #NonEmptyString
					"agy.workflow.stage":                 "cleanup"
					"agy.workflow.pruned_worktree_count": int & >=0
				}
				_valid: agy.#ValidateSpanExport(attributes, true)
				_valid: true
			}
		}

// ---------------------------------------------------------------------------
// Telemetry Sign-Off & Stage Span Evaluators
// ---------------------------------------------------------------------------

#TelemetrySignOff: #{
	commitOID:          #CommitOID
	conversationId:     #NonEmptyString
	promptDigest:       #SHA256Digest
	surface:            agy.#Surface
	contractPackage:    #NonEmptyString
	runId:              #NonEmptyString
	fresh:              bool
	assignedChecksOnce: bool
	redactionClean:     bool
	contractSpan:       #WorkflowContractSpan
	stageSpans:         *[] | [...#StageSpanRecord]
}

#TelemetryContext: #{
	commitOID:               #CommitOID
	conversationId:          #NonEmptyString
	promptDigest:            #SHA256Digest
	surface:                 agy.#Surface
	expectedContractPackage: #NonEmptyString
}

#WorkflowMetadataLink: #{
	conversationId:    #NonEmptyString
	surface:           agy.#Surface
	promptDigest:      #SHA256Digest
	milestoneNumber:   int & >0
	parentIssueNumber: int & >0
	subIssueNumber?:   int & >0
	seedId:            #NonEmptyString
	worktreeRole:      #WorktreeRole
	worktreeBranch:    #WorktreeBranch
	baseRef:           #NonEmptyString
	baseCommit:        #CommitOID
	headCommit:        #CommitOID
	prNumber:          int & >0
}

#SpanCheckVerdict: #{
	ok:         bool
	violations: [...string]
}

#TelemetrySignOffVerdict: #{
	ok:      bool
	holds:   [...string]
	rejects: [...string]
}

#ValidateContractSpanFn: func(
	span: #WorkflowContractSpan,
	conversationId: #NonEmptyString,
	surface: agy.#Surface,
	expectedPackage: #NonEmptyString,
) -> #SpanCheckVerdict

validateContractSpan: #ValidateContractSpanFn & (func(
	span: #WorkflowContractSpan,
	conversationId: #NonEmptyString,
	surface: agy.#Surface,
	expectedPackage: #NonEmptyString,
) -> #SpanCheckVerdict: {
	let _violations = [
		if span.attributes["agy.conversation.id"] != conversationId {
			"telemetrySpan agy.conversation.id does not match execution.conversationId"
		},
		if span.attributes["agy.surface"] != surface {
			"telemetrySpan agy.surface does not match execution.surface"
		},
		if span.attributes["agy.contract.package"] != expectedPackage {
			"telemetrySpan agy.contract.package '\(span.attributes["agy.contract.package"])' does not match expected '\(expectedPackage)'"
		},
		if !span.attributes["agy.contract.admitted"] {
			"telemetrySpan agy.contract.admitted is false"
		},
	]
	violations: _violations
	ok:         len(_violations) == 0
})

#ValidateStageSpansFn: func(
	spans: [...#StageSpanRecord],
	conversationId: #NonEmptyString,
	surface: agy.#Surface,
) -> #SpanCheckVerdict

validateStageSpans: #ValidateStageSpansFn & (func(
	spans: [...#StageSpanRecord],
	conversationId: #NonEmptyString,
	surface: agy.#Surface,
) -> #SpanCheckVerdict: {
	let _convViolations = [
		for rec in spans
		if rec.span.attributes["agy.conversation.id"] != conversationId {
			"stage span '\(rec.stage)' agy.conversation.id does not match execution.conversationId"
		},
	]
	let _surfaceViolations = [
		for rec in spans
		if rec.span.attributes["agy.surface"] != surface {
			"stage span '\(rec.stage)' agy.surface does not match execution.surface"
		},
	]
	let _all = list.Concat([_convViolations, _surfaceViolations])
	violations: _all
	ok:         len(_all) == 0
})

#ValidateStageSpanLinksFn: func(
	spans: [...#StageSpanRecord],
	link: #WorkflowMetadataLink,
) -> #SpanCheckVerdict

validateStageSpanLinks: #ValidateStageSpanLinksFn & (func(
	spans: [...#StageSpanRecord],
	link: #WorkflowMetadataLink,
) -> #SpanCheckVerdict: {
	let _baseRes = validateStageSpans(spans, link.conversationId, link.surface)
	let _hasSubIssue = {
		try {
			_s: link.subIssueNumber?
			v:  _s != _|_
		}
		v: *false | bool
	}.v
	let _expectedIssueNumber = {
		if _hasSubIssue {
			link.subIssueNumber
		}
		if !_hasSubIssue {
			link.parentIssueNumber
		}
	}
	let _linkViolations = [
		for rec in spans
		if rec.stage == "conversation" && rec.span.attributes["agy.conversation.prompt_digest"] != link.promptDigest {
			"stage span 'conversation' agy.conversation.prompt_digest does not match workflow promptDigest"
		},
		for rec in spans
		if rec.stage == "milestone" && rec.span.attributes["agy.workflow.milestone_number"] != link.milestoneNumber {
			"stage span 'milestone' agy.workflow.milestone_number does not match planning milestone #\(link.milestoneNumber)"
		},
		for rec in spans
		if rec.stage == "parent_issue" &&
			(rec.span.attributes["agy.workflow.milestone_number"] != link.milestoneNumber ||
				rec.span.attributes["agy.workflow.issue_number"] != link.parentIssueNumber) {
			"stage span 'parent_issue' does not match milestone #\(link.milestoneNumber) / parent issue #\(link.parentIssueNumber)"
		},
		for rec in spans
		if rec.stage == "sub_issue" && rec.span.attributes["agy.workflow.parent_issue_number"] != link.parentIssueNumber {
			"stage span 'sub_issue' agy.workflow.parent_issue_number does not match parent issue #\(link.parentIssueNumber)"
		},
		for rec in spans
		if rec.stage == "sub_issue" && _hasSubIssue && rec.span.attributes["agy.workflow.issue_number"] != link.subIssueNumber {
			"stage span 'sub_issue' agy.workflow.issue_number does not match active sub-issue #\(link.subIssueNumber)"
		},
		for rec in spans
		if rec.stage == "sub_issue" && {
			try {
				_m: rec.span.attributes["agy.workflow.milestone_number"]?
				v:  _m != _|_ && _m != link.milestoneNumber
			}
			v: *false | bool
		}.v {
			"stage span 'sub_issue' agy.workflow.milestone_number does not match planning milestone #\(link.milestoneNumber)"
		},
		for rec in spans
		if rec.stage == "worktree" &&
			(rec.span.attributes["agy.worktree.seed_id"] != link.seedId ||
				rec.span.attributes["agy.worktree.role"] != link.worktreeRole ||
				rec.span.attributes["agy.worktree.branch"] != link.worktreeBranch ||
				rec.span.attributes["agy.worktree.base_commit"] != link.baseCommit) {
			"stage span 'worktree' does not match worktree seed '\(link.seedId)' / branch '\(link.worktreeBranch)' / baseCommit"
		},
		for rec in spans
		if rec.stage == "worktree" && {
			try {
				_r: rec.span.attributes["agy.worktree.base_ref_name"]?
				v:  _r != _|_ && _r != link.baseRef
			}
			v: *false | bool
		}.v {
			"stage span 'worktree' agy.worktree.base_ref_name does not match seed.baseRef '\(link.baseRef)'"
		},
		for rec in spans
		if rec.stage == "worktree" && {
			try {
				_m: rec.span.attributes["agy.workflow.milestone_number"]?
				v:  _m != _|_ && _m != link.milestoneNumber
			}
			v: *false | bool
		}.v {
			"stage span 'worktree' agy.workflow.milestone_number does not match planning milestone #\(link.milestoneNumber)"
		},
		for rec in spans
		if rec.stage == "worktree" && {
			try {
				_p: rec.span.attributes["agy.workflow.parent_issue_number"]?
				v:  _p != _|_ && _p != link.parentIssueNumber
			}
			v: *false | bool
		}.v {
			"stage span 'worktree' agy.workflow.parent_issue_number does not match parent issue #\(link.parentIssueNumber)"
		},
		for rec in spans
		if rec.stage == "worktree" && {
			try {
				_i: rec.span.attributes["agy.workflow.issue_number"]?
				v:  _i != _|_ && _i != _expectedIssueNumber
			}
			v: *false | bool
		}.v {
			"stage span 'worktree' agy.workflow.issue_number does not match owning issue #\(_expectedIssueNumber)"
		},
		for rec in spans
		if rec.stage == "pull_request" &&
			(rec.span.attributes["agy.workflow.pr_number"] != link.prNumber ||
				rec.span.attributes["agy.workflow.head_commit"] != link.headCommit) {
			"stage span 'pull_request' does not match PR #\(link.prNumber) / headCommit"
		},
		for rec in spans
		if rec.stage == "pull_request" && {
			try {
				_i: rec.span.attributes["agy.workflow.issue_number"]?
				v:  _i != _|_ && _i != _expectedIssueNumber
			}
			v: *false | bool
		}.v {
			"stage span 'pull_request' agy.workflow.issue_number does not match owning issue #\(_expectedIssueNumber)"
		},
		for rec in spans
		if rec.stage == "ci_checks" && rec.span.attributes["agy.workflow.head_commit"] != link.headCommit {
			"stage span 'ci_checks' agy.workflow.head_commit does not match workflow headCommit"
		},
		for rec in spans
		if rec.stage == "ci_checks" && {
			try {
				_p: rec.span.attributes["agy.workflow.pr_number"]?
				v:  _p != _|_ && _p != link.prNumber
			}
			v: *false | bool
		}.v {
			"stage span 'ci_checks' agy.workflow.pr_number does not match PR #\(link.prNumber)"
		},
		for rec in spans
		if rec.stage == "cleanup" && {
			try {
				_b: rec.span.attributes["agy.worktree.branch"]?
				v:  _b != _|_ && _b != link.worktreeBranch
			}
			v: *false | bool
		}.v {
			"stage span 'cleanup' agy.worktree.branch does not match worktree branch '\(link.worktreeBranch)'"
		},
	]
	let _all = list.Concat([_baseRes.violations, _linkViolations])
	violations: _all
	ok:         len(_all) == 0
})

#ValidateTelemetrySignOffFn: func(
	signOff: #TelemetrySignOff,
	ctx: #TelemetryContext,
	requireSignOff: bool,
	requireRedactionClean: bool,
) -> #TelemetrySignOffVerdict

validateTelemetrySignOff: #ValidateTelemetrySignOffFn & (func(
	signOff: #TelemetrySignOff,
	ctx: #TelemetryContext,
	requireSignOff: bool,
	requireRedactionClean: bool,
) -> #TelemetrySignOffVerdict: {
	let _stageRes = validateStageSpans(signOff.stageSpans, ctx.conversationId, ctx.surface)
	let _holds = [
		if requireSignOff && !signOff.fresh {
			"telemetry sign-off is stale"
		},
		if requireSignOff && !signOff.assignedChecksOnce {
			"assigned checks were not verified exactly once"
		},
	]
	let _rejects = list.Concat([
		[
			if requireSignOff && signOff.commitOID != ctx.commitOID {
				"telemetry.commitOID does not match targetCommit"
			},
			if requireSignOff && signOff.conversationId != ctx.conversationId {
				"telemetry.conversationId does not match execution.conversationId"
			},
			if requireSignOff && signOff.promptDigest != ctx.promptDigest {
				"telemetry.promptDigest does not match execution.promptDigest"
			},
			if requireSignOff && signOff.surface != ctx.surface {
				"telemetry.surface does not match execution.surface"
			},
			if requireSignOff && signOff.contractPackage != ctx.expectedContractPackage {
				"telemetry.contractPackage '\(signOff.contractPackage)' does not match expected '\(ctx.expectedContractPackage)'"
			},
			if requireSignOff &&
				(signOff.contractSpan.attributes["agy.conversation.id"] != signOff.conversationId ||
					signOff.contractSpan.attributes["agy.surface"] != signOff.surface ||
					signOff.contractSpan.attributes["agy.contract.package"] != signOff.contractPackage ||
					!signOff.contractSpan.attributes["agy.contract.admitted"]) {
				"telemetry.contractSpan attributes conflict with sign-off or admitted=false"
			},
			if requireRedactionClean && !signOff.redactionClean {
				"telemetry redaction check failed"
			},
		],
		[if requireSignOff for v in _stageRes.violations {v}],
	])
	holds:   _holds
	rejects: _rejects
	ok:      len(_holds) == 0 && len(_rejects) == 0
})

// ---------------------------------------------------------------------------
// Self-Checks Enforced During `cue vet -c ./...` (synthetic data)
// ---------------------------------------------------------------------------

_sampleDigest:     "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
_sampleBaseCommit: "1111111111111111111111111111111111111111"
_sampleHeadCommit: "2222222222222222222222222222222222222222"

_validWorktreeSeedSpan: #WorktreeSeedSpan & {
	spanName: "agy.worktree.seed seed-integration-main"
	attributes: {
		"agy.surface":                    "desktop"
		"agy.conversation.id":            "conv-tel-001"
		"agy.conversation.prompt_digest": _sampleDigest
		"agy.worktree.seed_id":           "seed-integration-main"
		"agy.worktree.role":              "integration"
		"agy.worktree.branch":            "integration/main"
		"agy.worktree.base_commit":       _sampleBaseCommit
		"agy.worktree.locked":            true
		"agy.worktree.storage":           "filesystem"
	}
}

_validAllStageSpans: [...#StageSpanRecord] & [
	{
		stage: "conversation"
		span: {
			spanName: "agy.workflow.conversation conv-tel-001"
			attributes: {
				"agy.surface":                    "cli"
				"agy.conversation.id":            "conv-tel-001"
				"agy.conversation.prompt_digest": _sampleDigest
				"agy.workflow.stage":             "conversation"
				"agy.workflow.run_id":            "run-tel-001"
			}
		}
	},
	{
		stage: "milestone"
		span: {
			spanName: "agy.workflow.milestone #1"
			attributes: {
				"agy.surface":                   "cli"
				"agy.conversation.id":           "conv-tel-001"
				"agy.workflow.stage":            "milestone"
				"agy.workflow.milestone_number": 1
			}
		}
	},
	{
		stage: "parent_issue"
		span: {
			spanName: "agy.workflow.parent_issue #42"
			attributes: {
				"agy.surface":                   "cli"
				"agy.conversation.id":           "conv-tel-001"
				"agy.workflow.stage":            "parent_issue"
				"agy.workflow.milestone_number": 1
				"agy.workflow.issue_number":     42
			}
		}
	},
	{
		stage: "sub_issue"
		span: {
			spanName: "agy.workflow.sub_issue #43"
			attributes: {
				"agy.surface":                      "cli"
				"agy.conversation.id":              "conv-tel-001"
				"agy.workflow.stage":               "sub_issue"
				"agy.workflow.parent_issue_number": 42
				"agy.workflow.issue_number":        43
				"agy.workflow.milestone_number":    1
			}
		}
	},
	{
		stage: "worktree"
		span: {
			spanName: "agy.workflow.worktree seed-feature-042"
			attributes: {
				"agy.surface":              "cli"
				"agy.conversation.id":      "conv-tel-001"
				"agy.workflow.stage":       "worktree"
				"agy.worktree.seed_id":     "seed-feature-042"
				"agy.worktree.role":        "feature"
				"agy.worktree.branch":      "feat/basic-workflow"
				"agy.worktree.base_commit": _sampleBaseCommit
				"agy.worktree.locked":      false
			}
		}
	},
	{
		stage: "pull_request"
		span: {
			spanName: "agy.workflow.pull_request #101"
			attributes: {
				"agy.surface":              "cli"
				"agy.conversation.id":      "conv-tel-001"
				"agy.workflow.stage":       "pull_request"
				"agy.workflow.pr_number":   101
				"agy.workflow.head_commit": _sampleHeadCommit
			}
		}
	},
	{
		stage: "ci_checks"
		span: {
			spanName: "agy.workflow.ci_checks #101"
			attributes: {
				"agy.surface":                 "cli"
				"agy.conversation.id":         "conv-tel-001"
				"agy.workflow.stage":          "ci_checks"
				"agy.workflow.head_commit":    _sampleHeadCommit
				"agy.workflow.merge_decision": "ALLOW_MERGE"
			}
		}
	},
	{
		stage: "cleanup"
		span: {
			spanName: "agy.workflow.cleanup"
			attributes: {
				"agy.surface":                        "cli"
				"agy.conversation.id":                "conv-tel-001"
				"agy.workflow.stage":                 "cleanup"
				"agy.workflow.pruned_worktree_count": 1
			}
		}
	},
]

_validStageSpansCheck: validateStageSpans(_validAllStageSpans, "conv-tel-001", "cli") & {ok: true, violations: []}

_validStageSpanLinksCheck: validateStageSpanLinks(_validAllStageSpans, {
	conversationId:    "conv-tel-001"
	surface:           "cli"
	promptDigest:      _sampleDigest
	milestoneNumber:   1
	parentIssueNumber: 42
	subIssueNumber:    43
	seedId:            "seed-feature-042"
	worktreeRole:      "feature"
	worktreeBranch:    "feat/basic-workflow"
	baseRef:           "refs/heads/integration/main"
	baseCommit:        _sampleBaseCommit
	headCommit:        _sampleHeadCommit
	prNumber:          101
}) & {ok: true, violations: []}

_mismatchedMilestoneLinkRejected: validateStageSpanLinks(_validAllStageSpans, {
	conversationId:    "conv-tel-001"
	surface:           "cli"
	promptDigest:      _sampleDigest
	milestoneNumber:   99
	parentIssueNumber: 42
	subIssueNumber:    43
	seedId:            "seed-feature-042"
	worktreeRole:      "feature"
	worktreeBranch:    "feat/basic-workflow"
	baseRef:           "refs/heads/integration/main"
	baseCommit:        _sampleBaseCommit
	headCommit:        _sampleHeadCommit
	prNumber:          101
}) & {ok: false}

_sampleContractSpan: #WorkflowContractSpan & {
	spanName: "agy.contract.validate contracts/basic_workflow"
	attributes: {
		"agy.surface":           "cli"
		"agy.contract.package":  "contracts/basic_workflow"
		"agy.contract.admitted": true
		"agy.conversation.id":   "conv-tel-001"
	}
}

_validContractSpanCheck: validateContractSpan(_sampleContractSpan, "conv-tel-001", "cli", "contracts/basic_workflow") & {ok: true, violations: []}

_sampleSignOff: #TelemetrySignOff & {
	commitOID:          _sampleHeadCommit
	conversationId:     "conv-tel-001"
	promptDigest:       _sampleDigest
	surface:            "cli"
	contractPackage:    "contracts/basic_workflow"
	runId:              "run-tel-001"
	fresh:              true
	assignedChecksOnce: true
	redactionClean:     true
	contractSpan:       _sampleContractSpan
	stageSpans:         _validAllStageSpans
}

_sampleTelemetryCtx: #TelemetryContext & {
	commitOID:               _sampleHeadCommit
	conversationId:          "conv-tel-001"
	promptDigest:            _sampleDigest
	surface:                 "cli"
	expectedContractPackage: "contracts/basic_workflow"
}

_validSignOffCheck: validateTelemetrySignOff(_sampleSignOff, _sampleTelemetryCtx, true, true) & {
	ok:      true
	holds:   []
	rejects: []
}

_staleSignOffHolds: validateTelemetrySignOff({
	commitOID:          _sampleSignOff.commitOID
	conversationId:     _sampleSignOff.conversationId
	promptDigest:       _sampleSignOff.promptDigest
	surface:            _sampleSignOff.surface
	contractPackage:    _sampleSignOff.contractPackage
	runId:              _sampleSignOff.runId
	fresh:              false
	assignedChecksOnce: true
	redactionClean:     true
	contractSpan:       _sampleSignOff.contractSpan
}, _sampleTelemetryCtx, true, true) & {
	ok:      false
	holds:   ["telemetry sign-off is stale"]
	rejects: []
}

_unredactedSignOffRejects: validateTelemetrySignOff({
	commitOID:          _sampleSignOff.commitOID
	conversationId:     _sampleSignOff.conversationId
	promptDigest:       _sampleSignOff.promptDigest
	surface:            _sampleSignOff.surface
	contractPackage:    _sampleSignOff.contractPackage
	runId:              _sampleSignOff.runId
	fresh:              true
	assignedChecksOnce: true
	redactionClean:     false
	contractSpan:       _sampleSignOff.contractSpan
}, _sampleTelemetryCtx, true, true) & {
	ok:      false
	holds:   []
	rejects: ["telemetry redaction check failed"]
}

_redactionLeakDetected: agy.#ValidateSpanExport({
	"agy.surface":         "cli"
	"agy.conversation.id": "conv-tel-001"
	"gen_ai.prompt":       "raw prompt secret"
}, true) & false
