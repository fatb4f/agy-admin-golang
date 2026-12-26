// contracts/tree/tree.cue
// Tree snapshot & layout policy contracts for the conversation -> synthetic HEAD:main seed pipeline.
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package tree

import (
	"list"
	"strings"
	"github.com/go-git/go-git/v5/plumbing"
)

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
	allowedRoots:         [...string] & [_, ...]
	forbiddenPrefixes:    [...string]
	forbiddenFileNames:   [...string]
	requireCleanWorktree: *true | bool
	requireTrackedOnly:   *true | bool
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
		_untrackedViolations,
		_ignoredViolations,
	])
	violations: _all
	ok:         len(_all) == 0
})

defaultAgyTreePolicy: #TreePolicy & {
	allowedRoots: [
		"contracts",
		"cue.mod",
		"pkg",
		"scripts",
		"semconv",
		"upstream",
		"go.mod",
		"go.sum",
		"tools.go",
		"integrity.cue",
		"justfile",
		"agents.md",
		"readme.md",
		"control-theory-blueprint.md",
		"contracts_parity_test.go",
		".envrc",
		".gitignore",
	]
	forbiddenPrefixes: [
		".passage/",
		".ssh/",
		"secrets/",
		".env",
		"semconv/dist/",
	]
	forbiddenFileNames: [
		"id_rsa",
		"id_ed25519",
		".netrc",
	]
	requireCleanWorktree: true
	requireTrackedOnly:   true
}

// Self-checks enforced during `cue vet -c ./...`
_sampleCommit: "596d7b37ce9a49181bf9079a7913a83f6ead2798"

_validTreeCheck: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
	entries: [
		{path: "contracts/tree/tree.cue", kind: "file", mode: "0644"},
		{path: "go.mod", kind: "file", mode: "0644"},
	]
}, defaultAgyTreePolicy) & {ok: true, violations: []}

_disallowedRootCheck: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
	entries: [
		{path: "scratch/temp.txt", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_forbiddenPrefixCheck: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
	entries: [
		{path: "semconv/dist/resolved.yaml", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_dirtyTreeCheck: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
	entries: [
		{path: "go.mod", kind: "file"},
	]
	untracked: ["contracts/untracked.cue"]
}, defaultAgyTreePolicy) & {ok: false}
