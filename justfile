set shell := ["bash", "-euo", "pipefail", "-c"]

cue_bin := env("CUE_BIN", "cue")
# Temporary linker dead-code elimination workaround (go.dev/issue/82062).
go_build_tags := "cuenotemplate"

# Run full offline contract + integrity + Go parity + strict Antigravity plugin gate
check: vet test plugin-validate

# Authoritative CUE validation (including root integrity.cue @extern(embed) + contracts/...)
vet:
    {{cue_bin}} fmt --check ./integrity.cue ./contracts/... ./cue.mod/gen/otel_semconv/semconv_gen.cue ./cue.mod/gen/github_api/...
    {{cue_bin}} vet -c ./...
    {{cue_bin}} vet -c github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/rest
    {{cue_bin}} vet -c github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/graphql
    {{cue_bin}} vet -c github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/gh_cli

# Project plugin.json, hooks.json, and mcp_config.json from authoritative contracts/agy/plugin_manifest.cue
plugin-gen:
    {{cue_bin}} export ./contracts/agy -e pluginManifest --out json > plugin.json
    {{cue_bin}} export ./contracts/agy -e pluginHooks --out json > hooks.json
    {{cue_bin}} export ./contracts/agy -e pluginMCPConfig --out json > mcp_config.json
    just vet

# Validate this repository as a strict Antigravity Agent Plugin (Gate G6)
plugin-validate:
    agy plugin validate --strict .

# Build local agy-admin binary for fast hook & CLI execution
build:
    mkdir -p bin
    go build -tags="{{go_build_tags}}" -o bin/agy-admin ./cmd/agy-admin
    rm -f bin/.agy-admin.stamp

# Build, validate, and install the agy-admin plugin into the local Antigravity environment
install-plugin: plugin-validate
    go install -tags="{{go_build_tags}}" ./cmd/agy-admin
    agy plugin install .

# Export derived registry views (inspect without mutating)
show-sync:
    @echo "--- allGoSubPackages ---"
    @{{cue_bin}} eval ./contracts -e allGoSubPackages --out json
    @echo "--- allJsonSchemas ---"
    @{{cue_bin}} eval ./contracts -e allJsonSchemas --out json
    @echo "--- allWeaverUpstreams ---"
    @{{cue_bin}} eval ./contracts -e allWeaverUpstreams --out json

# Run Go load.Config.FS parity, hookguard, and CLI tests
test:
    go test -tags="{{go_build_tags}}" -v ./...

# Sync Go projections (`cue get go`) from contracts/registry.cue
sync-go: vet
    {{cue_bin}} export ./contracts -e allGoSubPackages --out json \
      | jq -r '.[]' \
      | xargs -r -n1 {{cue_bin}} get go

# Sync deduplicated hosted *.json schemas into cue.mod/gen/upstream/
sync-json-schemas: vet
    ./scripts/sync_upstream_schemas.sh

# Run Weaver V2 -> CUE projection via RFC 3502 cargo +nightly -Zscript bridge
weaver-gen:
    {{cue_bin}} export ./contracts/common -e defaultBridgeRequest --out json \
      | cargo +nightly -Zscript scripts/weaver_resolve_and_check.rs
    {{cue_bin}} fmt ./cue.mod/gen/otel_semconv/semconv_gen.cue

# Run Weaver V2 baseline compatibility diff (e.g. `just weaver-diff /path/to/baseline`)
weaver-diff baseline:
    weaver registry diff --v2 --baseline-registry "{{baseline}}" -r semconv/model
