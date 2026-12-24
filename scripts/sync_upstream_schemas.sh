#!/usr/bin/env bash
set -euo pipefail

mkdir -p cue.mod/gen/upstream

# 1. Verify registry invariants
cue vet -c ./contracts

# 2. Project Go types via `cue get go`
cue export ./contracts -e allGoSubPackages --out json \
  | jq -r '.[]' \
  | xargs -r -n1 cue get go

# 3. Import deduplicated hosted *.json schemas into cue.mod/gen/upstream/
cue export ./contracts -e allJsonSchemas --out json \
  | jq -c '.[] | select(.url | endswith(".json"))' \
  | while read -r item; do
      url=$(jq -r '.url' <<<"$item")
      id=$(jq -r '.id' <<<"$item")
      out=$(jq -r '.outCue' <<<"$item")
      echo "Importing $url -> $out"
      curl -fsSL "$url" | cue import -f -p upstream -l "#${id}:" jsonschema: - -o "$out"
    done
