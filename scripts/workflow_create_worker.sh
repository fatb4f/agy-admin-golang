#!/usr/bin/env bash
# Stage 5b: Create an unlocked worker worktree under ~/src/worktrees/<repo>/*
# from `integration/main` HEAD for a milestone sub-issue, gated fail-closed
# via `agy-admin guard seed` (and optional `agy-admin guard topology`).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/workflow_lib.sh
source "$SCRIPT_DIR/workflow_lib.sh"

usage() {
  cat <<'EOF'
Usage: workflow_create_worker.sh --branch <feat/...|fix/...|test/...> --sub-issue <num> [options]

Creates an unlocked worker worktree under ~/src/worktrees/<repo>/* branched from
`integration/main` HEAD for a milestone sub-issue, enforcing pre- and post-creation
contract admission via `agy-admin guard seed`.

Required:
  --branch <name>             Worker branch matching ^(feat|fix|test)/[a-z0-9][a-z0-9._/-]*$
  --sub-issue <num>           Milestone sub-issue number owned by this worker

Options:
  --parent-issue <num>        Parent issue number (must differ from --sub-issue)
  --role <feature|test>       Worktree role (default: "test" for test/* branches, else "feature")
  --repo-dir <dir>            Git repository directory (default: current directory)
  --base-ref <ref>            Base ref on integration/main (default: refs/heads/integration/main;
                              allows refs/remotes/origin/integration/main)
  --worktree-path <path>      Target worker worktree path (default: $HOME/src/worktrees/<repo>/<branch-slug>)
  --conversation-id <id>      Conversation ID for seed binding (default: $AGY_CONVERSATION_ID or generated)
  --surface <cli|desktop>     Antigravity surface (default: cli)
  --prompt-digest <sha256>    64-hex SHA-256 prompt digest (default: derived from seed metadata)
  --seed-id <id>              Seed ID (default: seed-issue-<sub-issue>)
  --repo-url <https-url>      GitHub HTTPS URL override (defaults to normalized origin URL)
  --policy <file>             Optional JSON tree policy file passed to `agy-admin guard seed`
  --fetch                     Run `git fetch origin integration/main` before resolving base ref
  --reuse-branch              Attach existing unattached local worker branch instead of creating new branch
  --verify-topology           Run `agy-admin guard topology` after creation
  --topology-policy <file>    Optional JSON hygiene policy file for `--verify-topology`
  --out-seed <file>           Write admitted #SyntheticHeadSeed JSON to <file>
  --dry-run                   Validate seed payload via `agy-admin guard seed` without mutating git
  -h, --help                  Show this help
EOF
}

agy_wf_require_cmd git
agy_wf_require_cmd jq

REPO_DIR="."
BRANCH=""
SUB_ISSUE=""
PARENT_ISSUE=""
ROLE=""
BASE_REF="refs/heads/integration/main"
WORKTREE_PATH=""
CONVERSATION_ID="${AGY_CONVERSATION_ID:-}"
SURFACE="cli"
PROMPT_DIGEST=""
SEED_ID=""
REPO_URL_OVERRIDE=""
POLICY_PATH=""
TOPOLOGY_POLICY_PATH=""
OUT_SEED_PATH=""
DO_FETCH=false
REUSE_BRANCH=false
VERIFY_TOPOLOGY=false
DRY_RUN=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo-dir) REPO_DIR="$2"; shift 2 ;;
    --branch) BRANCH="$2"; shift 2 ;;
    --sub-issue) SUB_ISSUE="$2"; shift 2 ;;
    --parent-issue) PARENT_ISSUE="$2"; shift 2 ;;
    --role) ROLE="$2"; shift 2 ;;
    --base-ref) BASE_REF="$2"; shift 2 ;;
    --worktree-path) WORKTREE_PATH="$2"; shift 2 ;;
    --conversation-id) CONVERSATION_ID="$2"; shift 2 ;;
    --surface) SURFACE="$2"; shift 2 ;;
    --prompt-digest) PROMPT_DIGEST="$2"; shift 2 ;;
    --seed-id) SEED_ID="$2"; shift 2 ;;
    --repo-url) REPO_URL_OVERRIDE="$2"; shift 2 ;;
    --policy) POLICY_PATH="$2"; shift 2 ;;
    --topology-policy) TOPOLOGY_POLICY_PATH="$2"; shift 2 ;;
    --out-seed) OUT_SEED_PATH="$2"; shift 2 ;;
    --fetch) DO_FETCH=true; shift ;;
    --reuse-branch) REUSE_BRANCH=true; shift ;;
    --verify-topology) VERIFY_TOPOLOGY=true; shift ;;
    --dry-run) DRY_RUN=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) agy_wf_die "unknown argument: $1" ;;
  esac
done

[[ -n "$BRANCH" ]] || agy_wf_die "--branch is required"
[[ -n "$SUB_ISSUE" ]] || agy_wf_die "--sub-issue is required"

agy_wf_validate_worker_branch "$BRANCH"
agy_wf_validate_positive_int "$SUB_ISSUE" "sub-issue"
agy_wf_validate_surface "$SURFACE"

if [[ -n "$PARENT_ISSUE" ]]; then
  agy_wf_validate_positive_int "$PARENT_ISSUE" "parent-issue"
  if [[ "$PARENT_ISSUE" == "$SUB_ISSUE" ]]; then
    agy_wf_die "sub-issue (#$SUB_ISSUE) must differ from parent-issue (#$PARENT_ISSUE)"
  fi
fi

if [[ -z "$ROLE" ]]; then
  if [[ "$BRANCH" == test/* ]]; then
    ROLE="test"
  else
    ROLE="feature"
  fi
fi
case "$ROLE" in
  feature|test) ;;
  *) agy_wf_die "worker role must be 'feature' or 'test', got '$ROLE'" ;;
esac

if [[ "$BASE_REF" != "refs/heads/integration/main" && "$BASE_REF" != "refs/remotes/origin/integration/main" ]]; then
  agy_wf_die "worker worktree must be created from 'refs/heads/integration/main' or 'refs/remotes/origin/integration/main', got '$BASE_REF'"
fi

PRIMARY_DIR="$(agy_wf_resolve_primary_worktree "$REPO_DIR")"
REPO_URL="$(agy_wf_detect_repo_url "$PRIMARY_DIR" "$REPO_URL_OVERRIDE")"
REPO_NAME="$(agy_wf_repo_name_from_url "$REPO_URL")"

if [[ "$DO_FETCH" == "true" ]]; then
  agy_wf_log "fetching origin integration/main..."
  git -C "$PRIMARY_DIR" fetch origin integration/main >&2
fi

BASE_COMMIT="$(agy_wf_resolve_ref_oid "$PRIMARY_DIR" "$BASE_REF" || true)"
[[ -n "$BASE_COMMIT" ]] || agy_wf_die "could not resolve base ref '$BASE_REF' in '$PRIMARY_DIR' (seed integration/main first)"

if [[ -z "$WORKTREE_PATH" ]]; then
  WORKTREE_PATH="$(agy_wf_default_worktree_path "$REPO_NAME" "$BRANCH")"
fi
WORKTREE_PATH="${WORKTREE_PATH%/}"

if [[ -z "$SEED_ID" ]]; then
  SEED_ID="seed-issue-${SUB_ISSUE}"
fi
SEED_ID="$(agy_wf_sanitize_seed_id "$SEED_ID")"

if [[ -z "$CONVERSATION_ID" ]]; then
  CONVERSATION_ID="conv-issue-${SUB_ISSUE}-${BASE_COMMIT:0:8}"
fi
if [[ -z "$PROMPT_DIGEST" ]]; then
  PROMPT_DIGEST="$(agy_wf_sha256_str "worker|${REPO_URL}|${BASE_REF}|${BASE_COMMIT}|${BRANCH}|${SUB_ISSUE}|${PARENT_ISSUE}")"
fi
agy_wf_validate_sha256 "$PROMPT_DIGEST" "prompt-digest"

PRE_TREE_JSON="$(agy_wf_build_tree_snapshot_from_commit "$PRIMARY_DIR" "$REPO_URL" "$BASE_REF" "$BASE_COMMIT")"
SEED_JSON="$(agy_wf_build_seed_json \
  "$SEED_ID" \
  "$CONVERSATION_ID" \
  "$SURFACE" \
  "$REPO_NAME" \
  "$PROMPT_DIGEST" \
  "$REPO_URL" \
  "$BASE_REF" \
  "$BASE_COMMIT" \
  "$ROLE" \
  "$BRANCH" \
  "$WORKTREE_PATH" \
  "false" \
  "$PRE_TREE_JSON")"

GUARD_SEED_ARGS=()
if [[ -n "$POLICY_PATH" ]]; then
  GUARD_SEED_ARGS+=(--policy "$POLICY_PATH")
fi

agy_wf_log "evaluating pre-seed contract gate via agy-admin guard seed..."
SEED_VERDICT="$(printf '%s\n' "$SEED_JSON" | agy_wf_run_guard_stdin seed ${GUARD_SEED_ARGS[@]+"${GUARD_SEED_ARGS[@]}"})"

if [[ "$DRY_RUN" == "true" ]]; then
  if [[ -n "$OUT_SEED_PATH" ]]; then
    mkdir -p "$(dirname -- "$OUT_SEED_PATH")"
    printf '%s\n' "$SEED_JSON" > "$OUT_SEED_PATH"
  fi
  jq -n \
    --arg action "dry-run" \
    --arg repository "$REPO_URL" \
    --arg seedId "$SEED_ID" \
    --arg role "$ROLE" \
    --arg baseRef "$BASE_REF" \
    --arg baseCommit "$BASE_COMMIT" \
    --arg targetBranch "$BRANCH" \
    --arg worktreePath "$WORKTREE_PATH" \
    --arg subIssue "$SUB_ISSUE" \
    --arg parentIssue "$PARENT_ISSUE" \
    --argjson seedVerdict "$SEED_VERDICT" \
    '{
      action: $action,
      repository: $repository,
      seedId: $seedId,
      role: $role,
      baseRef: $baseRef,
      baseCommit: $baseCommit,
      targetBranch: $targetBranch,
      worktreePath: $worktreePath,
      locked: false,
      subIssue: ($subIssue | tonumber),
      parentIssue: (if ($parentIssue | length) > 0 then ($parentIssue | tonumber) else null end),
      seedVerdict: $seedVerdict
    }'
  exit 0
fi

# Verify locked integration/main worktree is present before spawning a worker
HAS_LOCKED_INT=false
while IFS=$'\t' read -r _wt_p _wt_h wt_b wt_l _wt_pr; do
  if [[ "$wt_b" == "integration/main" && "$wt_l" == "true" ]]; then
    HAS_LOCKED_INT=true
    break
  fi
done < <(agy_wf_list_worktrees_tsv "$PRIMARY_DIR")
if [[ "$HAS_LOCKED_INT" != "true" ]]; then
  agy_wf_die "missing locked integration/main worktree; run workflow_seed_integration.sh first"
fi

[[ ! -e "$WORKTREE_PATH" ]] || agy_wf_die "target worker worktree path already exists: $WORKTREE_PATH"
mkdir -p "$(dirname -- "$WORKTREE_PATH")"

if git -C "$PRIMARY_DIR" show-ref --verify --quiet "refs/heads/${BRANCH}"; then
  if [[ "$REUSE_BRANCH" != "true" ]]; then
    agy_wf_die "branch '$BRANCH' already exists (pass --reuse-branch to attach an existing unattached branch)"
  fi
  agy_wf_log "attaching existing worker branch '$BRANCH' at '$WORKTREE_PATH'..."
  git -C "$PRIMARY_DIR" worktree add "$WORKTREE_PATH" "$BRANCH" >&2
else
  agy_wf_log "creating unlocked worker worktree '$WORKTREE_PATH' on '$BRANCH' from $BASE_REF ($BASE_COMMIT)..."
  git -C "$PRIMARY_DIR" worktree add -b "$BRANCH" "$WORKTREE_PATH" "$BASE_COMMIT" >&2
fi

if ! agy_wf_worktree_is_clean "$WORKTREE_PATH"; then
  agy_wf_die "post-create check failed: worker worktree '$WORKTREE_PATH' is not clean"
fi

HEAD_COMMIT="$(git -C "$WORKTREE_PATH" rev-parse HEAD)"
HEAD_TREE_VERDICT="null"
if [[ "$HEAD_COMMIT" == "$BASE_COMMIT" ]]; then
  POST_TREE_JSON="$(agy_wf_build_tree_snapshot_from_worktree "$WORKTREE_PATH" "$REPO_URL" "$BASE_REF" "$BASE_COMMIT")"
else
  # Keep #SyntheticHeadSeed.treeSnapshot honestly bound to immutable BASE_COMMIT
  # when HEAD_COMMIT != BASE_COMMIT (e.g., --reuse-branch with prior commits).
  POST_TREE_JSON="$PRE_TREE_JSON"
fi
POST_SEED_JSON="$(agy_wf_build_seed_json \
  "$SEED_ID" \
  "$CONVERSATION_ID" \
  "$SURFACE" \
  "$REPO_NAME" \
  "$PROMPT_DIGEST" \
  "$REPO_URL" \
  "$BASE_REF" \
  "$BASE_COMMIT" \
  "$ROLE" \
  "$BRANCH" \
  "$WORKTREE_PATH" \
  "false" \
  "$POST_TREE_JSON")"

agy_wf_log "verifying worker seed admission via agy-admin guard seed..."
POST_SEED_VERDICT="$(printf '%s\n' "$POST_SEED_JSON" | agy_wf_run_guard_stdin seed ${GUARD_SEED_ARGS[@]+"${GUARD_SEED_ARGS[@]}"})"

if [[ "$HEAD_COMMIT" != "$BASE_COMMIT" ]]; then
  HEAD_TREE_JSON="$(agy_wf_build_tree_snapshot_from_worktree "$WORKTREE_PATH" "$REPO_URL" "refs/heads/${BRANCH}" "$HEAD_COMMIT")"
  agy_wf_log "verifying live worker branch HEAD ($HEAD_COMMIT) via agy-admin guard tree..."
  HEAD_TREE_VERDICT="$(printf '%s\n' "$HEAD_TREE_JSON" | agy_wf_run_guard_stdin tree ${GUARD_SEED_ARGS[@]+"${GUARD_SEED_ARGS[@]}"})"
fi

if [[ -n "$OUT_SEED_PATH" ]]; then
  mkdir -p "$(dirname -- "$OUT_SEED_PATH")"
  printf '%s\n' "$POST_SEED_JSON" > "$OUT_SEED_PATH"
fi

TOPOLOGY_VERDICT="null"
if [[ "$VERIFY_TOPOLOGY" == "true" ]]; then
  TOPO_ARGS=()
  if [[ -n "$TOPOLOGY_POLICY_PATH" ]]; then
    TOPO_ARGS+=(--policy "$TOPOLOGY_POLICY_PATH")
  fi
  agy_wf_log "verifying live worktree topology via agy-admin guard topology..."
  TOPO_JSON="$(agy_wf_build_topology_snapshot "$PRIMARY_DIR" "$REPO_URL" "integration/main")"
  TOPOLOGY_VERDICT="$(printf '%s\n' "$TOPO_JSON" | agy_wf_run_guard_stdin topology ${TOPO_ARGS[@]+"${TOPO_ARGS[@]}"})"
fi

jq -n \
  --arg action "created" \
  --arg repository "$REPO_URL" \
  --arg seedId "$SEED_ID" \
  --arg role "$ROLE" \
  --arg baseRef "$BASE_REF" \
  --arg baseCommit "$BASE_COMMIT" \
  --arg headCommit "$HEAD_COMMIT" \
  --arg targetBranch "$BRANCH" \
  --arg worktreePath "$WORKTREE_PATH" \
  --arg subIssue "$SUB_ISSUE" \
  --arg parentIssue "$PARENT_ISSUE" \
  --argjson seedVerdict "$POST_SEED_VERDICT" \
  --argjson headTreeVerdict "$HEAD_TREE_VERDICT" \
  --argjson topologyVerdict "$TOPOLOGY_VERDICT" \
  '{
    action: $action,
    repository: $repository,
    seedId: $seedId,
    role: $role,
    baseRef: $baseRef,
    baseCommit: $baseCommit,
    headCommit: $headCommit,
    targetBranch: $targetBranch,
    worktreePath: $worktreePath,
    locked: false,
    subIssue: ($subIssue | tonumber),
    parentIssue: (if ($parentIssue | length) > 0 then ($parentIssue | tonumber) else null end),
    seedVerdict: $seedVerdict,
    headTreeVerdict: $headTreeVerdict,
    topologyVerdict: $topologyVerdict
  }'
