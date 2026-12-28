#!/usr/bin/env bash
# Stage 5a: Seed (or sync) the locked `integration/main` worktree from `main` HEAD
# (representing the milestone parent issue) fail-closed via `agy-admin guard seed`.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/workflow_lib.sh
source "$SCRIPT_DIR/workflow_lib.sh"

usage() {
  cat <<'EOF'
Usage: workflow_seed_integration.sh [options]

Seeds (or syncs) the locked `integration/main` worktree under ~/src/worktrees/<repo>/integration-main
from `main` HEAD, verifying pre- and post-seed admission through `agy-admin guard seed`.

Options:
  --repo-dir <dir>            Git repository directory (default: current directory)
  --base-ref <ref>            Base ref on main (default: refs/heads/main; allows refs/remotes/origin/main)
  --worktree-path <path>      Target worktree path (default: $HOME/src/worktrees/<repo>/integration-main)
  --lock-reason <text>        Git worktree lock reason (default: "permanent HEAD@main integration worktree")
  --parent-issue <num>        Parent issue number represented by integration/main (optional)
  --milestone <num>           Milestone number (optional)
  --conversation-id <id>      Conversation ID for seed binding (default: $AGY_CONVERSATION_ID or generated)
  --surface <cli|desktop>     Antigravity surface (default: cli)
  --prompt-digest <sha256>    64-hex SHA-256 prompt digest (default: derived from seed metadata)
  --seed-id <id>              Seed ID (default: seed-integration-main)
  --repo-url <https-url>      GitHub HTTPS URL override (defaults to normalized origin URL)
  --policy <file>             Optional JSON tree policy file passed to `agy-admin guard seed`
  --fetch                     Run `git fetch origin main` before resolving base ref
  --sync                      Sync an existing locked integration/main worktree with base ref
  --merge                     With --sync, allow `--no-ff` merge if integration/main is ahead of main
  --verify-topology           Run `agy-admin guard topology` after seeding/syncing
  --topology-policy <file>    Optional JSON hygiene policy file for `--verify-topology`
  --out-seed <file>           Write admitted #SyntheticHeadSeed JSON to <file>
  --dry-run                   Validate seed payload via `agy-admin guard seed` without mutating git
  -h, --help                  Show this help
EOF
}

agy_wf_require_cmd git
agy_wf_require_cmd jq

REPO_DIR="."
BASE_REF="refs/heads/main"
WORKTREE_PATH=""
LOCK_REASON="permanent HEAD@main integration worktree"
PARENT_ISSUE=""
MILESTONE=""
CONVERSATION_ID="${AGY_CONVERSATION_ID:-}"
SURFACE="cli"
PROMPT_DIGEST=""
SEED_ID="seed-integration-main"
REPO_URL_OVERRIDE=""
POLICY_PATH=""
TOPOLOGY_POLICY_PATH=""
OUT_SEED_PATH=""
DO_FETCH=false
DO_SYNC=false
ALLOW_MERGE=false
VERIFY_TOPOLOGY=false
DRY_RUN=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo-dir) REPO_DIR="$2"; shift 2 ;;
    --base-ref) BASE_REF="$2"; shift 2 ;;
    --worktree-path) WORKTREE_PATH="$2"; shift 2 ;;
    --lock-reason) LOCK_REASON="$2"; shift 2 ;;
    --parent-issue) PARENT_ISSUE="$2"; shift 2 ;;
    --milestone) MILESTONE="$2"; shift 2 ;;
    --conversation-id) CONVERSATION_ID="$2"; shift 2 ;;
    --surface) SURFACE="$2"; shift 2 ;;
    --prompt-digest) PROMPT_DIGEST="$2"; shift 2 ;;
    --seed-id) SEED_ID="$2"; shift 2 ;;
    --repo-url) REPO_URL_OVERRIDE="$2"; shift 2 ;;
    --policy) POLICY_PATH="$2"; shift 2 ;;
    --topology-policy) TOPOLOGY_POLICY_PATH="$2"; shift 2 ;;
    --out-seed) OUT_SEED_PATH="$2"; shift 2 ;;
    --fetch) DO_FETCH=true; shift ;;
    --sync) DO_SYNC=true; shift ;;
    --merge) ALLOW_MERGE=true; shift ;;
    --verify-topology) VERIFY_TOPOLOGY=true; shift ;;
    --dry-run) DRY_RUN=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) agy_wf_die "unknown argument: $1" ;;
  esac
done

agy_wf_validate_surface "$SURFACE"
if [[ -n "$PARENT_ISSUE" ]]; then
  agy_wf_validate_positive_int "$PARENT_ISSUE" "parent-issue"
fi
if [[ -n "$MILESTONE" ]]; then
  agy_wf_validate_positive_int "$MILESTONE" "milestone"
fi
if [[ "$BASE_REF" != "refs/heads/main" && "$BASE_REF" != "refs/remotes/origin/main" ]]; then
  agy_wf_die "integration/main must be seeded from 'refs/heads/main' or 'refs/remotes/origin/main', got '$BASE_REF'"
fi

