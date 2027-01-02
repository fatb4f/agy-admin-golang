// contracts/upstream/toolchain_contracts.cue
// Experiment-free CUE v0.19.0 contracts for uv 0.14.0, just 1.59.0-1.60.0, and xonsh 0.25.0.
// Enforces closed recipe attributes and exactly one [group(...)] and one [script(...)] per router recipe.
package upstream

import "list"

// #UvPolicy enforces deterministic system Python discovery (avoiding cpython-3.15.3 libedit crash in xonsh 0.25.0).
#UvPolicy: {
	python_preference: "only-system"
	python_downloads:  "never" | "manual"
	pep723_required:   bool | *false
	workspace?: {
		members!: [...string]
		exclude?: [...string]
	}
}

#JustShell: {
	command:   string & !=""
	arguments: [...string]
}

#ScriptInterpreter: {
	command:   "uv"
	arguments: ["run", "--python-preference", "only-system", "--with", =~"^xonsh>=0\\.25", "xonsh", "--no-rc", ...]
}

// Closed recipe attribute union (no top-type wildcard, no bare "script" string bypass).
#KnownRecipeAttr:
	"no-cd" | "no-exit-message" | "no-quiet" | "positional-arguments" |
		"private" | "unix" | "linux" | "macos" | "windows" |
		{group: "readonly" | "mutating"} |
		{script: #ScriptInterpreter} |
		{doc: string} |
		{confirm: string} |
		{working_directory: string} |
		{arg: _} |
		{metadata: _}

#JustRecipe: {
	name:       string
	namepath:   string | null
	private:    bool
	doc:        string | null
	attributes: [...#KnownRecipeAttr]
	...
}

// #WorkflowRouterRecipe enforces exactly one group (readonly XOR mutating) and exactly one pinned xonsh script.
// Guards against just 1.59.0 allowing duplicate [group(...)] attributes on a single recipe.
#WorkflowRouterRecipe: {
	#JustRecipe
	attributes: list.MinItems(2) & [...#KnownRecipeAttr]
	if len(attributes) > 0 {
		_groups:  [for a in attributes if (a & {group: _}) != _|_ {a}] & [_]
		_scripts: [for a in attributes if (a & {script: _}) != _|_ {a}] & [_]
	}
}

// #JustDumpModule models `just --dump --dump-format json` (just 1.59.0 / 1.60.0).
#JustDumpModule: {
	source:      string
	module_path: string
	first:       string | null
	doc:         string | null
	groups:      [...string]
	unexports:   [...string]
	settings: {
		dotenv_load:     bool
		dotenv_required: bool
		dotenv_path:     null | (string & =~"^[^~]")
		shell:           null | #JustShell
		...
	}
	recipes: [string]: #JustRecipe
	modules: [string]: #JustDumpModule
	...
}

// Strict specialization for workflow router justfiles (forbids global `set shell`).
#WorkflowRouterJustModule: #JustDumpModule & {
	settings: {
		dotenv_load:     true
		dotenv_required: true
		dotenv_path:     string & =~"^[^~]"
		shell:           null
	}
	recipes: [string]: #WorkflowRouterRecipe
}
