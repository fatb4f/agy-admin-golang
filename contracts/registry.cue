// contracts/registry.cue — agy-admin-golang Stack Registry (v0.0.5)

// Changes from v0.0.4:

//   - Bumped `schemaVersion` to "v0.0.5"

//   - Added `"weaver_package"` to `#IngestionTool` for cached Weaver registry artifacts

//   - Aligned `otel_semconv` ref to `v1.46.0` (matching `semantic-conventions-genai`'s dependency baseline)

//   - Updated `weaver` bridge notes to use `weaver registry check|package|generate` (replacing deprecated `resolve`)

//   - Stripped Markdown link syntax from `repo` and `url` fields in `genai`, `agy_cli`, and `agy_desktop`

//

// CUE v0.18.1 alignment fixes:

//   - Added `"manual_capture"` to `#SchemaFormat`

//   - Removed `"embed"` from `#CueExperiment` and `cueExperiments` (global & stable since v0.14.0)

//   - Updated `moduleRoot` to `"github.com/agy-admin/agy-admin-go@v0"` and made `localRoot` optional

//   - Migrated `#StackRegistry.domains` pattern constraint alias to aliasv2 `[#DomainID]~(ID, _)`

//   - Moved `_domainCount` assertion out of `#StackRegistry` to top-level against concrete `registry`

//   - Split `_jsonSchemaRefs` guard into chained `if` clauses for omitted optional `u.url`

//   - Pinned `ref` on `otel_weaver`, `otel_weaver_packages`, and `otel_semconv_genai`; updated notes to `semconv/model/manifest.yaml`

package contracts

import "strings"

// ---------------------------------------------------------------------------

// Core Schema Primitives

// ---------------------------------------------------------------------------

#DomainID:
	"git" |

		"github" |

		"gh" |

		"cue" |

		"cue_go_api" |

		"otel" |

		"weaver" |

		"genai" |

		"agy_cli" |

		"agy_desktop"

#SchemaFormat:
	"go_types" |

		"openapi_json" |

		"graphql_sdl" |

		"graphql_introspection" |

		"json_schema" |

		"weaver_yaml" |

		"cli_json" |

		"manual_capture"

#IngestionTool:
	"cue_get_go" |

		"cue_import_openapi" |

		"cue_import_jsonschema" |

		"cue_import_yaml" |

		"graphql_json_schema" |

		"weaver_package" |

		"weaver_generate" |

		"manual_capture"

#CueExperiment: "functions" | "openlists" | "try" | "shortcircuit"

#RustRunner: "rust-script" | "cargo-script"

#RepoURL: =~"^https://github\\.com/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+(\\.git)?$"

#GoModPath: =~"^[a-z0-9.-]+\\.[a-z]{2,}/[a-zA-Z0-9_./-]+$"

#CueGenDir: =~"^cue\\.mod/gen/.+"

#UpstreamSource: {

	id: string & =~"^[a-z0-9_]+$"

	repo?: #RepoURL

	ref?: string & !=""

	format: #SchemaFormat

	runner?: #RustRunner

	url?: =~"^https://.+"

	notes?: string

}

#GoProjection: {

	modPath: #GoModPath

	version: string & =~"^v\\d+\\.\\d+\\.\\d+"

	subPackages: [...string] & [_, ...]

	ingestVia: #IngestionTool

	targetDir: #CueGenDir

}