PRIMARY_DIR="$(agy_wf_resolve_primary_worktree "$REPO_DIR")"
REPO_URL="$(agy_wf_detect_repo_url "$PRIMARY_DIR" "$REPO_URL_OVERRIDE")"
REPO_NAME="$(agy_wf_repo_name_from_url "$REPO_URL")"

if [[ "$DO_FETCH" == "true" ]]; then
  agy_wf_log "fetching origin main..."
  git -C "$PRIMARY_DIR" fetch origin main >&2
fi

BASE_COMMIT="$(agy_wf_resolve_ref_oid "$PRIMARY_DIR" "$BASE_REF" || true)"
[[ -n "$BASE_COMMIT" ]] || agy_wf_die "could not resolve base ref '$BASE_REF' in '$PRIMARY_DIR'"

if [[ -z "$WORKTREE_PATH" ]]; then
  WORKTREE_PATH="$(agy_wf_default_worktree_path "$REPO_NAME" "integration/main")"
fi
WORKTREE_PATH="${WORKTREE_PATH%/}"

SEED_ID="$(agy_wf_sanitize_seed_id "$SEED_ID")"
if [[ -z "$CONVERSATION_ID" ]]; then
  CONVERSATION_ID="conv-integration-${BASE_COMMIT:0:12}"
fi
if [[ -z "$PROMPT_DIGEST" ]]; then
  PROMPT_DIGEST="$(agy_wf_sha256_str "integration|${REPO_URL}|${BASE_REF}|${BASE_COMMIT}|${MILESTONE}|${PARENT_ISSUE}")"
fi
agy_wf_validate_sha256 "$PROMPT_DIGEST" "prompt-digest"

if [[ -n "$PARENT_ISSUE" && "$LOCK_REASON" == "permanent HEAD@main integration worktree" ]]; then
  LOCK_REASON="permanent HEAD@main integration worktree (parent issue #${PARENT_ISSUE})"
fi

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
  "integration" \
  "integration/main" \
  "$WORKTREE_PATH" \
  "true" \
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
    --arg baseRef "$BASE_REF" \
    --arg baseCommit "$BASE_COMMIT" \
    --arg targetBranch "integration/main" \
    --arg worktreePath "$WORKTREE_PATH" \
    --arg seedId "$SEED_ID" \
    --arg parentIssue "$PARENT_ISSUE" \
    --arg milestone "$MILESTONE" \
    --argjson seedVerdict "$SEED_VERDICT" \
    '{
      action: $action,
      repository: $repository,
      seedId: $seedId,
      baseRef: $baseRef,
      baseCommit: $baseCommit,
      targetBranch: $targetBranch,
      worktreePath: $worktreePath,
      locked: true,
      parentIssue: (if ($parentIssue | length) > 0 then ($parentIssue | tonumber) else null end),
      milestone: (if ($milestone | length) > 0 then ($milestone | tonumber) else null end),
      seedVerdict: $seedVerdict
    }'
  exit 0
fi

# Check whether an integration/main worktree already exists
EXISTING_PATH=""
EXISTING_LOCKED="false"
while IFS=$'\t' read -r wt_p _wt_h wt_b wt_l _wt_pr; do
  if [[ "$wt_b" == "integration/main" ]]; then
    EXISTING_PATH="$wt_p"
    EXISTING_LOCKED="$wt_l"
    break
  fi
done < <(agy_wf_list_worktrees_tsv "$PRIMARY_DIR")

ACTION="seeded"
if [[ -n "$EXISTING_PATH" ]]; then
  if [[ "$DO_SYNC" != "true" ]]; then
    agy_wf_die "integration/main worktree already exists at '$EXISTING_PATH' (pass --sync to sync with $BASE_REF)"
  fi
  WORKTREE_PATH="$EXISTING_PATH"
  if ! agy_wf_worktree_is_clean "$WORKTREE_PATH"; then
    agy_wf_die "existing integration/main worktree '$WORKTREE_PATH' is dirty; clean it before --sync"
  fi
  if [[ "$EXISTING_LOCKED" != "true" ]]; then
    agy_wf_log "locking existing integration/main worktree..."
    git -C "$PRIMARY_DIR" worktree lock --reason "$LOCK_REASON" "$WORKTREE_PATH" >&2
  fi
  if agy_wf_is_ancestor "$WORKTREE_PATH" "$BASE_COMMIT" "HEAD"; then
    agy_wf_log "integration/main already contains $BASE_COMMIT; no sync merge needed"
    ACTION="synced-noop"
  elif git -C "$WORKTREE_PATH" merge --ff-only "$BASE_COMMIT" >&2 2>/dev/null; then
    agy_wf_log "fast-forwarded integration/main to $BASE_COMMIT"
    ACTION="synced-ff"
  elif [[ "$ALLOW_MERGE" == "true" ]]; then
    git -C "$WORKTREE_PATH" merge --no-ff --no-edit -m "Sync integration/main with ${BASE_REF} (${BASE_COMMIT:0:7})" "$BASE_COMMIT" >&2
    ACTION="synced-merge"
  else
    agy_wf_die "integration/main has diverged from $BASE_REF ($BASE_COMMIT); pass --merge with --sync to record a --no-ff sync commit"
  fi
