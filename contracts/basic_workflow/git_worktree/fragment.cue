// contracts/basic_workflow/git_worktree/fragment.cue
// Tree snapshot, synthetic HEAD:main worktree seed, integration promotion gate, and worktree topology hygiene contracts.
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package git_worktree

import (
	"list"
	"regexp"
	"strings"
	"github.com/go-git/go-git/v5/plumbing"
)

// ---------------------------------------------------------------------------
// Tree Snapshot & Layout Policy Contracts
// ---------------------------------------------------------------------------

#CommitOID: string & =~"^[0-9a-f]{40}$" & !~"^0{40}$"

#RefName: plumbing.#ReferenceName & =~"^refs/(heads|remotes)/.+"

#RelPath: string & !="" & !~"^/" & !~"/$" & !~"(^|/)\\.\\.(/|$)" & !~"//+"

#EntryKind: "file" | "dir" | "symlink"

#TreeEntry: #{
	path:    #RelPath
	kind:    #EntryKind
	mode?:   string & =~"^[0-7]{4,6}$"
	sha256?: string & =~"^[0-9a-f]{64}$"
}

#TreePolicy: #{
	allowedRoots:          [...string] & [_, ...]
	forbiddenPrefixes:     [...string]
	forbiddenFileNames:    [...string]
	forbiddenFilePrefixes: *[] | [...string]
	requireCleanWorktree:  *true | bool
	requireTrackedOnly:    *true | bool
}

#TreeSnapshot: #{
	repo:         string & !=""
	ref:          #RefName
	commitOID:    #CommitOID
	entries:      [...#TreeEntry]
	untracked:    *[] | [...#RelPath]
	ignoredDirty: *[] | [...#RelPath]
}

#TreeVerdict: #{
	ok:         bool
	violations: [...string]
}

#ValidateTreeFn: func(snap: #TreeSnapshot, policy: #TreePolicy) -> #TreeVerdict

validateTree: #ValidateTreeFn & (func(snap: #TreeSnapshot, policy: #TreePolicy) -> #TreeVerdict: {
	let _rootViolations = [
		for e in snap.entries
		let _root = strings.Split(e.path, "/")[0]
		if !list.Contains(policy.allowedRoots, _root) {
			"disallowed root '\(_root)' at '\(e.path)'"
		},
	]
	let _prefixViolations = [
		for e in snap.entries
		for pref in policy.forbiddenPrefixes
		if strings.HasPrefix(e.path, pref) {
			"forbidden prefix '\(pref)' matched '\(e.path)'"
		},
	]
	let _fileViolations = [
		for e in snap.entries
		let _parts = strings.Split(e.path, "/")
		let _base = _parts[len(_parts)-1]
		if list.Contains(policy.forbiddenFileNames, _base) {
			"forbidden filename '\(_base)' at '\(e.path)'"
		},
	]
	let _filePrefixViolations = [
		for e in snap.entries
		let _parts = strings.Split(e.path, "/")
		let _base = _parts[len(_parts)-1]
		for pref in policy.forbiddenFilePrefixes
		if strings.HasPrefix(_base, pref) {
			"forbidden filename prefix '\(pref)' matched '\(e.path)'"
		},
	]
	let _untrackedViolations = [
		if policy.requireCleanWorktree
		for p in snap.untracked {
			"untracked path present: '\(p)'"
		},
	]
	let _ignoredViolations = [
		if policy.requireCleanWorktree
		for p in snap.ignoredDirty {
			"ignored dirty path present: '\(p)'"
		},
	]
	let _all = list.Concat([
		_rootViolations,
		_prefixViolations,
		_fileViolations,
		_filePrefixViolations,
		_untrackedViolations,
		_ignoredViolations,
	])
	violations: _all
	ok:         len(_all) == 0
})

defaultAgyTreePolicy: #TreePolicy & {
	allowedRoots: [
		".github",
		"agents",
		"assets",
		"cmd",
		"contracts",
		"cue.mod",
		"pkg",
		"rules",
		"scripts",
		"semconv",
		"skills",
		"upstream",
		"workflow",
		"embed.go",
		"go.mod",
		"go.sum",
		"hooks.json",
		"mcp_config.json",
		"plugin.json",
		"tools.go",
		"integrity.cue",
		"justfile",
		// Lowercase casing intentionally matches actual Linux/Git root filenames.
		"agents.md",
		"readme.md",
		"control-theory-blueprint.md",
		"contracts_parity_test.go",
		".envrc",
		".gitattributes",
		".gitignore",
	]
	forbiddenPrefixes: [
		".passage/",
		".ssh/",
		"secrets/",
		".env/",
		"bin/",
		"semconv/dist/",
	]
	forbiddenFileNames: [
		".env",
		"id_rsa",
		"id_ed25519",
		".netrc",
	]
	forbiddenFilePrefixes: [
		".env.",
	]
	requireCleanWorktree: true
	requireTrackedOnly:   true
}