#DomainSpec: {

	id: #DomainID

	role: string & !=""

	contractDirs: [...=~"^contracts/(common|agy|upstream|brain_workflow|basic_workflow(/(conversation|planning|git_worktree|pull_request|ci_checks|telemetry))?)$"]

	upstreams: [...#UpstreamSource] & [_, ...]

	projections: [...#GoProjection]

}

// ---------------------------------------------------------------------------

// Unified Registry Instance: agy-admin-golang (v0.0.5)

// ---------------------------------------------------------------------------

#StackRegistry: {

	schemaVersion: "v0.0.5"

	moduleRoot: "github.com/agy-admin/agy-admin-go@v0"

	localRoot?: string

	cueVersion: "v0.19.*"

	cueExperiments: [...#CueExperiment]

	domains: [#DomainID]~(ID,_): #DomainSpec & {

		id: ID

		projections: [...{

			targetDir: =~"^cue\\.mod/gen/.+"

		}]

	}

}

registry: #StackRegistry & {

	cueExperiments: ["functions", "openlists", "try", "shortcircuit"]

	domains: {

		git: {

			role: "Local repository, tree, worktree, branch, and commit operations"

			contractDirs: ["contracts/basic_workflow/git_worktree"]

			upstreams: [

				{

					id: "go_git_v5"

					repo: "https://github.com/go-git/go-git"

					format: "go_types"

					notes: "Primary local Git engine (CloneOptions, CheckoutOptions, CommitOptions, Worktree.Status)"

				},

				{

					id: "x_tools_vcs"

					repo: "https://github.com/golang/tools"

					format: "go_types"

					url: "https://pkg.go.dev/golang.org/x/tools/go/vcs"

					notes: "Reference VCS repo/import-path resolution types"

				},

				{

					id: "masterminds_vcs"

					repo: "https://github.com/Masterminds/vcs"

					format: "go_types"

					notes: "Reference multi-VCS interface"

				},

				{

					id: "sourcegraph_go_vcs"

					repo: "https://github.com/sourcegraph/go-vcs"

					format: "go_types"

					notes: "Reference read-only VCS abstraction"

				},

			]

			projections: [

				{

					modPath: "github.com/go-git/go-git/v5"

					version: "v5.13.0"

					subPackages: [

						"github.com/go-git/go-git/v5",

						"github.com/go-git/go-git/v5/plumbing",

						"github.com/go-git/go-git/v5/storage/memory",

					]

					ingestVia: "cue_get_go"

					targetDir: "cue.mod/gen/github.com/go-git/go-git/v5"

				},

			]

		}

		github: {

			role: "GitHub REST & GraphQL APIs (Discussions, Milestones, Issues, Sub-Issues, PRs, Checks)"

			contractDirs: [
				"contracts/basic_workflow/planning",
				"contracts/basic_workflow/pull_request",
				"contracts/basic_workflow/ci_checks",
			]

			upstreams: [

				{

					id: "github_rest_openapi"

					repo: "https://github.com/github/rest-api-description"

					ref: "969698b2f8d0d511d3ed208a3868d0772d4f5df6"

					format: "openapi_json"

					url: "https://raw.githubusercontent.com/github/rest-api-description/969698b2f8d0d511d3ed208a3868d0772d4f5df6/descriptions/api.github.com/api.github.com.json"

					notes: "Pinned commit (non-deref preserves $ref; upstream deref moved to descriptions/api.github.com/dereferenced/); filtered with transitive $ref closure via scripts/sync_github_api.sh + cue import openapi into cue.mod/gen/github_api/rest/openapi_gen.cue"

				},

				{

					id: "github_graphql_sdl"

					repo: "https://github.com/octokit/graphql-schema"

					format: "graphql_introspection"

					notes: "Fetched via `gh api graphql` introspection via scripts/sync_github_api.sh (inline introspection-to-CUE fallback when graphql-json-schema is absent) into cue.mod/gen/github_api/graphql/schema_gen.cue"

				},

				{

					id: "google_go_github"

					repo: "https://github.com/google/go-github"

					format: "go_types"

				},

				{

					id: "shurcool_githubv4"

					repo: "https://github.com/shurcooL/githubv4"

					format: "go_types"

				},

			]

			projections: [

				{

					modPath: "github.com/google/go-github/v68"

					version: "v68.0.0"

					subPackages: [

						"github.com/google/go-github/v68/github",

					]

					ingestVia: "cue_get_go"

					targetDir: "cue.mod/gen/github.com/google/go-github/v68"

				},

				{

					modPath: "github.com/shurcooL/githubv4"

					version: "v0.0.0"

					subPackages: [

						"github.com/shurcooL/githubv4",

					]

					ingestVia: "cue_get_go"

					targetDir: "cue.mod/gen/github.com/shurcooL/githubv4"

				},

			]

		}

		gh: {

			role: "GitHub CLI (go-gh) PR view, checks rollup, and merge gate execution"

			contractDirs: [
				"contracts/basic_workflow/pull_request",
				"contracts/basic_workflow/ci_checks",
			]

			upstreams: [

				{

					id: "cli_go_gh"

					repo: "https://github.com/cli/go-gh"

					format: "go_types"

				},

				{

					id: "gh_cli_json_captures"

					repo: "https://github.com/cli/cli"

					format: "cli_json"

					notes: "Sanitized field schemas derived from `gh pr view --json` and `gh pr checks --json` via scripts/sync_github_api.sh into cue.mod/gen/github_api/gh_cli/captures_gen.cue (no raw payload values)"

				},

			]

			projections: [

				{

					modPath: "github.com/cli/go-gh/v2"

					version: "v2.11.0"

					subPackages: [

						"github.com/cli/go-gh/v2",

						"github.com/cli/go-gh/v2/pkg/api",

					]

					ingestVia: "cue_get_go"

					targetDir: "cue.mod/gen/github.com/cli/go-gh/v2"

				},

			]

		}

		cue: {

			role: "Policy schema engine, lattice unification, function contracts (@experiment(functions)), and CLI validation"

			contractDirs: ["contracts/common", "contracts/agy"]

			upstreams: [

				{

					id: "cue_lang"

					repo: "https://github.com/cue-lang/cue"

					ref: "v0.19.0-0.dev.0.20261225232148-95018159ac01"

					format: "manual_capture"

					url: "https://cue.dev/docs/reference/experiments/"

					notes: "HTML reference page for v0.18.x experiments (functions, openlists, try, shortcircuit)"

				},

				{

					id: "cue_proposals"

					repo: "https://github.com/cue-lang/proposal"

					ref: "main"

					format: "manual_capture"

					url: "https://github.com/cue-lang/proposal"

					notes: "Tracks designs/language/4484-functions.md, 4484-function-contracts.md, 3264-embed.md (global & stable since v0.14.0; no @experiment(embed)), and 2939-modules.md"

				},

			]

			projections: []

		}

		cue_go_api: {

			role: "Embedded runtime contract evaluator (embed.FS -> load.Config.Overlay -> Validate)"

			contractDirs: ["contracts/common", "contracts/agy"]

			upstreams: [

				{

					id: "cue_go_sdk"

					repo: "https://github.com/cue-lang/cue"

					format: "go_types"

				},

			]

			projections: [

				{

					modPath: "cuelang.org/go"

					version: "v0.19.0-0.dev.0.20261225232148-95018159ac01"

					subPackages: [

						"cuelang.org/go/cue",

						"cuelang.org/go/cue/cuecontext",

						"cuelang.org/go/cue/load",

					]

					ingestVia: "cue_get_go"

					targetDir: "cue.mod/gen/cuelang.org/go"

				},

			]

		}

		otel: {

			role: "Core Tracing, Metrics, Logging SDKs and otelhttp transport instrumentation"

			contractDirs: ["contracts/common", "contracts/basic_workflow/telemetry"]

			upstreams: [

				{

					id: "otel_go"

					repo: "https://github.com/open-telemetry/opentelemetry-go"

					format: "go_types"

				},

				{

					id: "otel_go_contrib"

					repo: "https://github.com/open-telemetry/opentelemetry-go-contrib"

					format: "go_types"

				},

				{

					id: "otel_semconv"

					repo: "https://github.com/open-telemetry/semantic-conventions"

					ref: "v1.46.0"

					format: "weaver_yaml"

					notes: "Aligned with semantic-conventions-genai dependency baseline; inherited transitively via Weaver semconv/model/manifest.yaml"

				},

			]

			projections: [

				{

					modPath: "go.opentelemetry.io/otel"

					version: "v1.34.0"

					subPackages: [

						"go.opentelemetry.io/otel",

						"go.opentelemetry.io/otel/attribute",

						"go.opentelemetry.io/otel/trace",

						"go.opentelemetry.io/otel/metric",

						"go.opentelemetry.io/otel/codes",

					]

					ingestVia: "cue_get_go"

					targetDir: "cue.mod/gen/go.opentelemetry.io/otel"

				},

				{

					modPath: "go.opentelemetry.io/otel/sdk"

					version: "v1.34.0"

					subPackages: [

						"go.opentelemetry.io/otel/sdk/resource",

						"go.opentelemetry.io/otel/sdk/trace",

						"go.opentelemetry.io/otel/sdk/trace/tracetest",

					]

					ingestVia: "cue_get_go"

					targetDir: "cue.mod/gen/go.opentelemetry.io/otel/sdk"

				},

				{

					modPath: "go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"

					version: "v0.59.0"

					subPackages: [

						"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp",

					]

					ingestVia: "cue_get_go"

					targetDir: "cue.mod/gen/go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"

				},

			]

		}

		weaver: {

			role: "Weaver-first semantic convention checking, packaging, CUE/Go MiniJinja codegen, live-check auditing, and cargo -Zscript bridge"

			contractDirs: ["contracts/common"]

			upstreams: [

				{

					id: "otel_weaver"

					repo: "https://github.com/open-telemetry/weaver"

					ref: "v0.30.0"

					format: "weaver_yaml"

				},

				{

					id: "otel_weaver_packages"

					repo: "https://github.com/open-telemetry/opentelemetry-weaver-packages"

					ref: "2e7e817c916170854a6ff3239bc2aa60b70b5dc2"

					format: "weaver_yaml"

					notes: "Shared Rego policies (naming, stability, backwards-compatibility) and docs/markdown templates"

				},

				{

					id: "otel_go_build_tools"

					repo: "https://github.com/open-telemetry/opentelemetry-go-build-tools"

					format: "go_types"

				},

				{

					id: "rust_script_runner"

					format: "cli_json"

					runner: "cargo-script"

					url: "https://rust-lang.github.io/rfcs/3502-cargo-script.html"

					notes: "Pinned to RFC 3502 `cargo +nightly -Zscript` (`---` frontmatter) executing `weaver registry check --v2`, `weaver registry package --v2`, and `weaver registry generate --v2` (replacing deprecated `resolve`) to emit cue.mod/gen/otel_semconv/semconv_gen.cue and Go constants directly from the materialized schema via stdin/stdout JSON matching #WeaverBridgeRequest and #WeaverBridgeResponse"

				},

			]

			projections: []

		}

		genai: {

			role: "GenAI execute_tool / agent session semantic conventions, Python SDK alignment, and redaction defaults"

			contractDirs: [
				"contracts/agy",
				"contracts/basic_workflow/conversation",
				"contracts/basic_workflow/telemetry",
			]

			upstreams: [

				{

					id: "otel_semconv_genai"

					repo: "https://github.com/open-telemetry/semantic-conventions-genai"

					ref: "753c589d59b8e5d3224059f5579ed4d460d3da5d"

					format: "weaver_yaml"

					notes: "Single direct dependency in semconv/model/manifest.yaml; main (0.2.0-unreleased) pins open-telemetry/semantic-conventions v1.46.0 (tag v0.1.0 pinned v1.45.0), replacing legacy registry_manifest.yaml"

				},

				{

					id: "agy_sdk_python"

					repo: "https://github.com/google-antigravity/antigravity-sdk-python"

					format: "json_schema"

					notes: "Official public Antigravity SDK repo; CLI and Desktop contracts live in agy_cli and agy_desktop domains"

				},

			]

			projections: []

		}

		agy_cli: {

			role: "Antigravity CLI (agy) headless JSON/NDJSON I/O, settings, keybindings, hooks, MCP config, and plugin validation"

			contractDirs: ["contracts/agy", "contracts/upstream", "contracts/brain_workflow"]

			upstreams: [

				{

					id: "uv_cli"

					repo: "https://github.com/astral-sh/uv"

					ref: "0.14.0"

					format: "manual_capture"

					url: "https://docs.astral.sh/uv/reference/settings/"

					notes: "uv 0.14.0 Python runner and PEP 723/735 workspace contract; pin only-system to avoid cpython-3.15.3 libedit crash in xonsh 0.25.0"

				},

				{

					id: "just_cli"

					repo: "https://github.com/casey/just"

					ref: "1.59.0"

					format: "manual_capture"

					url: "https://just.systems/man/en/"

					notes: "just 1.59.0 host command runner (--dump --dump-format json, [script], [group], set dotenv-required := true, no tilde in dotenv-path)"

				},

				{

					id: "xonsh_shell"

					repo: "https://github.com/xonsh/xonsh"

					ref: "0.25.0"

					format: "manual_capture"

					url: "https://xon.sh/envvars.html"

					notes: "xonsh 0.25.0 deterministic inline script runtime (--no-rc, $XONSH_SUBPROC_CMD_RAISE_ERROR, XONSH_NO_FG_TAKEOVER=1)"

				},

				{

					id: "agy_cli_repo"

					repo: "https://github.com/google-antigravity/antigravity-cli"

					format: "cli_json"

					url: "https://antigravity.google/docs/cli/headless/"

					notes: "Captures for `agy -p --output-format json|stream-json` (conversation_id, status, response, error, duration_seconds, num_turns, structured_output, json_schema, usage; NDJSON events: init, step_update, result) and `agy plugin validate --strict`, `agy mcp`, `agy remote-control`"

				},

				{

					id: "agy_cli_settings_schema"

					format: "json_schema"

					url: "https://antigravity.google/schemas/v1/settings.json"

					notes: "~/.gemini/antigravity-cli/settings.json (usageIndicators, statusLine, title command blocks); hooks in settings.json are not loaded"

				},

				{

					id: "agy_cli_plugin_schema"

					format: "json_schema"

					url: "https://antigravity.google/schemas/v1/plugin.json"

					notes: "JSON Schema Draft 2020-12 manifest used by `agy plugin validate --strict`; paired with mcp_config.json, hooks.json, and ~/.gemini/config/projects/<project_id>.json"

				},

				{

					id: "agy_cli_docs_ref"

					format: "manual_capture"

					url: "https://antigravity.google/docs/cli/reference/"

					notes: "CLI flags, subcommands, ~/.gemini/antigravity-cli/keybindings.json, and statusLine/title JSON state payload (cwd, conversation_id, agent_state, vcs)"

				},

			]

			projections: []

		}

		agy_desktop: {

			role: "Antigravity App (Desktop / 2.0) global config, background sidecars, automations, permissions, and plugin lifecycle"

			contractDirs: ["contracts/agy"]

			upstreams: [

				{

					id: "agy_desktop_sidecars"

					format: "manual_capture"

					url: "https://antigravity.google/docs/sidecars/"

					notes: "~/.gemini/config/sidecars/<id>/sidecar.json and global plugin sidecars (command vs builtin:'schedule', args, restart_policy, env, display_name, description, agent_permissions, arguments); not run by agy CLI or workspace plugins"

				},

				{

					id: "agy_desktop_config"

					format: "manual_capture"

					url: "https://antigravity.google/docs/settings/"

					notes: "Closed-source desktop app sharing ~/.gemini/config/ with agy CLI; covers config.json (sidecars.<id>.enabled, projectId), hooks.json, mcp_config.json, permission presets (Request Review, Auto, Turbo), and Restricted Mode"

				},

				{

					id: "agy_desktop_plugin_schema"

					format: "json_schema"

					url: "https://antigravity.google/schemas/v1/plugin.json"

					notes: "Agent Plugins 1.0.0/1.1.0 (com.google.antigravity overlay) and sidecar permission-review gating (plugins with agent_permissions or arguments install Disabled)"

				},

				{

					id: "agy_desktop_automations"

					format: "manual_capture"

					url: "https://antigravity.google/docs/commands/automation/"

					notes: "/automation scheduled sidecars combining builtin:'schedule' with agentapi new-conversation"

				},

			]

			projections: []

		}

	}

}

