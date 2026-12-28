#!/usr/bin/env bash
# Stage 7: Immediately remove and prune merged worker worktrees (`git worktree remove`
# + `git worktree prune`), clean up merged local worker branches, and verify
# post-cleanup compliance via `agy-admin guard topology` (and optional `guard workflow`).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/workflow_lib.sh
source "$SCRIPT_DIR/workflow_lib.sh"

usage() {
  cat <<'EOF'
Usage: workflow_cleanup_worktree.sh (--worktree <path> | --branch <name> | --all-merged) [options]

Immediately removes merged worker worktrees, runs `git worktree prune`, deletes
merged local worker branches, and verifies the resulting repository topology via
`agy-admin guard topology` (and optionally `agy-admin guard workflow`).

Refuses fail-closed to remove the primary `main` worktree, the `integration/main`
worktree, or any locked worktree.

Target selection (at least one required):
  --worktree <path>           Remove a specific worker worktree path
  --branch <name>             Remove the worker worktree checked out on <name>
  --all-merged                Remove all unlocked worker worktrees merged into integration/main or main

Options:
  --repo-dir <dir>            Git repository directory (default: current directory)
  --integration-branch <name> Integration branch name (default: integration/main)
  --sync-integration          Fetch `origin/integration/main` and ff-only update locked integration worktree first
  --include-at-head           With --all-merged, also prune worker trees sitting at integration/main HEAD
  --keep-branch               Keep the local worker branch after removing its worktree
  --allow-unmerged            Allow removing an unmerged/abandoned worker worktree (explicit opt-in)
  --force-dirty               Allow removing a dirty worker worktree via `git worktree remove --force`
  --repo-url <https-url>      GitHub HTTPS URL override (defaults to normalized origin URL)
  --policy <file>             Optional JSON hygiene policy file passed to `agy-admin guard topology`
  --workflow-input <file>     Optional #BasicWorkflowEnvelope JSON to verify via `agy-admin guard workflow`
                              after injecting `status: "cleaned_up"` and live post-cleanup `worktree.topology`
  --dry-run                   Show planned removals and run current topology check without mutating git
  -h, --help                  Show this help
EOF
}

agy_wf_require_cmd git
agy_wf_require_cmd jq

REPO_DIR="."
TARGET_WORKTREE=""
TARGET_BRANCH=""
ALL_MERGED=false
INTEGRATION_BRANCH="integration/main"
SYNC_INTEGRATION=false
INCLUDE_AT_HEAD=false
KEEP_BRANCH=false
ALLOW_UNMERGED=false
FORCE_DIRTY=false
REPO_URL_OVERRIDE=""
POLICY_PATH=""
WORKFLOW_INPUT=""
DRY_RUN=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo-dir) REPO_DIR="$2"; shift 2 ;;
    --worktree) TARGET_WORKTREE="$2"; shift 2 ;;
    --branch) TARGET_BRANCH="$2"; shift 2 ;;
    --all-merged) ALL_MERGED=true; shift ;;
    --integration-branch) INTEGRATION_BRANCH="$2"; shift 2 ;;
    --sync-integration) SYNC_INTEGRATION=true; shift ;;
    --include-at-head) INCLUDE_AT_HEAD=true; shift ;;
    --keep-branch) KEEP_BRANCH=true; shift ;;
    --allow-unmerged) ALLOW_UNMERGED=true; shift ;;
    --force-dirty) FORCE_DIRTY=true; shift ;;
    --repo-url) REPO_URL_OVERRIDE="$2"; shift 2 ;;
    --policy) POLICY_PATH="$2"; shift 2 ;;
    --workflow-input) WORKFLOW_INPUT="$2"; shift 2 ;;
    --dry-run) DRY_RUN=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) agy_wf_die "unknown argument: $1" ;;
  esac
done

if [[ -z "$TARGET_WORKTREE" && -z "$TARGET_BRANCH" && "$ALL_MERGED" != "true" ]]; then
  agy_wf_die "specify --worktree <path>, --branch <name>, or --all-merged"
fi

PRIMARY_DIR="$(agy_wf_resolve_primary_worktree "$REPO_DIR")"
PRIMARY_CANON="$(agy_wf_canon_path "$PRIMARY_DIR")"
REPO_URL="$(agy_wf_detect_repo_url "$PRIMARY_DIR" "$REPO_URL_OVERRIDE")"

