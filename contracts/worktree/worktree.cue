// contracts/worktree/worktree.cue
// Synthetic HEAD:main worktree seed, integration promotion gate, and agy.worktree.seed span contracts.
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package worktree

import (
	"list"
	"regexp"
	"github.com/agy-admin/agy-admin-go/contracts/agy"
	"github.com/agy-admin/agy-admin-go/contracts/tree"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/otel_semconv"
)

#WorktreeRole: "integration" | "feature" | "test" | "seed"

#WorkerWorktreeRole: "feature" | "test" | "seed"

#TopologyWorktreeRole: "main" | #WorktreeRole

#WorktreeStorage: "filesystem" | "memory"

_worktreeBranchPattern: "^(integration/main|integration/[a-z0-9][a-z0-9._/-]*|feat/[a-z0-9][a-z0-9._/-]*|fix/[a-z0-9][a-z0-9._/-]*|test/[a-z0-9][a-z0-9._/-]*)$"

#WorktreeBranch: string & =~_worktreeBranchPattern

_createdWorktreePathPattern: "^(/(home|Users)/[a-zA-Z0-9._-]+|/root|~)/src/worktrees/[^/].*$"

#WorktreePath: string & =~"^/.+" & !~"(^|/)\\.\\.(/|$)" & !~"//+" & !~"/$"

#CreatedWorktreePath: string & =~_createdWorktreePathPattern & !~"(^|/)\\.\\.(/|$)" & !~"//+" & !~"/$"

#ConversationRef: #{
	conversationId: string & !=""
	surface:        agy.#Surface
	projectId?:     string & !=""
	promptDigest:   string & =~"^[0-9a-f]{64}$"
}

#SyntheticHeadSeed: #{
	seedId:       string & =~"^[a-z0-9][a-z0-9_-]{2,63}$"
	conversation: #ConversationRef
	repository:   string & =~"^https://github\\.com/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+(\\.git)?$"
	baseRef:      "refs/heads/main" | "refs/remotes/origin/main"
	baseCommit:   tree.#CommitOID
	targetRole:   #WorktreeRole
	targetBranch: #WorktreeBranch
	worktreePath: #CreatedWorktreePath
	locked:       bool
	storage:      *"filesystem" | "memory"
	treeSnapshot: tree.#TreeSnapshot
}

#IntegrationPromotionGate: #{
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

#WorktreeEntry: #{
	path:                  #WorktreePath
	role:                  #TopologyWorktreeRole
	branch:                string & !=""
	headCommit:            tree.#CommitOID
	locked:                bool
	prunable:              *false | bool
	clean:                 *true | bool
	mergedIntoIntegration: *false | bool
	mergedIntoMain:        *false | bool
}

#WorktreeHygienePolicy: #{
	requireLockedIntegrationWorktree: *true | bool
	pruneMergedWorkerWorktrees:       *true | bool
	forbidLockedWorkerWorktrees:      *true | bool
	forbidPrunableWorktrees:          *true | bool
	requireCleanWorktrees:            *true | bool
	requireValidBranchNames:          *true | bool
	requireCreatedWorktreeRoot:       *true | bool
}

#WorktreeTopologySnapshot: #{
	repository:        string & =~"^https://github\\.com/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+(\\.git)?$"
	integrationBranch: *"integration/main" | "integration/main"
	worktrees:         [...#WorktreeEntry]
}

#WorktreeHygieneVerdict: #{
	ok:         bool
	violations: [...string]
}

#ValidateWorktreeTopologyFn: func(snap: #WorktreeTopologySnapshot, policy: #WorktreeHygienePolicy) -> #WorktreeHygieneVerdict

