package agyadmin

import "embed"

// ContractFS embeds the complete CUE v0.18.1 contract module, Weaver manifest/config,
// and Antigravity plugin manifests so runtime Go guards and CLI commands evaluate
// identically to `cue vet -c ./...` without requiring an external `cue` binary.
//
//go:embed cue.mod integrity.cue plugin.json hooks.json semconv/model/manifest.yaml semconv/templates/registry/cue/weaver.yaml contracts/*.cue contracts/common/*.cue contracts/agy/*.cue contracts/tree/*.cue contracts/worktree/*.cue contracts/implementation/*.cue contracts/ci/*.cue
var ContractFS embed.FS