// ---------------------------------------------------------------------------
// Synthetic HEAD:main Worktree Seed, Promotion Gate & Topology Hygiene
// ---------------------------------------------------------------------------

#WorktreeRole: "integration" | "feature" | "test" | "seed"

#WorkerWorktreeRole: "feature" | "test" | "seed"

#TopologyWorktreeRole: "main" | #WorktreeRole

#WorktreeStorage: "filesystem" | "memory"

_worktreeBranchPattern: "^(integration/main|integration/[a-z0-9][a-z0-9._/-]*|feat/[a-z0-9][a-z0-9._/-]*|fix/[a-z0-9][a-z0-9._/-]*|test/[a-z0-9][a-z0-9._/-]*)$"

#WorktreeBranch: string & =~_worktreeBranchPattern

_createdWorktreePathPattern: "^(/(home|Users)/[a-zA-Z0-9._-]+|/root|~)/src/worktrees/[^/].*$"

#WorktreePath: string & =~"^/.+" & !~"(^|/)\\.\\.(/|$)" & !~"//+" & !~"/$"

#CreatedWorktreePath: string & =~_createdWorktreePathPattern & !~"(^|/)\\.\\.(/|$)" & !~"//+" & !~"/$"

#SeedConversationRef: #{
	conversationId: string & !=""
	surface:        "cli" | "desktop"
	projectId?:     string & !=""
	promptDigest:   string & =~"^[0-9a-f]{64}$"
}

#SeedBaseRef:
	"refs/heads/main" |
		"refs/remotes/origin/main" |
		"refs/heads/integration/main" |
		"refs/remotes/origin/integration/main"

#SyntheticHeadSeed: #{
	seedId:       string & =~"^[a-z0-9][a-z0-9_-]{2,63}$"
	conversation: #SeedConversationRef
	repository:   string & =~"^https://github\\.com/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+(\\.git)?$"
	baseRef:      #SeedBaseRef
	baseCommit:   #CommitOID
	targetRole:   #WorktreeRole
	targetBranch: #WorktreeBranch
	worktreePath: #CreatedWorktreePath
	locked:       bool
	storage:      *"filesystem" | "memory"
	treeSnapshot: #TreeSnapshot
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
	headCommit:            #CommitOID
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

#AdmitSeedFn: func(seed: #SyntheticHeadSeed, policy: #TreePolicy) -> #SeedAdmissionVerdict

admitSeed: #AdmitSeedFn & (func(seed: #SyntheticHeadSeed, policy: #TreePolicy) -> #SeedAdmissionVerdict: {
	let _treeRes = validateTree(seed.treeSnapshot, policy)
	let _isMainBase = seed.baseRef == "refs/heads/main" || seed.baseRef == "refs/remotes/origin/main"
	let _isIntegrationBase = seed.baseRef == "refs/heads/integration/main" || seed.baseRef == "refs/remotes/origin/integration/main"
	let _isWorkerRole = seed.targetRole == "feature" || seed.targetRole == "test"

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
		if seed.targetRole == "integration" && !_isMainBase {
			"integration worktree must be seeded from 'refs/heads/main' or 'refs/remotes/origin/main'"
		},
		if seed.targetRole == "seed" && !_isMainBase {
			"seed worktree must be seeded from 'refs/heads/main' or 'refs/remotes/origin/main'"
		},
		if seed.targetRole == "integration" && seed.targetBranch != "integration/main" {
			"integration worktree must target branch 'integration/main'"
		},
		if seed.targetRole == "integration" && !seed.locked {
			"integration/main worktree must be locked"
		},
	]
	let _workerViolations = [
		if _isWorkerRole && !_isIntegrationBase {
			"worker worktree (role '\(seed.targetRole)') must be created from 'refs/heads/integration/main' or 'refs/remotes/origin/integration/main'"
		},
		if _isWorkerRole && seed.targetBranch == "integration/main" {
			"worker worktree (role '\(seed.targetRole)') must not check out 'integration/main' directly"
		},
		if _isWorkerRole && seed.locked {
			"worker worktree (role '\(seed.targetRole)') must not be locked so it can be pruned after merge"
		},
	]
	let _all = list.Concat([
		_treeRes.violations,
		_pinViolations,
		_refViolations,
		_integrationViolations,
		_workerViolations,
	])
	violations: _all
	admitted:   len(_all) == 0
})

// ---------------------------------------------------------------------------
// Self-Checks Enforced During `cue vet -c ./...`
// ---------------------------------------------------------------------------

// Fixture OIDs (not required to track live HEAD).
_sampleTreeCommit:     "d47671b4325f7867d74ac5e9ef49ceb450f9cbf8"
_sampleDigest:         "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
_sampleWorktreeCommit: "596d7b37ce9a49181bf9079a7913a83f6ead2798"