validateWorktreeTopology: #ValidateWorktreeTopologyFn & (func(snap: #WorktreeTopologySnapshot, policy: #WorktreeHygienePolicy) -> #WorktreeHygieneVerdict: {
	let _integrationEntries = [
		for w in snap.worktrees
		if w.role == "integration" {
			w
		},
	]
	let _integrationCountViolations = [
		if policy.requireLockedIntegrationWorktree && len(_integrationEntries) == 0 {
			"missing required locked integration/main worktree"
		},
		if policy.requireLockedIntegrationWorktree && len(_integrationEntries) > 1 {
			"expected exactly 1 integration worktree, got \(len(_integrationEntries))"
		},
	]
	let _integrationEntryViolations = [
		for w in snap.worktrees
		if w.role == "integration" && w.branch != snap.integrationBranch {
			"integration worktree '\(w.path)' must target branch '\(snap.integrationBranch)', got '\(w.branch)'"
		},
		for w in snap.worktrees
		if w.role == "integration" && !w.locked {
			"integration/main worktree must be locked"
		},
	]
	let _mainEntryViolations = [
		for w in snap.worktrees
		if w.role == "main" && w.branch != "main" {
			"main worktree '\(w.path)' must target branch 'main', got '\(w.branch)'"
		},
	]
	let _workerViolations = [
		for w in snap.worktrees
		if w.role != "main" && w.role != "integration" && policy.pruneMergedWorkerWorktrees && (w.mergedIntoIntegration || w.mergedIntoMain) {
			"merged worker worktree '\(w.path)' (branch '\(w.branch)') must be pruned immediately after merge into integration/main"
		},
		for w in snap.worktrees
		if w.role != "main" && w.role != "integration" && (w.branch == "main" || w.branch == snap.integrationBranch) {
			"worker worktree '\(w.path)' (role '\(w.role)') must not check out '\(w.branch)'"
		},
		for w in snap.worktrees
		if w.role != "main" && w.role != "integration" && policy.requireValidBranchNames && !regexp.Match(_worktreeBranchPattern, w.branch) {
			"worker worktree '\(w.path)' branch '\(w.branch)' does not match allowed worktree branch pattern"
		},
		for w in snap.worktrees
		if w.role != "main" && w.role != "integration" && policy.forbidLockedWorkerWorktrees && w.locked {
			"worker worktree '\(w.path)' (branch '\(w.branch)') must not be locked"
		},
	]
	let _globalWorktreeViolations = [
		for w in snap.worktrees
		if policy.requireCreatedWorktreeRoot && w.role != "main" && !regexp.Match(_createdWorktreePathPattern, w.path) {
			"worktree '\(w.path)' (role '\(w.role)') must be located under '~/src/worktrees/*'"
		},
		for w in snap.worktrees
		if policy.forbidPrunableWorktrees && w.prunable {
			"worktree '\(w.path)' is prunable and must be pruned via 'git worktree prune'"
		},
		for w in snap.worktrees
		if policy.requireCleanWorktrees && !w.clean {
			"worktree '\(w.path)' (branch '\(w.branch)') is dirty and must be clean"
		},
	]
	let _all = list.Concat([
		_integrationCountViolations,
		_integrationEntryViolations,
		_mainEntryViolations,
		_workerViolations,
		_globalWorktreeViolations,
	])
	violations: _all
	ok:         len(_all) == 0
})

defaultWorktreeHygienePolicy: #WorktreeHygienePolicy & {
	requireLockedIntegrationWorktree: true
	pruneMergedWorkerWorktrees:       true
	forbidLockedWorkerWorktrees:      true
	forbidPrunableWorktrees:          true
	requireCleanWorktrees:            true
	requireValidBranchNames:          true
	requireCreatedWorktreeRoot:       true
}

#SeedAdmissionVerdict: #{
	admitted:   bool
	violations: [...string]
}

#AdmitSeedFn: func(seed: #SyntheticHeadSeed, policy: tree.#TreePolicy) -> #SeedAdmissionVerdict