else
  [[ ! -e "$WORKTREE_PATH" ]] || agy_wf_die "target worktree path already exists: $WORKTREE_PATH"
  mkdir -p "$(dirname -- "$WORKTREE_PATH")"
  if git -C "$PRIMARY_DIR" show-ref --verify --quiet refs/heads/integration/main; then
    agy_wf_log "attaching existing integration/main branch at '$WORKTREE_PATH'..."
    git -C "$PRIMARY_DIR" worktree add "$WORKTREE_PATH" integration/main >&2
    if ! agy_wf_is_ancestor "$WORKTREE_PATH" "$BASE_COMMIT" "HEAD"; then
      if git -C "$WORKTREE_PATH" merge --ff-only "$BASE_COMMIT" >&2 2>/dev/null; then
        :
      elif [[ "$ALLOW_MERGE" == "true" ]]; then
        git -C "$WORKTREE_PATH" merge --no-ff --no-edit -m "Sync integration/main with ${BASE_REF} (${BASE_COMMIT:0:7})" "$BASE_COMMIT" >&2
      else
        git -C "$PRIMARY_DIR" worktree remove "$WORKTREE_PATH" >&2 || true
        agy_wf_die "existing branch integration/main does not contain $BASE_COMMIT; pass --merge or fast-forward integration/main first"
      fi
    fi
  else
    agy_wf_log "creating integration/main worktree at '$WORKTREE_PATH' from $BASE_REF ($BASE_COMMIT)..."
    git -C "$PRIMARY_DIR" worktree add -b integration/main "$WORKTREE_PATH" "$BASE_COMMIT" >&2
  fi
  agy_wf_log "locking integration/main worktree..."
  git -C "$PRIMARY_DIR" worktree lock --reason "$LOCK_REASON" "$WORKTREE_PATH" >&2
fi

# Post-creation/post-sync fail-closed verification of live worktree tree snapshot
if ! agy_wf_worktree_is_clean "$WORKTREE_PATH"; then
  agy_wf_die "post-seed check failed: integration/main worktree '$WORKTREE_PATH' is not clean"
fi

HEAD_COMMIT="$(git -C "$WORKTREE_PATH" rev-parse HEAD)"
HEAD_TREE_VERDICT="null"
if [[ "$HEAD_COMMIT" == "$BASE_COMMIT" ]]; then
  POST_TREE_JSON="$(agy_wf_build_tree_snapshot_from_worktree "$WORKTREE_PATH" "$REPO_URL" "$BASE_REF" "$BASE_COMMIT")"
else
  # Keep #SyntheticHeadSeed.treeSnapshot honestly bound to immutable BASE_COMMIT
  # when HEAD_COMMIT != BASE_COMMIT (e.g., --sync on an advanced/merged integration/main).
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
  "integration" \
  "integration/main" \
  "$WORKTREE_PATH" \
  "true" \
  "$POST_TREE_JSON")"

agy_wf_log "verifying integration/main seed admission via agy-admin guard seed..."
POST_SEED_VERDICT="$(printf '%s\n' "$POST_SEED_JSON" | agy_wf_run_guard_stdin seed ${GUARD_SEED_ARGS[@]+"${GUARD_SEED_ARGS[@]}"})"

if [[ "$HEAD_COMMIT" != "$BASE_COMMIT" ]]; then
  HEAD_TREE_JSON="$(agy_wf_build_tree_snapshot_from_worktree "$WORKTREE_PATH" "$REPO_URL" "refs/heads/integration/main" "$HEAD_COMMIT")"
  agy_wf_log "verifying live integration/main HEAD ($HEAD_COMMIT) via agy-admin guard tree..."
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
  --arg action "$ACTION" \
  --arg repository "$REPO_URL" \
  --arg seedId "$SEED_ID" \
  --arg baseRef "$BASE_REF" \
  --arg baseCommit "$BASE_COMMIT" \
  --arg headCommit "$HEAD_COMMIT" \
  --arg targetBranch "integration/main" \
  --arg worktreePath "$WORKTREE_PATH" \
  --arg parentIssue "$PARENT_ISSUE" \
  --arg milestone "$MILESTONE" \
  --argjson seedVerdict "$POST_SEED_VERDICT" \
  --argjson headTreeVerdict "$HEAD_TREE_VERDICT" \
  --argjson topologyVerdict "$TOPOLOGY_VERDICT" \
  '{
    action: $action,
    repository: $repository,
    seedId: $seedId,
    baseRef: $baseRef,
    baseCommit: $baseCommit,
    headCommit: $headCommit,
    targetBranch: $targetBranch,
    worktreePath: $worktreePath,
    locked: true,
    parentIssue: (if ($parentIssue | length) > 0 then ($parentIssue | tonumber) else null end),
    milestone: (if ($milestone | length) > 0 then ($milestone | tonumber) else null end),
    seedVerdict: $seedVerdict,
    headTreeVerdict: $headTreeVerdict,
    topologyVerdict: $topologyVerdict
  }'
