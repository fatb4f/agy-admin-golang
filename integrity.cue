// integrity.cue — Cross-artifact referential integrity via stable @extern(embed).
// Placed at module root because CUE @embed forbids parent directory ("..") paths.
@extern(embed)

package integrity

import (
	"strings"
	"github.com/agy-admin/agy-admin-go/contracts"
	"github.com/agy-admin/agy-admin-go/contracts/agy"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/upstream"
)

_manifest:   _ @embed(file="semconv/model/manifest.yaml", type=yaml)
_weaver:     _ @embed(file="semconv/templates/registry/cue/weaver.yaml", type=yaml)
_pluginJSON: _ @embed(file="plugin.json", type=json)
_hooksJSON:  _ @embed(file="hooks.json", type=json)
_mcpJSON:    _ @embed(file="mcp_config.json", type=json)

// Verify Antigravity plugin manifest, hooks & MCP config match authoritative CUE contracts & Draft 2020-12 schema
_pluginSchemaOK: _pluginJSON & upstream.#agy_cli_plugin_schema
_pluginMatchOK:  _pluginJSON & agy.pluginManifest
_hooksSchemaOK:  _hooksJSON & agy.#AgyHooksConfig
_hooksMatchOK:   _hooksJSON & agy.pluginHooks
_mcpSchemaOK:    _mcpJSON & agy.#AgyMCPConfig
_mcpMatchOK:     _mcpJSON & agy.pluginMCPConfig

// Verify Weaver V2 definition manifest format & single-dependency rule
_manifestFormatOK:  _manifest.file_format & "definition_manifest/2.0"
_manifestSingleDep: len(_manifest.dependencies) & 1

// Cross-check manifest's single direct dependency against contracts/registry.cue (otel_semconv_genai)
_genaiUpstreams: [
	for u in contracts.registry.domains.genai.upstreams
	if u.id == "otel_semconv_genai"
	if u.repo != _|_
	if u.ref != _|_ {
		repo: u.repo
		ref:  u.ref
	},
]
_hasGenaiUpstream: len(_genaiUpstreams) & 1
_expectedDepPath:  "\(_genaiUpstreams[0].repo).git@\(_genaiUpstreams[0].ref)[model]"
_manifestDepMatch: _manifest.dependencies[0].registry_path & _expectedDepPath

// Cross-check Weaver Forge template config
_weaverCuePkgOK:  _weaver.params.cue_package & "otel_semconv"
_weaverHasCueTpl: len([for t in _weaver.templates if t.file_name == "semconv_gen.cue" {t}]) & 1
_weaverUsesV2Jq:  strings.Contains(_weaver.templates[0].filter, ".dependencies") & true
