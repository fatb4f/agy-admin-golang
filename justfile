set shell := ["bash", "-euo", "pipefail", "-c"]

# Run full offline contract + integrity + Go parity gate
check: vet test

# Authoritative CUE validation (including root integrity.cue @extern(embed) + contracts/...)
vet:
    cue fmt --check ./integrity.cue ./contracts/... ./cue.mod/gen/otel_semconv/semconv_gen.cue ./cue.mod/gen/github_api/...
    cue vet -c ./...
    cue vet -c github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/rest
    cue vet -c github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/graphql
    cue vet -c github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/gh_cli

# Export derived registry views (inspect without mutating)
show-sync:
    @echo "--- allGoSubPackages ---"
    @cue eval ./contracts -e allGoSubPackages --out json
    @echo "--- allJsonSchemas ---"
    @cue eval ./contracts -e allJsonSchemas --out json
    @echo "--- allWeaverUpstreams ---"
    @cue eval ./contracts -e allWeaverUpstreams --out json

# Run Go load.Config.FS parity and contract tests
test:
    go test -v ./...

# Sync Go projections (`cue get go`) from contracts/registry.cue
sync-go: vet
    cue export ./contracts -e allGoSubPackages --out json \
      | jq -r '.[]' \
      | xargs -r -n1 cue get go

# Sync deduplicated hosted *.json schemas into cue.mod/gen/upstream/
sync-json-schemas: vet
    ./scripts/sync_upstream_schemas.sh

# Run Weaver V2 -> CUE projection via RFC 3502 cargo +nightly -Zscript bridge
weaver-gen:
    cue export ./contracts/common -e defaultBridgeRequest --out json \
      | cargo +nightly -Zscript scripts/weaver_resolve_and_check.rs
    cue fmt ./cue.mod/gen/otel_semconv/semconv_gen.cue

# Run Weaver V2 baseline compatibility diff (e.g. `just weaver-diff /path/to/baseline`)
weaver-diff baseline:
    weaver registry diff --v2 --baseline-registry "{{baseline}}" -r semconv/model
