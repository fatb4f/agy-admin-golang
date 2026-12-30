#!/usr/bin/env bash
# Shared helper library for agy-admin Basic Workflow orchestration & cleanup scripts.
# Sourced by scripts/workflow_*.sh; not intended for direct execution.

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo "error: workflow_lib.sh is a library and must be sourced, not executed directly" >&2
  exit 2
fi

AGY_WF_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

agy_wf_die() {
  echo "[agy-workflow] error: $*" >&2
  exit 1
}

agy_wf_log() {
  echo "[agy-workflow] $*" >&2
}

agy_wf_require_cmd() {
  local cmd="$1"
  command -v "$cmd" >/dev/null 2>&1 || agy_wf_die "required command not found on PATH: $cmd"
}

agy_wf_sha256_str() {
  local input="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$input" | sha256sum | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    printf '%s' "$input" | shasum -a 256 | awk '{print $1}'
  else
    agy_wf_die "neither sha256sum nor shasum is available"
  fi
}

agy_wf_resolve_bin() {
  if [[ -n "${AGY_ADMIN_BIN:-}" ]]; then
    [[ -x "${AGY_ADMIN_BIN}" ]] || agy_wf_die "AGY_ADMIN_BIN is not executable: ${AGY_ADMIN_BIN}"
    printf '%s\n' "${AGY_ADMIN_BIN}"
    return 0
  fi
  local wrapper="$AGY_WF_SCRIPT_DIR/agy-admin.sh"
  [[ -x "$wrapper" ]] || agy_wf_die "agy-admin wrapper script missing or not executable: $wrapper"
  printf '%s\n' "$wrapper"
}

agy_wf_canon_path() {
  local p="$1"
  if [[ -d "$p" ]]; then
    (cd -- "$p" && pwd -P)
  else
    local dir base
    dir="$(dirname -- "$p")"
    base="$(basename -- "$p")"
    if [[ -d "$dir" ]]; then
      printf '%s/%s\n' "$(cd -- "$dir" && pwd -P)" "$base"
    else
      printf '%s\n' "${p%/}"
    fi
  fi
}

agy_wf_resolve_repo_root() {
  local dir="${1:-.}"
  git -C "$dir" rev-parse --show-toplevel 2>/dev/null \
    || agy_wf_die "not inside a git repository: $dir"
}

# Resolves the primary (common) worktree root so destructive operations like
# `git worktree remove` never depend on a worker directory being removed.
agy_wf_resolve_primary_worktree() {
  local dir="${1:-.}"
  local common_dir
  common_dir="$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
    || agy_wf_die "unable to resolve git common dir for: $dir"
  if [[ "$(basename -- "$common_dir")" == ".git" ]]; then
    dirname -- "$common_dir"
    return 0
  fi
  # Bare common dir fallback: first non-bare worktree from porcelain list.
  local first_wt=""
  first_wt="$(git -C "$dir" worktree list --porcelain | awk '/^worktree / {print substr($0, 10); exit}')"
  [[ -n "$first_wt" ]] || agy_wf_die "unable to resolve primary worktree for: $dir"
  printf '%s\n' "$first_wt"
}

