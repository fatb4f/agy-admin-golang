// contracts/basic_workflow/planning/fragment.cue
// GitHub milestone, parent issue, sub-issue, and discussion planning contracts.
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package planning

import (
	"list"
	"strings"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/graphql"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/rest"
	"github.com/google/go-github/v68/github"
)

// ---------------------------------------------------------------------------
// Primitives & GitHub Planning Snapshots
// ---------------------------------------------------------------------------

#NonEmptyString: string & !=""

#MilestoneSnapshot: #{
	graphqlMilestone: graphql.#Milestone & {
		number: int & >0
		state:  graphql.#MilestoneState
		title:  #NonEmptyString
	}
	restMilestone?: rest.#milestone & {
		number: int & >0
		state:  "open" | "closed"
		title:  #NonEmptyString
	}
	goGithubMilestone?: github.#Milestone
}

#IssueCreateRequest: rest.#SchemaMap."request-issues_create" & {
	title: #NonEmptyString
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
	goGithubIssue?:     github.#Issue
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

// ---------------------------------------------------------------------------
// Policy, Envelope, Verdict & Validator
// ---------------------------------------------------------------------------

#PlanningPolicy: #{
	requireOpenMilestone:          *true | bool
	requireSubIssueMilestoneMatch: *true | bool
	forbidBlockedAdvance:          *true | bool
}

defaultPlanningPolicy: #PlanningPolicy & {
	requireOpenMilestone:          true
	requireSubIssueMilestoneMatch: true
	forbidBlockedAdvance:          true
}

#PlanningEnvelope: #{
	milestone:             #MilestoneSnapshot
	parentIssue:           #IssueSnapshot
	subIssues:             *[] | [...#IssueSnapshot]
	activeSubIssueNumber?: int & >0
	discussions:           *[] | [...#DiscussionRecord]
}

#PlanningVerdict: #{
	ok:         bool
	violations: [...string]
}

#ValidatePlanningFn: func(plan: #PlanningEnvelope, policy: #PlanningPolicy, advancingToApprovedOrMerged: bool) -> #PlanningVerdict