if [[ "$SYNC_INTEGRATION" == "true" && "$DRY_RUN" != "true" ]]; then
  agy_wf_log "fetching origin ${INTEGRATION_BRANCH}..."
  git -C "$PRIMARY_DIR" fetch origin "${INTEGRATION_BRANCH}" >&2
  INT_PATH=""
  while IFS=$'\t' read -r wt_p _wt_h wt_b _wt_l _wt_pr; do
    if [[ "$wt_b" == "$INTEGRATION_BRANCH" ]]; then
      INT_PATH="$wt_p"
      break
    fi
  done < <(agy_wf_list_worktrees_tsv "$PRIMARY_DIR")
  if [[ -n "$INT_PATH" && -d "$INT_PATH" ]]; then
    if ! agy_wf_worktree_is_clean "$INT_PATH"; then
      agy_wf_die "locked integration worktree '$INT_PATH' is dirty; refusing --sync-integration"
    fi
    agy_wf_log "fast-forwarding '$INT_PATH' to origin/${INTEGRATION_BRANCH}..."
    git -C "$INT_PATH" merge --ff-only "refs/remotes/origin/${INTEGRATION_BRANCH}" >&2
  fi
fi

INT_REF="refs/heads/${INTEGRATION_BRANCH}"
INT_OID="$(agy_wf_resolve_ref_oid "$PRIMARY_DIR" "$INT_REF" || true)"
if [[ -z "$INT_OID" ]]; then
  INT_REF="refs/remotes/origin/${INTEGRATION_BRANCH}"
  INT_OID="$(agy_wf_resolve_ref_oid "$PRIMARY_DIR" "$INT_REF" || true)"
fi

MAIN_REF="refs/heads/main"
MAIN_OID="$(agy_wf_resolve_ref_oid "$PRIMARY_DIR" "$MAIN_REF" || true)"
if [[ -z "$MAIN_OID" ]]; then
  MAIN_REF="refs/remotes/origin/main"
  MAIN_OID="$(agy_wf_resolve_ref_oid "$PRIMARY_DIR" "$MAIN_REF" || true)"
fi

TARGET_WT_CANON=""
if [[ -n "$TARGET_WORKTREE" ]]; then
  TARGET_WT_CANON="$(agy_wf_canon_path "$TARGET_WORKTREE")"
fi

# Collect candidate removals as TSV: path \t branch \t head \t locked \t prunable
CANDIDATES=()
MATCHED_EXPLICIT=false
while IFS=$'\t' read -r wt_p wt_h wt_b wt_l wt_pr; do
  [[ -n "$wt_p" ]] || continue
  wt_canon="$(agy_wf_canon_path "$wt_p")"

  is_target=false
  if [[ -n "$TARGET_WT_CANON" && "$wt_canon" == "$TARGET_WT_CANON" ]]; then
    is_target=true
    MATCHED_EXPLICIT=true
  elif [[ -n "$TARGET_BRANCH" && "$wt_b" == "$TARGET_BRANCH" ]]; then
    is_target=true
    MATCHED_EXPLICIT=true
  elif [[ "$ALL_MERGED" == "true" ]]; then
    # Only consider worker worktrees (never main or integration/main)
    if [[ "$wt_canon" != "$PRIMARY_CANON" && "$wt_b" != "main" && "$wt_b" != "$INTEGRATION_BRANCH" && "$wt_l" != "true" ]]; then
      is_at_int_head=false
      if [[ -n "$INT_OID" && "$wt_h" == "$INT_OID" ]]; then
        is_at_int_head=true
      fi
      is_merged=false
      if [[ -n "$INT_OID" && -n "$wt_h" ]] && agy_wf_is_ancestor "$PRIMARY_DIR" "$wt_h" "$INT_REF"; then
        if [[ "$is_at_int_head" == "false" || "$INCLUDE_AT_HEAD" == "true" ]]; then
          is_merged=true
        fi
      elif [[ -n "$MAIN_OID" && -n "$wt_h" ]] && agy_wf_is_ancestor "$PRIMARY_DIR" "$wt_h" "$MAIN_REF"; then
        if [[ "$wt_h" != "$MAIN_OID" || "$INCLUDE_AT_HEAD" == "true" ]]; then
          is_merged=true
        fi
      fi
      if [[ "$is_merged" == "true" || "$wt_pr" == "true" ]]; then
        is_target=true
      fi
    fi
  fi

  if [[ "$is_target" == "true" ]]; then
    # Hard safety guardrails: NEVER remove primary, main, integration/main, or locked worktrees.
    if [[ "$wt_canon" == "$PRIMARY_CANON" || "$wt_b" == "main" ]]; then
      agy_wf_die "refusing to remove primary/main worktree '$wt_p' (branch '$wt_b')"
    fi
    if [[ "$wt_b" == "$INTEGRATION_BRANCH" ]]; then
      agy_wf_die "refusing to remove permanent integration worktree '$wt_p' (branch '$wt_b')"
    fi
    if [[ "$wt_l" == "true" ]]; then
      agy_wf_die "refusing to remove locked worktree '$wt_p' (branch '$wt_b')"
    fi

    # Check merge ancestry against integration/main or main for every candidate
    merged_ok=false
    if [[ -n "$INT_OID" && -n "$wt_h" ]] && agy_wf_is_ancestor "$PRIMARY_DIR" "$wt_h" "$INT_REF"; then
      merged_ok=true
    elif [[ -n "$MAIN_OID" && -n "$wt_h" ]] && agy_wf_is_ancestor "$PRIMARY_DIR" "$wt_h" "$MAIN_REF"; then
      merged_ok=true
    fi

    # Verify merge ancestry unless --allow-unmerged was explicitly passed
    if [[ "$ALLOW_UNMERGED" != "true" && "$wt_pr" != "true" && "$merged_ok" != "true" ]]; then
      agy_wf_die "worker worktree '$wt_p' (branch '$wt_b', HEAD $wt_h) is not merged into '$INTEGRATION_BRANCH' (pass --allow-unmerged to override)"
    fi

    # Verify clean working tree unless --force-dirty or prunable
    if [[ "$FORCE_DIRTY" != "true" && "$wt_pr" != "true" && -d "$wt_p" ]]; then
      if ! agy_wf_worktree_is_clean "$wt_p"; then
        agy_wf_die "worker worktree '$wt_p' (branch '$wt_b') has uncommitted or untracked changes (pass --force-dirty to override)"
      fi
    fi

    CANDIDATES+=("${wt_p}"$'\t'"${wt_b}"$'\t'"${wt_h}"$'\t'"${wt_pr}"$'\t'"${merged_ok}")
  fi