// Tree policy self-checks
_validTreeCheck: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleTreeCommit
	entries: [
		{path: ".github/workflows/ci.yml", kind: "file", mode: "0644"},
		{path: ".envrc", kind: "file", mode: "0644"},
		{path: ".gitattributes", kind: "file", mode: "0644"},
		{path: "agents.md", kind: "file", mode: "0644"},
		{path: "readme.md", kind: "file", mode: "0644"},
		{path: "control-theory-blueprint.md", kind: "file", mode: "0644"},
		{path: "contracts/basic_workflow/git_worktree/fragment.cue", kind: "file", mode: "0644"},
		{path: "go.mod", kind: "file", mode: "0644"},
	]
}, defaultAgyTreePolicy) & {ok: true, violations: []}

_disallowedRootCheck: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleTreeCommit
	entries: [
		{path: "scratch/temp.txt", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_forbiddenPrefixCheck: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleTreeCommit
	entries: [
		{path: "semconv/dist/resolved.yaml", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_dotEnvExactRejected: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleTreeCommit
	entries: [
		{path: ".env", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_dotEnvLocalRejected: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleTreeCommit
	entries: [
		{path: ".env.local", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_nestedDotEnvRejected: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleTreeCommit
	entries: [
		{path: "pkg/.env.prod", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_dotEnvDirRejected: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleTreeCommit
	entries: [
		{path: ".env/secret", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_uppercaseAgentsRejected: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleTreeCommit
	entries: [
		{path: "AGENTS.md", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_omittedFilePrefixesCheck: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleTreeCommit
	entries: [
		{path: "go.mod", kind: "file"},
	]
}, {
	allowedRoots:       ["go.mod"]
	forbiddenPrefixes:  []
	forbiddenFileNames: []
}) & {ok: true, violations: []}

_dirtyTreeCheck: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleTreeCommit
	entries: [
		{path: "go.mod", kind: "file"},
	]
	untracked: ["contracts/untracked.cue"]
}, defaultAgyTreePolicy) & {ok: false}

// Worktree seed & topology self-checks
_baseTree: {
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleWorktreeCommit
	entries: [
		{path: "contracts/basic_workflow/git_worktree/fragment.cue", kind: "file", mode: "0644"},
		{path: "semconv/model/agy.yaml", kind: "file", mode: "0644"},
	]
}

_integrationBaseTree: {
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/integration/main"
	commitOID: _sampleWorktreeCommit
	entries: [
		{path: "contracts/basic_workflow/git_worktree/fragment.cue", kind: "file", mode: "0644"},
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
	baseCommit:   _sampleWorktreeCommit
	targetRole:   "integration"
	targetBranch: "integration/main"
	worktreePath: "/home/dev/src/worktrees/agy-admin-golang/integration-main"
	locked:       true
	storage:      "filesystem"
	treeSnapshot: _baseTree
}, defaultAgyTreePolicy) & {admitted: true, violations: []}

_integrationFromIntegrationRejected: admitSeed({
	seedId: "seed-integration-bad-base"
	conversation: {
		conversationId: "conv-001b"
		surface:        "cli"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/integration/main"
	baseCommit:   _sampleWorktreeCommit
	targetRole:   "integration"
	targetBranch: "integration/main"
	worktreePath: "/home/dev/src/worktrees/agy-admin-golang/integration-main"
	locked:       true
	storage:      "filesystem"
	treeSnapshot: _integrationBaseTree
}, defaultAgyTreePolicy) & {admitted: false}

_unlockedIntegrationRejected: admitSeed({
	seedId: "seed-integration-unlocked"
	conversation: {
		conversationId: "conv-002"
		surface:        "cli"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/main"
	baseCommit:   _sampleWorktreeCommit
	targetRole:   "integration"
	targetBranch: "integration/main"
	worktreePath: "/home/dev/src/worktrees/agy-admin-golang/integration-main"
	locked:       false
	treeSnapshot: _baseTree
}, defaultAgyTreePolicy) & {admitted: false}

_pinMismatchRejected: admitSeed({
	seedId: "seed-pin-mismatch"
	conversation: {
		conversationId: "conv-003"
		surface:        "cli"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/integration/main"
	baseCommit:   "1111111111111111111111111111111111111111"
	targetRole:   "feature"
	targetBranch: "feat/seed-pipeline-contracts"
	worktreePath: "/home/dev/src/worktrees/agy-admin-golang/feat-seed-pipeline-contracts"
	locked:       false
	treeSnapshot: _integrationBaseTree
}, defaultAgyTreePolicy) & {admitted: false}

_workerFromMainRejected: admitSeed({
	seedId: "seed-feature-from-main"
	conversation: {
		conversationId: "conv-003b"
		surface:        "cli"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/main"
	baseCommit:   _sampleWorktreeCommit
	targetRole:   "feature"
	targetBranch: "feat/seed-pipeline-contracts"
	worktreePath: "/home/dev/src/worktrees/agy-admin-golang/feat-seed-pipeline-contracts"
	locked:       false
	treeSnapshot: _baseTree
}, defaultAgyTreePolicy) & {
	admitted: false
	violations: [
		"worker worktree (role 'feature') must be created from 'refs/heads/integration/main' or 'refs/remotes/origin/integration/main'",
	]
}

_lockedWorkerSeedRejected: admitSeed({
	seedId: "seed-feature-locked"
	conversation: {
		conversationId: "conv-003c"
		surface:        "cli"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/integration/main"
	baseCommit:   _sampleWorktreeCommit
	targetRole:   "feature"
	targetBranch: "feat/seed-pipeline-contracts"
	worktreePath: "/home/dev/src/worktrees/agy-admin-golang/feat-seed-pipeline-contracts"
	locked:       true
	treeSnapshot: _integrationBaseTree
}, defaultAgyTreePolicy) & {admitted: false}

_validFeatureSeed: admitSeed({
	seedId: "seed-feature-001"
	conversation: {
		conversationId: "conv-004"
		surface:        "desktop"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/integration/main"
	baseCommit:   _sampleWorktreeCommit
	targetRole:   "feature"
	targetBranch: "feat/seed-pipeline-contracts"
	worktreePath: "/home/dev/src/worktrees/agy-admin-golang/feat-seed-pipeline-contracts"
	locked:       false
	storage:      "memory"
	treeSnapshot: _integrationBaseTree
}, defaultAgyTreePolicy) & {admitted: true, violations: []}

_tildeSeedPathValid: admitSeed({
	seedId: "seed-feature-tilde"
	conversation: {
		conversationId: "conv-005"
		surface:        "cli"
		promptDigest:   _sampleDigest
	}
	repository:   "https://github.com/fatb4f/agy-admin-golang.git"
	baseRef:      "refs/heads/integration/main"
	baseCommit:   _sampleWorktreeCommit
	targetRole:   "feature"
	targetBranch: "feat/tilde-worktree-root"
	worktreePath: "~/src/worktrees/agy-admin-golang/feat-tilde"
	locked:       false
	storage:      "filesystem"
	treeSnapshot: _integrationBaseTree
}, defaultAgyTreePolicy) & {admitted: true, violations: []}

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
			headCommit: _sampleWorktreeCommit
			locked:     false
			clean:      true
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleWorktreeCommit
			locked:     true
			clean:      true
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/feat-worktree-prune-contract"
			role:       "feature"
			branch:     "feat/worktree-prune-contract"
			headCommit: _sampleWorktreeCommit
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
			headCommit: _sampleWorktreeCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleWorktreeCommit
			locked:     true
		},
		{
			path:                  "/home/dev/src/worktrees/agy-admin-golang/feat-stale-worker"
			role:                  "feature"
			branch:                "feat/stale-worker"
			headCommit:            _sampleWorktreeCommit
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
			headCommit: _sampleWorktreeCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleWorktreeCommit
			locked:     true
		},
		{
			path:           "/home/dev/src/worktrees/agy-admin-golang/feat-merged-main"
			role:           "feature"
			branch:         "feat/merged-main"
			headCommit:     _sampleWorktreeCommit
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
			headCommit: _sampleWorktreeCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleWorktreeCommit
			locked:     true
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/compositor-display-bindings"
			role:       "feature"
			branch:     "compositor_display_bindings"
			headCommit: _sampleWorktreeCommit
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
			headCommit: _sampleWorktreeCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleWorktreeCommit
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
			headCommit: _sampleWorktreeCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleWorktreeCommit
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
			headCommit: _sampleWorktreeCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleWorktreeCommit
			locked:     true
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/feat-gone"
			role:       "feature"
			branch:     "feat/gone"
			headCommit: _sampleWorktreeCommit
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
			headCommit: _sampleWorktreeCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleWorktreeCommit
			locked:     true
		},
		{
			path:       "/home/dev/src/worktrees/agy-admin-golang/feat-locked-worker"
			role:       "feature"
			branch:     "feat/locked-worker"
			headCommit: _sampleWorktreeCommit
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
			headCommit: _sampleWorktreeCommit
			locked:     false
		},
		{
			path:       "/home/dev/src/agy-admin-golang-worktrees/integration-main"
			role:       "integration"
			branch:     "integration/main"
			headCommit: _sampleWorktreeCommit
			locked:     true
		},
		{
			path:       "/srv/worktrees/agy-admin-golang/feat-outside"
			role:       "feature"
			branch:     "feat/outside"
			headCommit: _sampleWorktreeCommit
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