validatePlanning: #ValidatePlanningFn & (func(plan: #PlanningEnvelope, policy: #PlanningPolicy, advancingToApprovedOrMerged: bool) -> #PlanningVerdict: {
	let _ms = plan.milestone.graphqlMilestone
	let _parent = plan.parentIssue.graphqlIssue

	// 1 & 2. Milestone state and cross-client (REST / go-github) parity
	let _milestoneViolations = [
		if policy.requireOpenMilestone && _ms.state != "OPEN" {
			"milestone #\(_ms.number) must be OPEN, got '\(_ms.state)'"
		},
		if {
			try {
				_rm: plan.milestone.restMilestone?
				v:   _rm != _|_ && _rm.number != _ms.number
			}
			v: *false | bool
		}.v {
			"milestone.restMilestone.number does not match milestone.graphqlMilestone.number"
		},
		if {
			try {
				_rm: plan.milestone.restMilestone?
				v:   _rm != _|_ && strings.ToUpper(_rm.state) != _ms.state
			}
			v: *false | bool
		}.v {
			"milestone.restMilestone.state does not match milestone.graphqlMilestone.state"
		},
		if {
			try {
				_rm: plan.milestone.restMilestone?
				v:   _rm != _|_ && _rm.title != _ms.title
			}
			v: *false | bool
		}.v {
			"milestone.restMilestone.title does not match milestone.graphqlMilestone.title"
		},
		if {
			try {
				_gm: plan.milestone.goGithubMilestone?
				_n:  _gm.number?
				v:   _n != _|_ && _n != null && _n != _ms.number
			}
			v: *false | bool
		}.v {
			"milestone.goGithubMilestone.number does not match milestone.graphqlMilestone.number"
		},
		if {
			try {
				_gm: plan.milestone.goGithubMilestone?
				_s:  _gm.state?
				v:   _s != _|_ && _s != null && strings.ToUpper(_s) != _ms.state
			}
			v: *false | bool
		}.v {
			"milestone.goGithubMilestone.state does not match milestone.graphqlMilestone.state"
		},
		if {
			try {
				_gm: plan.milestone.goGithubMilestone?
				_t:  _gm.title?
				v:   _t != _|_ && _t != null && _t != _ms.title
			}
			v: *false | bool
		}.v {
			"milestone.goGithubMilestone.title does not match milestone.graphqlMilestone.title"
		},
	]

	// 3. Required OPEN milestone on parent issue (plus optional restMilestone parity)
	let _hasParentMilestone = {
		try {
			_pm: plan.parentIssue.milestone?
			v:   _pm != _|_
		}
		v: *false | bool
	}.v
	let _parentMilestoneViolations = [
		if !_hasParentMilestone {
			"parentIssue.milestone is required and must reference milestone #\(_ms.number)"
		},
		if {
			try {
				_pm: plan.parentIssue.milestone?
				v:   _pm != _|_ && _pm.number != _ms.number
			}
			v: *false | bool
		}.v {
			"parentIssue.milestone.number does not match milestone.graphqlMilestone.number"
		},
		if policy.requireOpenMilestone && {
			try {
				_pm: plan.parentIssue.milestone?
				v:   _pm != _|_ && _pm.state != "OPEN"
			}
			v: *false | bool
		}.v {
			"parentIssue.milestone must be OPEN"
		},
		if {
			try {
				_rm: plan.parentIssue.restMilestone?
				v:   _rm != _|_ && _rm.number != _ms.number
			}
			v: *false | bool
		}.v {
			"parentIssue.restMilestone.number does not match milestone.graphqlMilestone.number"
		},
		if {
			try {
				_rm: plan.parentIssue.restMilestone?
				v:   _rm != _|_ && strings.ToUpper(_rm.state) != _ms.state
			}
			v: *false | bool
		}.v {
			"parentIssue.restMilestone.state does not match milestone.graphqlMilestone.state"
		},
		if policy.requireOpenMilestone && _ms.state == "CLOSED" && {
			try {
				_rm: plan.parentIssue.restMilestone?
				v:   _rm != _|_ && strings.ToUpper(_rm.state) != "OPEN"
			}
			v: *false | bool
		}.v {
			"parentIssue.restMilestone must be open"
		},
	]

	// 4. Parent issue REST / go-github parity
	let _parentParityViolations = [
		if {
			try {
				_ri: plan.parentIssue.restIssue?
				v:   _ri != _|_ && _ri.number != _parent.number
			}
			v: *false | bool
		}.v {
			"parentIssue.restIssue.number does not match parentIssue.graphqlIssue.number"
		},
		if {
			try {
				_ri: plan.parentIssue.restIssue?
				v:   _ri != _|_ && strings.ToUpper(_ri.state) != _parent.state
			}
			v: *false | bool
		}.v {
			"parentIssue.restIssue.state does not match parentIssue.graphqlIssue.state"
		},
		if {
			try {
				_gi: plan.parentIssue.goGithubIssue?
				_n:  _gi.number?
				v:   _n != _|_ && _n != null && _n != _parent.number
			}
			v: *false | bool
		}.v {
			"parentIssue.goGithubIssue.number does not match parentIssue.graphqlIssue.number"
		},
		if {
			try {
				_gi: plan.parentIssue.goGithubIssue?
				_s:  _gi.state?
				v:   _s != _|_ && _s != null && strings.ToUpper(_s) != _parent.state
			}
			v: *false | bool
		}.v {
			"parentIssue.goGithubIssue.state does not match parentIssue.graphqlIssue.state"
		},
	]

	// 5. Sub-issues linkage, uniqueness, cross-client parity, and milestone match
	let _subNumbers = [for sub in plan.subIssues {sub.graphqlIssue.number}]
	let _subIssueViolations = [
		for sub in plan.subIssues
		if {
			try {
				_p: sub.parentIssueNumber?
				v:  _p == _|_ || _p != _parent.number
			}
			v: *true | bool
		}.v {
			"sub-issue #\(sub.graphqlIssue.number) must reference parentIssueNumber #\(_parent.number)"
		},
		for sub in plan.subIssues
		if sub.graphqlIssue.number == _parent.number {
			"sub-issue #\(sub.graphqlIssue.number) must not duplicate parentIssue number #\(_parent.number)"
		},
		for i, n in _subNumbers
		if len([for j, m in _subNumbers if j < i && m == n {m}]) == 1 {
			"duplicate sub-issue number #\(n)"
		},
		for sub in plan.subIssues
		if {
			try {
				_ri: sub.restIssue?
				v:   _ri != _|_ && _ri.number != sub.graphqlIssue.number
			}
			v: *false | bool
		}.v {
			"sub-issue #\(sub.graphqlIssue.number) restIssue.number does not match graphqlIssue.number"
		},
		for sub in plan.subIssues
		if {
			try {
				_ri: sub.restIssue?
				v:   _ri != _|_ && strings.ToUpper(_ri.state) != sub.graphqlIssue.state
			}
			v: *false | bool
		}.v {
			"sub-issue #\(sub.graphqlIssue.number) restIssue.state does not match graphqlIssue.state"
		},
		for sub in plan.subIssues
		if {
			try {
				_gi: sub.goGithubIssue?
				_n:  _gi.number?
				v:   _n != _|_ && _n != null && _n != sub.graphqlIssue.number
			}
			v: *false | bool
		}.v {
			"sub-issue #\(sub.graphqlIssue.number) goGithubIssue.number does not match graphqlIssue.number"
		},
		for sub in plan.subIssues
		if {
			try {
				_gi: sub.goGithubIssue?
				_s:  _gi.state?
				v:   _s != _|_ && _s != null && strings.ToUpper(_s) != sub.graphqlIssue.state
			}
			v: *false | bool
		}.v {
			"sub-issue #\(sub.graphqlIssue.number) goGithubIssue.state does not match graphqlIssue.state"
		},
		for sub in plan.subIssues
		if policy.requireSubIssueMilestoneMatch && {
			try {
				_sm: sub.milestone?
				v:   _sm != _|_ && _sm.number != _ms.number
			}
			v: *false | bool
		}.v {
			"sub-issue #\(sub.graphqlIssue.number) milestone.number does not match plan milestone #\(_ms.number)"
		},
		for sub in plan.subIssues
		if policy.requireSubIssueMilestoneMatch && policy.requireOpenMilestone && {
			try {
				_sm: sub.milestone?
				v:   _sm != _|_ && _sm.state != "OPEN"
			}
			v: *false | bool
		}.v {
			"sub-issue #\(sub.graphqlIssue.number) milestone must be OPEN"
		},
		for sub in plan.subIssues
		if policy.requireSubIssueMilestoneMatch && {
			try {
				_srm: sub.restMilestone?
				v:    _srm != _|_ && _srm.number != _ms.number
			}
			v: *false | bool
		}.v {
			"sub-issue #\(sub.graphqlIssue.number) restMilestone.number does not match plan milestone #\(_ms.number)"
		},
		for sub in plan.subIssues
		if policy.requireSubIssueMilestoneMatch && policy.requireOpenMilestone && {
			try {
				_srm: sub.restMilestone?
				v:    _srm != _|_ && strings.ToUpper(_srm.state) != "OPEN"
			}
			v: *false | bool
		}.v {
			"sub-issue #\(sub.graphqlIssue.number) restMilestone must be open"
		},
	]

	// 6. Active sub-issue membership (when bound to a worker worktree/PR)
	let _activeSubViolations = [
		if {
			try {
				_a: plan.activeSubIssueNumber?
				v:  _a != _|_ && _a == _parent.number
			}
			v: *false | bool
		}.v {
			"activeSubIssueNumber must not equal parentIssue number #\(_parent.number)"
		},
		if {
			try {
				_a: plan.activeSubIssueNumber?
				v:  _a != _|_ && !list.Contains(_subNumbers, _a)
			}
			v: *false | bool
		}.v {
			"activeSubIssueNumber must reference a declared sub-issue in planning.subIssues"
		},
	]

	// 7. Sub-issues summary count bound
	let _summaryViolations = [
		if {
			try {
				_sum: _parent.subIssuesSummary?
				_tot: _sum.total?
				v:    _tot != _|_ && _tot < len(plan.subIssues)
			}
			v: *false | bool
		}.v {
			"parentIssue.graphqlIssue.subIssuesSummary.total must be >= len(plan.subIssues) (\(len(plan.subIssues)))"
		},
	]

	// 8. Dependency block check when advancing to approved or merged
	let _blockedViolations = [
		if advancingToApprovedOrMerged && policy.forbidBlockedAdvance && {
			try {
				_dep: _parent.issueDependenciesSummary?
				_b:   _dep.blockedBy?
				v:    _b != _|_ && _b > 0
			}
			v: *false | bool
		}.v {
			"blocked parent issue #\(_parent.number) must not advance to approved or merged"
		},
		for sub in plan.subIssues
		if advancingToApprovedOrMerged && policy.forbidBlockedAdvance && {
			try {
				_dep: sub.graphqlIssue.issueDependenciesSummary?
				_b:   _dep.blockedBy?
				v:    _b != _|_ && _b > 0
			}
			v: *false | bool
		}.v {
			"blocked sub-issue #\(sub.graphqlIssue.number) must not advance to approved or merged"
		},
	]

	let _all = list.Concat([
		_milestoneViolations,
		_parentMilestoneViolations,
		_parentParityViolations,
		_subIssueViolations,
		_activeSubViolations,
		_summaryViolations,
		_blockedViolations,
	])
	violations: _all
	ok:         len(_all) == 0
})