done < <(agy_wf_list_worktrees_tsv "$PRIMARY_DIR")

if [[ ( -n "$TARGET_WORKTREE" || -n "$TARGET_BRANCH" ) && "$MATCHED_EXPLICIT" != "true" ]]; then
  agy_wf_die "no matching worktree found for target (--worktree='${TARGET_WORKTREE}' --branch='${TARGET_BRANCH}')"
fi

TOPO_ARGS=()
if [[ -n "$POLICY_PATH" ]]; then
  TOPO_ARGS+=(--policy "$POLICY_PATH")
fi

if [[ "$DRY_RUN" == "true" ]]; then
  PLANNED_JSON="$(
    for row in ${CANDIDATES[@]+"${CANDIDATES[@]}"}; do
      IFS=$'\t' read -r p b h pr _merged <<<"$row"
      jq -n --arg path "$p" --arg branch "$b" --arg headCommit "$h" --argjson prunable "$pr" \
        '{path: $path, branch: $branch, headCommit: $headCommit, prunable: $prunable}'
    done | jq -s '.'
  )"
  TOPO_JSON="$(agy_wf_build_topology_snapshot "$PRIMARY_DIR" "$REPO_URL" "$INTEGRATION_BRANCH")"
  set +e
  TOPO_VERDICT="$(printf '%s\n' "$TOPO_JSON" | agy_wf_run_guard_stdin topology ${TOPO_ARGS[@]+"${TOPO_ARGS[@]}"})"
  set -e
  if [[ -z "$TOPO_VERDICT" ]]; then
    TOPO_VERDICT="null"
  fi
  jq -n \
    --arg action "dry-run" \
    --arg repository "$REPO_URL" \
    --argjson plannedRemovals "$PLANNED_JSON" \
    --argjson currentTopologyVerdict "$TOPO_VERDICT" \
    '{
      action: $action,
      repository: $repository,
      plannedRemovals: $plannedRemovals,
      currentTopologyVerdict: $currentTopologyVerdict
    }'
  exit 0
fi

REMOVED_PATHS=()
DELETED_BRANCHES=()