// Enforced automatically during `cue vet -c`
_domainCount: len(registry.domains) & 10

// ---------------------------------------------------------------------------

// Derived Views for Sync Scripts

// ---------------------------------------------------------------------------

// Flat list of Go sub-packages for `cue get go`

allGoSubPackages: [

	for _, d in registry.domains

	for p in d.projections

	if p.ingestVia == "cue_get_go"

	for sp in p.subPackages {

		sp

	},

]

// Deduplicated list of hosted *.json schemas for `curl` + `cue import jsonschema`

_jsonSchemaRefs: [

	for _, d in registry.domains

	for u in d.upstreams

	if u.format == "json_schema"
	if u.url != _|_
	if strings.HasSuffix(u.url, ".json") {

		id: u.id

		domain: d.id

		url: u.url

	},

]

_jsonSchemaByURL: {

	for r in _jsonSchemaRefs {

		"\(r.url)": {

			url: r.url

			ids: [for x in _jsonSchemaRefs if x.url == r.url {x.id}]

			domains: [for x in _jsonSchemaRefs if x.url == r.url {x.domain}]

		}

	}

}

allJsonSchemas: [

	for _, entry in _jsonSchemaByURL {

		let _parts = strings.Split(entry.url, "/")

		let _file = _parts[len(_parts)-1]

		let _stem = strings.TrimSuffix(_file, ".json")

		id: entry.ids[0]

		ids: entry.ids

		domains: entry.domains

		url: entry.url

		outCue: "cue.mod/gen/upstream/\(_stem)_gen.cue"

	},

]

