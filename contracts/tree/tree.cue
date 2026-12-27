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
		"embed.go",
		"go.mod",
		"go.sum",
		"hooks.json",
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

// Self-checks enforced during `cue vet -c ./...`
// Fixture OID (not required to track live HEAD).
_sampleCommit: "d47671b4325f7867d74ac5e9ef49ceb450f9cbf8"

_validTreeCheck: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
	entries: [
		{path: ".envrc", kind: "file", mode: "0644"},
		{path: ".gitattributes", kind: "file", mode: "0644"},
		{path: "agents.md", kind: "file", mode: "0644"},
		{path: "readme.md", kind: "file", mode: "0644"},
		{path: "control-theory-blueprint.md", kind: "file", mode: "0644"},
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

_dotEnvExactRejected: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
	entries: [
		{path: ".env", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_dotEnvLocalRejected: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
	entries: [
		{path: ".env.local", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_nestedDotEnvRejected: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
	entries: [
		{path: "pkg/.env.prod", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_dotEnvDirRejected: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
	entries: [
		{path: ".env/secret", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_uppercaseAgentsRejected: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
	entries: [
		{path: "AGENTS.md", kind: "file"},
	]
}, defaultAgyTreePolicy) & {ok: false}

_omittedFilePrefixesCheck: validateTree({
	repo:      "https://github.com/fatb4f/agy-admin-golang.git"
	ref:       "refs/heads/main"
	commitOID: _sampleCommit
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
	commitOID: _sampleCommit
	entries: [
		{path: "go.mod", kind: "file"},
	]
	untracked: ["contracts/untracked.cue"]
}, defaultAgyTreePolicy) & {ok: false}