admitSeed: #AdmitSeedFn & (func(seed: #SyntheticHeadSeed, policy: tree.#TreePolicy) -> #SeedAdmissionVerdict: {
	let _treeRes = tree.validateTree(seed.treeSnapshot, policy)
	let _pinViolations = [
		if seed.treeSnapshot.commitOID != seed.baseCommit {
			"treeSnapshot.commitOID does not match pinned baseCommit"
		},
	]
	let _refViolations = [
		if seed.treeSnapshot.ref != seed.baseRef {
			"treeSnapshot.ref does not match declared baseRef"
		},
	]
	let _integrationViolations = [
		if seed.targetRole == "integration" && seed.targetBranch != "integration/main" {
			"integration worktree must target branch 'integration/main'"
		},
		if seed.targetRole == "integration" && !seed.locked {
			"integration/main worktree must be locked"
		},
	]
	let _featureViolations = [
		if seed.targetRole == "feature" && seed.targetBranch == "integration/main" {
			"feature worktree must not check out 'integration/main' directly"
		},
	]
	let _all = list.Concat([
		_treeRes.violations,
		_pinViolations,
		_refViolations,
		_integrationViolations,
		_featureViolations,
	])
	violations: _all
	admitted:   len(_all) == 0
})

// Concrete span contract bound to Weaver-generated agy.worktree.seed V2 semconv
#WorktreeSeedSpan: otel_semconv.#SpanSpec."agy.worktree.seed" & {
	spanName: string & !=""
	attributes: {
		"agy.surface":                    agy.#Surface
		"agy.conversation.id":            string & !=""
		"agy.conversation.prompt_digest": string & =~"^[0-9a-f]{64}$"
		"agy.worktree.seed_id":           string & !=""
		"agy.worktree.role":              #WorktreeRole
		"agy.worktree.branch":            #WorktreeBranch
		"agy.worktree.base_commit":       tree.#CommitOID
		"agy.worktree.locked":            bool
	}
	_valid: agy.#ValidateSpanExport(attributes, true)
	_valid: true
}

// Self-checks enforced during `cue vet -c ./...`
_sampleDigest: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
_sampleCommit: "596d7b37ce9a49181bf9079a7913a83f6ead2798"

_baseTree: {
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
	entries: [
		{path: "contracts/worktree/worktree.cue", kind: "file", mode: "0644"},
		{path: "semconv/model/agy.yaml", kind: "file", mode: "0644"},
	]
}