// ---------------------------------------------------------------------------
// Self-Checks Enforced During `cue vet -c ./contracts/...` (synthetic data)
// ---------------------------------------------------------------------------

_sampleGraphQLMilestone: {
	number: 1
	state:  "OPEN"
	title:  "v0.1 Basic Workflow"
}

_sampleRestMilestone: {
	closed_at:     null
	closed_issues: 0
	created_at:    "2026-01-01T00:00:00Z"
	creator:       null
	description:   "Basic workflow milestone"
	due_on:        null
	html_url:      "https://github.com/example-org/example-repo/milestone/1"
	id:            1001
	labels_url:    "https://api.github.com/repos/example-org/example-repo/milestones/1/labels"
	node_id:       "MI_synth_001"
	number:        1
	open_issues:   2
	state:         "open"
	title:         "v0.1 Basic Workflow"
	updated_at:    "2026-01-01T00:00:00Z"
	url:           "https://api.github.com/repos/example-org/example-repo/milestones/1"
}

_sampleGoGithubMilestone: {
	number: 1
	state:  "open"
	title:  "v0.1 Basic Workflow"
}

_sampleRestParentIssue: {
	assignee:       null
	closed_at:      null
	comments:       0
	comments_url:   "https://api.github.com/repos/example-org/example-repo/issues/42/comments"
	created_at:     "2026-01-01T00:00:00Z"
	events_url:     "https://api.github.com/repos/example-org/example-repo/issues/42/events"
	html_url:       "https://github.com/example-org/example-repo/issues/42"
	id:             4200
	labels:         []
	labels_url:     "https://api.github.com/repos/example-org/example-repo/issues/42/labels{/name}"
	locked:         false
	milestone:      _sampleRestMilestone
	node_id:        "I_synth_parent_042"
	number:         42
	repository_url: "https://api.github.com/repos/example-org/example-repo"
	state:          "open"
	title:          "Implement basic workflow contracts"
	updated_at:     "2026-01-01T00:00:00Z"
	url:            "https://api.github.com/repos/example-org/example-repo/issues/42"
	user:           null
}