agy_wf_normalize_repo_url() {
  local raw="$1"
  local normalized="$raw"
  if [[ "$normalized" =~ ^git@github\.com:([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)$ ]]; then
    normalized="https://github.com/${BASH_REMATCH[1]%.git}.git"
  elif [[ "$normalized" =~ ^ssh://git@github\.com/([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)$ ]]; then
    normalized="https://github.com/${BASH_REMATCH[1]%.git}.git"
  elif [[ "$normalized" =~ ^https://github\.com/([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)/?$ ]]; then
    normalized="https://github.com/${BASH_REMATCH[1]%.git}.git"
  fi

  if [[ ! "$normalized" =~ ^https://github\.com/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+(\.git)?$ ]]; then
    agy_wf_die "repository URL '$raw' does not match GitHub HTTPS contract pattern (pass --repo-url https://github.com/<owner>/<repo>.git)"
  fi
  printf '%s\n' "$normalized"
}

agy_wf_detect_repo_url() {
  local repo_dir="$1"
  local override="${2:-${AGY_WORKFLOW_REPO_URL:-}}"
  local raw="$override"
  if [[ -z "$raw" ]]; then
    raw="$(git -C "$repo_dir" remote get-url origin 2>/dev/null || true)"
  fi
  [[ -n "$raw" ]] || agy_wf_die "could not determine origin remote URL for '$repo_dir'; pass --repo-url"
  agy_wf_normalize_repo_url "$raw"
}

agy_wf_repo_slug_from_url() {
  local url="$1"
  local slug="${url#https://github.com/}"
  slug="${slug%.git}"
  printf '%s\n' "$slug"
}

agy_wf_repo_name_from_url() {
  local url="$1"
  local slug
  slug="$(agy_wf_repo_slug_from_url "$url")"
  printf '%s\n' "${slug##*/}"
}

agy_wf_validate_positive_int() {
  local val="$1"
  local label="$2"
  if [[ ! "$val" =~ ^[1-9][0-9]*$ ]]; then
    agy_wf_die "$label must be a positive integer, got '$val'"
  fi
}

agy_wf_validate_sha256() {
  local val="$1"
  local label="$2"
  if [[ ! "$val" =~ ^[0-9a-f]{64}$ ]]; then
    agy_wf_die "$label must be a 64-character lowercase hex SHA-256 digest, got '$val'"
  fi
}

agy_wf_validate_surface() {
  local val="$1"
  case "$val" in
    cli|desktop) return 0 ;;
    *) agy_wf_die "surface must be 'cli' or 'desktop', got '$val'" ;;
  esac
}

agy_wf_validate_worktree_branch() {
  local branch="$1"
  if [[ ! "$branch" =~ ^(integration/main|integration/[a-z0-9][a-z0-9._/-]*|feat/[a-z0-9][a-z0-9._/-]*|fix/[a-z0-9][a-z0-9._/-]*|test/[a-z0-9][a-z0-9._/-]*)$ ]]; then
    agy_wf_die "branch '$branch' does not match contracted worktree branch pattern"
  fi
}

agy_wf_validate_worker_branch() {
  local branch="$1"
  if [[ "$branch" == "main" || "$branch" == "integration/main" || "$branch" == integration/* ]]; then
    agy_wf_die "worker branch must not be '$branch' (expected feat/*, fix/*, or test/*)"
  fi
  if [[ ! "$branch" =~ ^(feat|fix|test)/[a-z0-9][a-z0-9._/-]*$ ]]; then
    agy_wf_die "worker branch '$branch' must match ^(feat|fix|test)/[a-z0-9][a-z0-9._/-]*$"
  fi
}

agy_wf_sanitize_seed_id() {
  local raw="$1"
  local s
  s="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9_-]+/-/g; s/^[^a-z0-9]+//; s/-+$//')"
  if [[ -z "$s" ]]; then
    s="seed-agy"
  fi
  while [[ ${#s} -lt 3 ]]; do
    s="${s}0"
  done
  printf '%s\n' "${s:0:64}"
}

agy_wf_default_worktree_path() {
  local repo_name="$1"
  local branch="$2"
  local root="${AGY_WORKTREE_ROOT:-$HOME/src/worktrees}"
  root="${root%/}"
  local slug="${branch//\//-}"
  printf '%s/%s/%s\n' "$root" "$repo_name" "$slug"
}

agy_wf_resolve_ref_oid() {
  local repo_dir="$1"
  local ref="$2"
  git -C "$repo_dir" rev-parse --verify --quiet "${ref}^{commit}" 2>/dev/null
}

agy_wf_is_ancestor() {
  local repo_dir="$1"
  local commit="$2"
  local target_ref="$3"
  git -C "$repo_dir" merge-base --is-ancestor "$commit" "$target_ref" 2>/dev/null
}

# Builds a basic_workflow.#TreeSnapshot JSON object from an immutable commit tree
# (used for fail-closed pre-creation seed admission before creating a worktree).
agy_wf_build_tree_snapshot_from_commit() {
  local repo_dir="$1"
  local repo_url="$2"
  local ref="$3"
  local commit_oid="$4"

  local entries_json
  entries_json="$(
    git -C "$repo_dir" -c core.quotepath=false ls-tree -r --full-tree "$commit_oid" \
      | jq -Rn '[
          inputs
          | select(length > 0)
          | split("\t") as $parts
          | ($parts[0] | split(" ")) as $meta
          | ($parts[1:] | join("\t")) as $path
          | select($path | length > 0)
          | {
              path: $path,
              kind: (if $meta[0] == "120000" then "symlink" elif $meta[0] == "160000" then "dir" else "file" end),
              mode: $meta[0]
            }
        ]'
  )"

  jq -n \
    --arg repo "$repo_url" \
    --arg ref "$ref" \
    --arg commitOID "$commit_oid" \
    --argjson entries "$entries_json" \
    '{
      repo: $repo,
      ref: $ref,
      commitOID: $commitOID,
      entries: $entries,
      untracked: [],
      ignoredDirty: []
    }'
}

# Builds a basic_workflow.#TreeSnapshot JSON object from an existing worktree
# on disk, capturing tracked entries, untracked files, and ignored dirty files.
agy_wf_build_tree_snapshot_from_worktree() {
  local wt_dir="$1"
  local repo_url="$2"
  local ref="$3"
  local commit_oid="$4"

  local entries_json
  entries_json="$(
    git -C "$wt_dir" -c core.quotepath=false ls-files -s \
      | jq -Rn '[
          inputs
          | select(length > 0)
          | split("\t") as $parts
          | ($parts[0] | split(" ")) as $meta
          | ($parts[1:] | join("\t")) as $path
          | select($path | length > 0)
          | {
              path: $path,
              kind: (if $meta[0] == "120000" then "symlink" elif $meta[0] == "160000" then "dir" else "file" end),
              mode: $meta[0]
            }
        ]'
  )"

  local status_raw untracked_json ignored_json
  status_raw="$(git -C "$wt_dir" -c core.quotepath=false status --porcelain=v1 -uall --ignored=matching)"
  untracked_json="$(
    printf '%s\n' "$status_raw" \
      | jq -Rn '[
          inputs
          | select(startswith("?? "))
          | .[3:]
          | rtrimstr("/")
          | select(length > 0)
        ]'
  )"
  ignored_json="$(
    printf '%s\n' "$status_raw" \
      | jq -Rn '[
          inputs
          | select(startswith("!! "))
          | .[3:]
          | rtrimstr("/")
          | select(length > 0)
        ]'
  )"

  jq -n \
    --arg repo "$repo_url" \
    --arg ref "$ref" \
    --arg commitOID "$commit_oid" \
    --argjson entries "$entries_json" \
    --argjson untracked "$untracked_json" \
    --argjson ignoredDirty "$ignored_json" \
    '{
      repo: $repo,
      ref: $ref,
      commitOID: $commitOID,
      entries: $entries,
      untracked: $untracked,
      ignoredDirty: $ignoredDirty
    }'
}

# Builds a basic_workflow.#SyntheticHeadSeed JSON object.
agy_wf_build_seed_json() {
  local seed_id="$1"
  local conversation_id="$2"
  local surface="$3"
  local project_id="$4"
  local prompt_digest="$5"
  local repo_url="$6"
  local base_ref="$7"
  local base_commit="$8"
  local target_role="$9"
  local target_branch="${10}"
  local worktree_path="${11}"
  local locked="${12}"
  local tree_snapshot_json="${13}"

  jq -n \
    --arg seedId "$seed_id" \
    --arg conversationId "$conversation_id" \
    --arg surface "$surface" \
    --arg projectId "$project_id" \
    --arg promptDigest "$prompt_digest" \
    --arg repository "$repo_url" \
    --arg baseRef "$base_ref" \
    --arg baseCommit "$base_commit" \
    --arg targetRole "$target_role" \
    --arg targetBranch "$target_branch" \
    --arg worktreePath "$worktree_path" \
    --argjson locked "$locked" \
    --argjson treeSnapshot "$tree_snapshot_json" \
    '{
      seedId: $seedId,
      conversation: (
        {
          conversationId: $conversationId,
          surface: $surface,
          promptDigest: $promptDigest
        } + (if ($projectId | length) > 0 then {projectId: $projectId} else {} end)
      ),
      repository: $repository,
      baseRef: $baseRef,
      baseCommit: $baseCommit,
      targetRole: $targetRole,
      targetBranch: $targetBranch,
      worktreePath: $worktreePath,
      locked: $locked,
      storage: "filesystem",
      treeSnapshot: $treeSnapshot
    }'
}

# Emits TSV rows of all non-bare worktrees from `git worktree list --porcelain`:
#   path <TAB> headCommit <TAB> branch <TAB> locked(true|false) <TAB> prunable(true|false)
agy_wf_list_worktrees_tsv() {
  local repo_dir="$1"
  git -C "$repo_dir" worktree list --porcelain | awk '
    function flush() {
      if (path != "" && bare == 0) {
        h_out = (head != "" ? head : "0000000000000000000000000000000000000000")
        b_out = (branch != "" ? branch : "HEAD")
        printf "%s\t%s\t%s\t%s\t%s\n", path, h_out, b_out, (locked ? "true" : "false"), (prunable ? "true" : "false")
      }
      path = ""; head = ""; branch = ""; locked = 0; prunable = 0; bare = 0
    }
    /^worktree / { flush(); path = substr($0, 10); next }
    /^HEAD /     { head = substr($0, 6); next }
    /^branch /   {
      b = substr($0, 8)
      sub(/^refs\/heads\//, "", b)
      branch = b
      next
    }
    /^locked($| )/   { locked = 1; next }
    /^prunable($| )/ { prunable = 1; next }
    /^bare$/         { bare = 1; next }
    /^$/             { flush(); next }
    END              { flush() }
  '
}

# Builds a basic_workflow.#WorktreeTopologySnapshot JSON object matching the
# exact contract semantics used by contracts_parity_test.go.
agy_wf_build_topology_snapshot() {
  local repo_dir="$1"
  local repo_url="$2"
  local integration_branch="${3:-integration/main}"

  local main_ref="refs/heads/main"
  local main_oid=""
  if ! main_oid="$(agy_wf_resolve_ref_oid "$repo_dir" "$main_ref")"; then
    main_ref="refs/remotes/origin/main"
    main_oid="$(agy_wf_resolve_ref_oid "$repo_dir" "$main_ref" || true)"
  fi

  local integration_ref="refs/heads/${integration_branch}"
  local integration_oid=""
  if ! integration_oid="$(agy_wf_resolve_ref_oid "$repo_dir" "$integration_ref")"; then
    integration_ref="refs/remotes/origin/${integration_branch}"
    integration_oid="$(agy_wf_resolve_ref_oid "$repo_dir" "$integration_ref" || true)"
  fi

  local items_ndjson=""
  local wt_path wt_head wt_branch wt_locked wt_prunable
  while IFS=$'\t' read -r wt_path wt_head wt_branch wt_locked wt_prunable; do
    [[ -n "$wt_path" ]] || continue
    if [[ -z "$wt_branch" ]]; then
      wt_branch="HEAD"
    fi

    local role="feature"
    if [[ "$wt_branch" == "main" ]]; then
      role="main"
    elif [[ "$wt_branch" == "$integration_branch" ]]; then
      role="integration"
    elif [[ "$wt_branch" == test/* ]]; then
      role="test"
    fi

    local merged_int="false"
    local merged_main="false"
    local freshly_seeded="false"
    if [[ ( -n "$main_oid" && "$wt_head" == "$main_oid" ) || ( -n "$integration_oid" && "$wt_head" == "$integration_oid" ) ]]; then
      freshly_seeded="true"
    fi
    if [[ "$role" != "main" && "$role" != "integration" && -n "$wt_head" && "$freshly_seeded" == "false" ]]; then
      if [[ -n "$integration_oid" ]] && agy_wf_is_ancestor "$repo_dir" "$wt_head" "$integration_ref"; then
        merged_int="true"
      fi
      if [[ -n "$main_oid" ]] && agy_wf_is_ancestor "$repo_dir" "$wt_head" "$main_ref"; then
        merged_main="true"
      fi
    fi

    local clean="false"
    if [[ "$wt_prunable" == "false" && -d "$wt_path" ]]; then
      local st_out
      st_out="$(git -C "$wt_path" status --porcelain=v1 2>/dev/null || printf 'ERR')"
      if [[ -z "$st_out" ]]; then
        clean="true"
      fi
    fi

    local item
    item="$(jq -n \
      --arg path "$wt_path" \
      --arg role "$role" \
      --arg branch "$wt_branch" \
      --arg headCommit "$wt_head" \
      --argjson locked "$wt_locked" \
      --argjson prunable "$wt_prunable" \
      --argjson clean "$clean" \
      --argjson mergedIntoIntegration "$merged_int" \
      --argjson mergedIntoMain "$merged_main" \
      '{
        path: $path,
        role: $role,
        branch: $branch,
        headCommit: $headCommit,
        locked: $locked,
        prunable: $prunable,
        clean: $clean,
        mergedIntoIntegration: $mergedIntoIntegration,
        mergedIntoMain: $mergedIntoMain
      }')"
    items_ndjson+="${item}"$'\n'
  done < <(agy_wf_list_worktrees_tsv "$repo_dir")

  local worktrees_json
  worktrees_json="$(printf '%s' "$items_ndjson" | jq -s '.')"

  jq -n \
    --arg repository "$repo_url" \
    --arg integrationBranch "$integration_branch" \
    --argjson worktrees "$worktrees_json" \
    '{
      repository: $repository,
      integrationBranch: $integrationBranch,
      worktrees: $worktrees
    }'
}

agy_wf_run_guard_stdin() {
  local subcmd="$1"
  shift
  local bin
  bin="$(agy_wf_resolve_bin)"
  "$bin" guard "$subcmd" "$@"
}

agy_wf_worktree_is_clean() {
  local wt_dir="$1"
  local st
  st="$(git -C "$wt_dir" status --porcelain --ignored=matching)"
  [[ -z "$st" ]]
}