_validIntegrationSeed: admitSeed({
	seedId: "seed-integration-main"
	conversation: {
		conversationId: "conv-001"
		surface:        "desktop"
		projectId:      "agy-admin-golang"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/main"
	baseCommit:   _sampleCommit
	targetRole:   "integration"
	targetBranch: "integration/main"
	worktreePath: "/home/dev/src/worktrees/agy-admin-golang/integration-main"
	locked:       true
	storage:      "filesystem"
	treeSnapshot: _baseTree
}, tree.defaultAgyTreePolicy) & {admitted: true, violations: []}

_unlockedIntegrationRejected: admitSeed({
	seedId: "seed-integration-unlocked"
	conversation: {
		conversationId: "conv-002"
		surface:        "cli"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/main"
	baseCommit:   _sampleCommit
	targetRole:   "integration"
	targetBranch: "integration/main"
	worktreePath: "/home/dev/src/worktrees/agy-admin-golang/integration-main"
	locked:       false
	treeSnapshot: _baseTree
}, tree.defaultAgyTreePolicy) & {admitted: false}

_pinMismatchRejected: admitSeed({
	seedId: "seed-pin-mismatch"
	conversation: {
		conversationId: "conv-003"
		surface:        "cli"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/main"
	baseCommit:   "1111111111111111111111111111111111111111"
	targetRole:   "feature"
	targetBranch: "feat/seed-pipeline-contracts"
	worktreePath: "/home/dev/src/worktrees/agy-admin-golang/feat-seed-pipeline-contracts"
	locked:       false
	treeSnapshot: _baseTree
}, tree.defaultAgyTreePolicy) & {admitted: false}

_validFeatureSeed: admitSeed({
	seedId: "seed-feature-001"
	conversation: {
		conversationId: "conv-004"
		surface:        "desktop"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/main"
	baseCommit:   _sampleCommit
	targetRole:   "feature"
	targetBranch: "feat/seed-pipeline-contracts"
	worktreePath: "/home/dev/src/worktrees/agy-admin-golang/feat-seed-pipeline-contracts"
	locked:       false
	storage:      "memory"
	treeSnapshot: _baseTree
}, tree.defaultAgyTreePolicy) & {admitted: true, violations: []}

_tildeSeedPathValid: admitSeed({
	seedId: "seed-feature-tilde"
	conversation: {
		conversationId: "conv-005"
		surface:        "cli"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/main"
	baseCommit:   _sampleCommit
	targetRole:   "feature"
	targetBranch: "feat/tilde-worktree-root"
	worktreePath: "~/src/worktrees/agy-admin-golang/feat-tilde"
	locked:       false
	storage:      "filesystem"
	treeSnapshot: _baseTree
}, tree.defaultAgyTreePolicy) & {admitted: true, violations: []}

_validPromotionGate: #IntegrationPromotionGate & {
	sourceBranch:              "feat/seed-pipeline-contracts"
	integrationBranch:         "integration/main"
	integrationWorktreeLocked: true
	sourceWorktreePruned:      true
	targetBaseBranch:          "main"
	prHeadBranch:              "integration/main"
	prDraft:                   true
	mergeStrategy:             "no-ff"
	checksPassed:              true
}

_validTopologyCheck: validateWorktreeTopology({
	repository:        "https://github.com/fatb4f/agy-admin-golang.git"
	integrationBranch: "integration/main"
	worktrees: [
		{
			path:       "/srv/repos/agy-admin-golang"
			role:       "main"
			branch:     "main"
			headCommit: _sampleCommit
			locked:     false
			clean:      true
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleCommit
			locked:     true
			clean:      true
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/feat-worktree-prune-contract"
			role:       "feature"
			branch:     "feat/worktree-prune-contract"
			headCommit: _sampleCommit
			locked:     false
			clean:      true
		},
	]
}, defaultWorktreeHygienePolicy) & {ok: true, violations: []}

_unprunedMergedWorkerRejected: validateWorktreeTopology({
	repository:        "https://github.com/fatb4f/agy-admin-golang.git"
	integrationBranch: "integration/main"
	worktrees: [
		{
			path:       "/srv/repos/agy-admin-golang"
			role:       "main"
			branch:     "main"
			headCommit: _sampleCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleCommit
			locked:     true
		},
		{
			path:                  "/home/dev/src/worktrees/agy-admin-golang/feat-stale-worker"
			role:                  "feature"
			branch:                "feat/stale-worker"
			headCommit:            _sampleCommit
			locked:                false
			mergedIntoIntegration: true
		},
	]
}, defaultWorktreeHygienePolicy) & {
	ok: false
	violations: [
		"merged worker worktree '/home/dev/src/worktrees/agy-admin-golang/feat-stale-worker' (branch 'feat/stale-worker') must be pruned immediately after merge into integration/main",
	]
}

_unprunedMergedMainWorkerRejected: validateWorktreeTopology({
	repository:        "https://github.com/fatb4f/agy-admin-golang.git"
	integrationBranch: "integration/main"
	worktrees: [
		{
			path:       "/srv/repos/agy-admin-golang"
			role:       "main"
			branch:     "main"
			headCommit: _sampleCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleCommit
			locked:     true
		},
		{
			path:           "/home/dev/src/worktrees/agy-admin-golang/feat-merged-main"
			role:           "feature"
			branch:         "feat/merged-main"
			headCommit:     _sampleCommit
			locked:         false
			mergedIntoMain: true
		},
	]
}, defaultWorktreeHygienePolicy) & {
	ok: false
	violations: [
		"merged worker worktree '/home/dev/src/worktrees/agy-admin-golang/feat-merged-main' (branch 'feat/merged-main') must be pruned immediately after merge into integration/main",
	]
}

_invalidWorkerBranchRejected: validateWorktreeTopology({
	repository:        "https://github.com/fatb4f/agy-admin-golang.git"
	integrationBranch: "integration/main"
	worktrees: [
		{
			path:       "/srv/repos/agy-admin-golang"
			role:       "main"
			branch:     "main"
			headCommit: _sampleCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleCommit
			locked:     true
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/compositor-display-bindings"
			role:       "feature"
			branch:     "compositor_display_bindings"
			headCommit: _sampleCommit
			locked:     false
		},
	]
}, defaultWorktreeHygienePolicy) & {ok: false}

_unlockedIntegrationTopologyRejected: validateWorktreeTopology({
	repository:        "https://github.com/fatb4f/agy-admin-golang.git"
	integrationBranch: "integration/main"
	worktrees: [
		{
			path:       "/srv/repos/agy-admin-golang"
			role:       "main"
			branch:     "main"
			headCommit: _sampleCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleCommit
			locked:     false
		},
	]
}, defaultWorktreeHygienePolicy) & {
	ok: false
	violations: [
		"integration/main worktree must be locked",
	]
}

_dirtyIntegrationTopologyRejected: validateWorktreeTopology({
	repository:        "https://github.com/fatb4f/agy-admin-golang.git"
	integrationBranch: "integration/main"
	worktrees: [
		{
			path:       "/srv/repos/agy-admin-golang"
			role:       "main"
			branch:     "main"
			headCommit: _sampleCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleCommit
			locked:     true
			clean:      false
		},
	]
}, defaultWorktreeHygienePolicy) & {ok: false}

_prunableWorktreeRejected: validateWorktreeTopology({
	repository:        "https://github.com/fatb4f/agy-admin-golang.git"
	integrationBranch: "integration/main"
	worktrees: [
		{
			path:       "/srv/repos/agy-admin-golang"
			role:       "main"
			branch:     "main"
			headCommit: _sampleCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleCommit
			locked:     true
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/feat-gone"
			role:       "feature"
			branch:     "feat/gone"
			headCommit: _sampleCommit
			locked:     false
			prunable:   true
		},
	]
}, defaultWorktreeHygienePolicy) & {ok: false}

_lockedWorkerWorktreeRejected: validateWorktreeTopology({
	repository:        "https://github.com/fatb4f/agy-admin-golang.git"
	integrationBranch: "integration/main"
	worktrees: [
		{
			path:       "/srv/repos/agy-admin-golang"
			role:       "main"
			branch:     "main"
			headCommit: _sampleCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleCommit
			locked:     true
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/feat-locked-worker"
			role:       "feature"
			branch:     "feat/locked-worker"
			headCommit: _sampleCommit
			locked:     true
		},
	]
}, defaultWorktreeHygienePolicy) & {ok: false}

_outsideWorktreeRootRejected: validateWorktreeTopology({
	repository:        "https://github.com/fatb4f/agy-admin-golang.git"
	integrationBranch: "integration/main"
	worktrees: [
		{
			path:       "/srv/repos/agy-admin-golang"
			role:       "main"
			branch:     "main"
			headCommit: _sampleCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/agy-admin-golang-worktrees/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleCommit
			locked:     true
		},
		{
			path:       "/srv/worktrees/agy-admin-golang/feat-outside"
			role:       "feature"
			branch:     "feat/outside"
			headCommit: _sampleCommit
			locked:     false
		},
	]
}, defaultWorktreeHygienePolicy) & {
	ok: false
	violations: [
		"worktree '/home/dev/src/agy-admin-golang-worktrees/integration-main' (role 'integration') must be located under '~/src/worktrees/*'",
		"worktree '/srv/worktrees/agy-admin-golang/feat-outside' (role 'feature') must be located under '~/src/worktrees/*'",
	]
}

_validWorktreeSeedSpan: #WorktreeSeedSpan & {
	spanName: "agy.worktree.seed seed-integration-main"
	attributes: {
		"agy.surface":                    "desktop"
		"agy.conversation.id":            "conv-001"
		"agy.conversation.prompt_digest": _sampleDigest
		"agy.worktree.seed_id":           "seed-integration-main"
		"agy.worktree.role":              "integration"
		"agy.worktree.branch":            "integration/main"
		"agy.worktree.base_commit":       _sampleCommit
		"agy.worktree.locked":            true
		"agy.worktree.storage":           "filesystem"
	}
}