// List of Weaver YAML semantic convention upstreams for `weaver registry` sync

allWeaverUpstreams: [

	for _, d in registry.domains

	for u in d.upstreams

	if u.format == "weaver_yaml" && u.repo != _|_ {

		id: u.id

		domain: d.id

		repo: u.repo

		if u.ref != _|_ {

			ref: u.ref

		}

	},

]

// List of GitHub API ingestion sources for scripts/sync_github_api.sh

_githubApiOutCue: {

	github_rest_openapi: "cue.mod/gen/github_api/rest/openapi_gen.cue"

	github_graphql_sdl: "cue.mod/gen/github_api/graphql/schema_gen.cue"

	gh_cli_json_captures: "cue.mod/gen/github_api/gh_cli/captures_gen.cue"

}

allGitHubApiSources: [

	for _, d in registry.domains

	for u in d.upstreams

	if u.id == "github_rest_openapi" || u.id == "github_graphql_sdl" || u.id == "gh_cli_json_captures" {

		id: u.id

		domain: d.id

		format: u.format

		outCue: _githubApiOutCue[u.id]

		if u.repo != _|_ {

			repo: u.repo

		}

		if u.ref != _|_ {

			ref: u.ref

		}

		if u.url != _|_ {

			url: u.url

		}

	},

]

_githubApiSourceCount: len(allGitHubApiSources) & 3