_samplePlan: {
	milestone: {
		graphqlMilestone:  _sampleGraphQLMilestone
		restMilestone:     _sampleRestMilestone
		goGithubMilestone: _sampleGoGithubMilestone
	}
	parentIssue: {
		graphqlIssue: {
			id:     "I_synth_parent_042"
			number: 42
			state:  "OPEN"
			title:  "Implement basic workflow contracts"
			subIssuesSummary: {
				total:            2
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
		restIssue: _sampleRestParentIssue
		goGithubIssue: {
			number: 42
			state:  "open"
			title:  "Implement basic workflow contracts"
		}
		createRequest: {
			title:     "Implement basic workflow contracts"
			milestone: 1
		}
		milestone:     _sampleGraphQLMilestone
		restMilestone: _sampleRestMilestone
	}
	subIssues: [
		{
			parentIssueNumber: 42
			graphqlIssue: {
				id:     "I_synth_sub_043"
				number: 43
				state:  "OPEN"
				title:  "Author conversation fragment"
			}
			goGithubIssue: {
				number: 43
				state:  "open"
				title:  "Author conversation fragment"
			}
			subIssueRequest: {
				sub_issue_id: 43
			}
			milestone:     _sampleGraphQLMilestone
			restMilestone: _sampleRestMilestone
		},
	]
	discussions: [
		{
			discussion: {
				id:     "D_synth_007"
				number: 7
				title:  "Basic workflow design"
				closed: false
				locked: false
			}
			comments: [
				{
					id:        "DC_synth_001"
					body:      "Agreed on isolated fragments"
					createdAt: "2026-01-01T01:00:00Z"
				},
			]
		},
	]
}

// 1. Valid plan with OPEN milestone, matching sub-issue, and go-github structs
_validPlanCheck: validatePlanning(_samplePlan, defaultPlanningPolicy, true) & {ok: true, violations: []}

// 2. Closed milestone rejected
_closedMilestoneRejected: validatePlanning({
	milestone: {
		graphqlMilestone: {
			number: 1
			state:  "CLOSED"
			title:  "v0.1 Basic Workflow"
		}
	}
	parentIssue: {
		graphqlIssue: _samplePlan.parentIssue.graphqlIssue
		milestone: {
			number: 1
			state:  "CLOSED"
			title:  "v0.1 Basic Workflow"
		}
	}
	subIssues:   []
	discussions: []
}, defaultPlanningPolicy, false) & {ok: false}

// 3. Missing parent milestone rejected
_missingParentMilestoneRejected: validatePlanning({
	milestone: _samplePlan.milestone
	parentIssue: {
		graphqlIssue: _samplePlan.parentIssue.graphqlIssue
	}
	subIssues:   []
	discussions: []
}, defaultPlanningPolicy, false) & {ok: false}

// 4. Mismatched sub-issue milestone rejected
_mismatchedSubIssueMilestoneRejected: validatePlanning({
	milestone:   _samplePlan.milestone
	parentIssue: _samplePlan.parentIssue
	subIssues: [
		{
			parentIssueNumber: 42
			graphqlIssue: {
				id:     "I_synth_sub_044"
				number: 44
				state:  "OPEN"
				title:  "Wrong milestone sub-issue"
			}
			milestone: {
				number: 99
				state:  "OPEN"
				title:  "Other milestone"
			}
		},
	]
	discussions: []
}, defaultPlanningPolicy, false) & {ok: false}

// 5. Sub-issue without milestone allowed (inherits parent milestone)
_subIssueWithoutMilestoneAllowed: validatePlanning({
	milestone:   _samplePlan.milestone
	parentIssue: _samplePlan.parentIssue
	subIssues: [
		{
			parentIssueNumber: 42
			graphqlIssue: {
				id:     "I_synth_sub_045"
				number: 45
				state:  "OPEN"
				title:  "Sub-issue inheriting parent milestone"
			}
		},
	]
	discussions: []
}, defaultPlanningPolicy, true) & {ok: true, violations: []}

// 6. Wrong parentIssueNumber rejected
_wrongParentIssueNumberRejected: validatePlanning({
	milestone:   _samplePlan.milestone
	parentIssue: _samplePlan.parentIssue
	subIssues: [
		{
			parentIssueNumber: 999
			graphqlIssue: {
				id:     "I_synth_sub_046"
				number: 46
				state:  "OPEN"
				title:  "Orphan sub-issue"
			}
		},
	]
	discussions: []
}, defaultPlanningPolicy, false) & {ok: false}

// 7. Duplicate sub-issue number rejected
_duplicateSubIssueNumberRejected: validatePlanning({
	milestone:   _samplePlan.milestone
	parentIssue: _samplePlan.parentIssue
	subIssues: [
		{
			parentIssueNumber: 42
			graphqlIssue: {
				id:     "I_synth_sub_043a"
				number: 43
				state:  "OPEN"
				title:  "First #43"
			}
		},
		{
			parentIssueNumber: 42
			graphqlIssue: {
				id:     "I_synth_sub_043b"
				number: 43
				state:  "OPEN"
				title:  "Duplicate #43"
			}
		},
	]
	discussions: []
}, defaultPlanningPolicy, false) & {ok: false}

// 8. Blocked parent issue advancing rejected (and allowed when not advancing)
_blockedParentAdvancingRejected: validatePlanning({
	milestone: _samplePlan.milestone
	parentIssue: {
		graphqlIssue: {
			id:     "I_synth_blocked_042"
			number: 42
			state:  "OPEN"
			title:  "Blocked parent issue"
			issueDependenciesSummary: {
				blockedBy:      1
				blocking:       0
				totalBlockedBy: 1
				totalBlocking:  0
			}
		}
		milestone: _sampleGraphQLMilestone
	}
	subIssues:   []
	discussions: []
}, defaultPlanningPolicy, true) & {ok: false}

_blockedParentNotAdvancingAllowed: validatePlanning({
	milestone: _samplePlan.milestone
	parentIssue: {
		graphqlIssue: {
			id:     "I_synth_blocked_042"
			number: 42
			state:  "OPEN"
			title:  "Blocked parent issue"
			issueDependenciesSummary: {
				blockedBy:      1
				blocking:       0
				totalBlockedBy: 1
				totalBlocking:  0
			}
		}
		milestone: _sampleGraphQLMilestone
	}
	subIssues:   []
	discussions: []
}, defaultPlanningPolicy, false) & {ok: true, violations: []}

// 9. Blocked sub-issue advancing rejected
_blockedSubIssueAdvancingRejected: validatePlanning({
	milestone:   _samplePlan.milestone
	parentIssue: _samplePlan.parentIssue
	subIssues: [
		{
			parentIssueNumber: 42
			graphqlIssue: {
				id:     "I_synth_blocked_sub_047"
				number: 47
				state:  "OPEN"
				title:  "Blocked sub-issue"
				issueDependenciesSummary: {
					blockedBy:      2
					blocking:       0
					totalBlockedBy: 2
					totalBlocking:  0
				}
			}
		},
	]
	discussions: []
}, defaultPlanningPolicy, true) & {ok: false}

// 10. Nullable goGithubMilestone fields allowed; mismatched goGithubMilestone rejected
_nullGoGithubMilestoneAllowed: validatePlanning({
	milestone: {
		graphqlMilestone: _sampleGraphQLMilestone
		goGithubMilestone: {
			number: null
			state:  null
			title:  null
		}
	}
	parentIssue: {
		graphqlIssue: _samplePlan.parentIssue.graphqlIssue
		goGithubIssue: {
			number: null
			state:  null
		}
		milestone: _sampleGraphQLMilestone
	}
	subIssues:   []
	discussions: []
}, defaultPlanningPolicy, false) & {ok: true, violations: []}

_mismatchedGoGithubMilestoneRejected: validatePlanning({
	milestone: {
		graphqlMilestone: _sampleGraphQLMilestone
		goGithubMilestone: {
			number: 2
			state:  "closed"
			title:  "Wrong title"
		}
	}
	parentIssue: _samplePlan.parentIssue
	subIssues:   []
	discussions: []
}, defaultPlanningPolicy, false) & {ok: false}

// 11. subIssuesSummary.total < len(subIssues) rejected
_subIssuesSummaryTooSmallRejected: validatePlanning({
	milestone: _samplePlan.milestone
	parentIssue: {
		graphqlIssue: {
			id:     "I_synth_parent_042"
			number: 42
			state:  "OPEN"
			title:  "Parent with stale summary"
			subIssuesSummary: {
				total:            0
				completed:        0
				percentCompleted: 0
			}
		}
		milestone: _sampleGraphQLMilestone
	}
	subIssues:   _samplePlan.subIssues
	discussions: []
}, defaultPlanningPolicy, false) & {ok: false}

// 12. Sub-issue matching parent issue number rejected
_subIssueSameNumberAsParentRejected: validatePlanning({
	milestone:   _samplePlan.milestone
	parentIssue: _samplePlan.parentIssue
	subIssues: [
		{
			parentIssueNumber: 42
			graphqlIssue: {
				id:     "I_synth_sub_dup_parent"
				number: 42
				state:  "OPEN"
				title:  "Self-referencing sub-issue"
			}
		},
	]
}, {}, false) & {ok: false}

// 13. Mismatched goGithubIssue parity rejected
_mismatchedGoGithubIssueRejected: validatePlanning({
	milestone: _samplePlan.milestone
	parentIssue: {
		graphqlIssue: _samplePlan.parentIssue.graphqlIssue
		goGithubIssue: {
			number: 999
			state:  "closed"
		}
		milestone: _sampleGraphQLMilestone
	}
}, {}, false) & {ok: false}
