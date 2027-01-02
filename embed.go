package agyadmin

import "embed"

// ContractFS embeds the complete CUE v0.19.0-edge contract module, Weaver manifest/config,
// and Antigravity plugin manifests so runtime Go guards and CLI commands evaluate
// identically to `cue vet -c ./...` without requiring an external `cue` binary.
//
//go:embed cue.mod integrity.cue plugin.json hooks.json mcp_config.json semconv/model/manifest.yaml semconv/templates/registry/cue/weaver.yaml contracts/*.cue contracts/common/*.cue contracts/agy/*.cue contracts/upstream/*.cue contracts/brain_workflow/*.cue contracts/basic_workflow/*.cue contracts/basic_workflow/*/*.cue
var ContractFS embed.FS