for row in ${CANDIDATES[@]+"${CANDIDATES[@]}"}; do
  IFS=$'\t' read -r wt_p wt_b _wt_h wt_pr wt_merged <<<"$row"
  if [[ "$wt_pr" == "true" || ! -d "$wt_p" ]]; then
    agy_wf_log "marking missing/prunable worktree '$wt_p' for git worktree prune..."
  else
    REMOVE_ARGS=()
    if [[ "$FORCE_DIRTY" == "true" ]]; then
      REMOVE_ARGS+=(--force)
    fi
    agy_wf_log "removing worker worktree '$wt_p' (branch '$wt_b')..."
    git -C "$PRIMARY_DIR" worktree remove ${REMOVE_ARGS[@]+"${REMOVE_ARGS[@]}"} "$wt_p" >&2
  fi
  REMOVED_PATHS+=("$wt_p")

  if [[ "$KEEP_BRANCH" != "true" && -n "$wt_b" && "$wt_b" != "HEAD" ]]; then
    if git -C "$PRIMARY_DIR" show-ref --verify --quiet "refs/heads/${wt_b}"; then
      # Merge ancestry against integration/main (or main) was already verified above;
      # use `branch -D` so deletion does not fail when $PRIMARY_DIR HEAD is `main`
      # and the worker's remote tracking ref has already been pruned.
      if [[ "$wt_merged" == "true" || "$ALLOW_UNMERGED" == "true" ]]; then
        agy_wf_log "deleting local worker branch '$wt_b'..."
        git -C "$PRIMARY_DIR" branch -D "$wt_b" >&2
        DELETED_BRANCHES+=("$wt_b")
      else
        agy_wf_log "keeping unmerged local branch '$wt_b' from prunable worktree (pass --allow-unmerged to force-delete)"
      fi
    fi
  fi
done

agy_wf_log "running git worktree prune..."
git -C "$PRIMARY_DIR" worktree prune >&2

agy_wf_log "verifying post-cleanup worktree topology via agy-admin guard topology..."
POST_TOPO_JSON="$(agy_wf_build_topology_snapshot "$PRIMARY_DIR" "$REPO_URL" "$INTEGRATION_BRANCH")"
TOPO_VERDICT="$(printf '%s\n' "$POST_TOPO_JSON" | agy_wf_run_guard_stdin topology ${TOPO_ARGS[@]+"${TOPO_ARGS[@]}"})"

PRUNED_COUNT="${#REMOVED_PATHS[@]}"

WORKFLOW_VERDICT="null"
if [[ -n "$WORKFLOW_INPUT" ]]; then
  [[ -f "$WORKFLOW_INPUT" ]] || agy_wf_die "workflow input file not found: $WORKFLOW_INPUT"
  agy_wf_log "verifying cleaned_up workflow envelope via agy-admin guard workflow..."
  UPDATED_ENVELOPE="$(
    jq \
      --argjson topo "$POST_TOPO_JSON" \
      --argjson pruned "$PRUNED_COUNT" \
      '
        .status = "cleaned_up"
        | .worktree.topology = $topo
        | if (.stageSpans | type) == "array" then
            .stageSpans |= map(
              if .stage == "cleanup" then
                .span.attributes["agy.workflow.pruned_worktree_count"] = $pruned
              else
                .
              end
            )
          else
            .
          end
      ' "$WORKFLOW_INPUT"
  )"
  WORKFLOW_VERDICT="$(printf '%s\n' "$UPDATED_ENVELOPE" | agy_wf_run_guard_stdin workflow)"
fi

REMOVED_JSON="$(printf '%s\n' ${REMOVED_PATHS[@]+"${REMOVED_PATHS[@]}"} | jq -Rn '[inputs | select(length > 0)]')"
BRANCHES_JSON="$(printf '%s\n' ${DELETED_BRANCHES[@]+"${DELETED_BRANCHES[@]}"} | jq -Rn '[inputs | select(length > 0)]')"

jq -n \
  --arg action "cleaned" \
  --arg repository "$REPO_URL" \
  --argjson prunedCount "$PRUNED_COUNT" \
  --argjson removedWorktrees "$REMOVED_JSON" \
  --argjson deletedBranches "$BRANCHES_JSON" \
  --argjson topologyVerdict "$TOPO_VERDICT" \
  --argjson workflowVerdict "$WORKFLOW_VERDICT" \
  '{
    action: $action,
    repository: $repository,
    prunedCount: $prunedCount,
    removedWorktrees: $removedWorktrees,
    deletedBranches: $deletedBranches,
    topologyVerdict: $topologyVerdict,
    workflowVerdict: $workflowVerdict
  }'
