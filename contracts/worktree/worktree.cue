// contracts/worktree/worktree.cue
// Synthetic HEAD:main worktree seed, integration promotion gate, and agy.worktree.seed span contracts.
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package worktree

import (
	"list"
	"github.com/agy-admin/agy-admin-go/contracts/agy"
	"github.com/agy-admin/agy-admin-go/contracts/tree"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/otel_semconv"
)

#WorktreeRole: "integration" | "feature" | "test" | "seed"

#WorktreeStorage: "filesystem" | "memory"

#WorktreeBranch: string & =~"^(integration/main|integration/[a-z0-9][a-z0-9._/-]*|feat/[a-z0-9][a-z0-9._/-]*|fix/[a-z0-9][a-z0-9._/-]*|test/[a-z0-9][a-z0-9._/-]*)$"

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
	worktreePath: string & =~"^/.+" & !~"(^|/)\\.\\.(/|$)"
	locked:       bool
	storage:      *"filesystem" | "memory"
	treeSnapshot: tree.#TreeSnapshot
}

#IntegrationPromotionGate: #{
	sourceBranch:              #WorktreeBranch & !="integration/main"
	integrationBranch:         "integration/main"
	integrationWorktreeLocked: true
	targetBaseBranch:          "main"
	prHeadBranch:              "integration/main"
	prDraft:                   *true | bool
	mergeStrategy:             "no-ff"
	checksPassed:              true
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
	worktreePath: "/srv/worktrees/agy-admin-golang/integration-main"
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
	worktreePath: "/srv/worktrees/agy-admin-golang/integration-main"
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
	worktreePath: "/srv/worktrees/agy-admin-golang/feat-seed-pipeline-contracts"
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
	worktreePath: "/srv/worktrees/agy-admin-golang/feat-seed-pipeline-contracts"
	locked:       false
	storage:      "memory"
	treeSnapshot: _baseTree
}, tree.defaultAgyTreePolicy) & {admitted: true, violations: []}

_validPromotionGate: #IntegrationPromotionGate & {
	sourceBranch:              "feat/seed-pipeline-contracts"
	integrationBranch:         "integration/main"
	integrationWorktreeLocked: true
	targetBaseBranch:          "main"
	prHeadBranch:              "integration/main"
	prDraft:                   true
	mergeStrategy:             "no-ff"
	checksPassed:              true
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
