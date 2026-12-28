#!/usr/bin/env bash
# Live snapshot builder and contract verification CLI for agy-admin Basic Workflow.
# Emits contract-shaped JSON snapshots and evaluates them fail-closed via
# `agy-admin guard <seed|topology|workflow|merge|span>`.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/workflow_lib.sh
source "$SCRIPT_DIR/workflow_lib.sh"

usage() {
  cat <<'EOF'
Usage: workflow_verify.sh <subcommand> [options]

Subcommands:
  snapshot-tree      [--repo-dir <dir>] [--ref <ref>] [--commit <oid>] [--repo-url <url>]
                     Emit a basic_workflow.#TreeSnapshot JSON for the live worktree (or --commit).

  snapshot-topology  [--repo-dir <dir>] [--integration-branch <name>] [--repo-url <url>]
                     Emit a basic_workflow.#WorktreeTopologySnapshot JSON from `git worktree list --porcelain`.

  tree               [--repo-dir <dir>] [--ref <ref>] [--commit <oid>] [--repo-url <url>] [--policy <file>]
                     Build #TreeSnapshot JSON and evaluate via `agy-admin guard tree`.

  topology           [--repo-dir <dir>] [--integration-branch <name>] [--repo-url <url>] [--policy <file>]
                     Build live topology snapshot and evaluate via `agy-admin guard topology`.

  seed               --role <integration|feature|test> --branch <name> --worktree-path <path>
                     [--base-ref <ref>] [--locked <true|false>] [--repo-dir <dir>] [--repo-url <url>]
                     [--conversation-id <id>] [--surface <cli|desktop>] [--prompt-digest <sha256>]
                     [--seed-id <id>] [--policy <file>]
                     Build #SyntheticHeadSeed JSON and evaluate via `agy-admin guard seed`.

  workflow           --input <envelope.json>
                     Evaluate #BasicWorkflowEnvelope JSON via `agy-admin guard workflow`.

  merge              --input <evidence.json> [--policy <file>]
                     Evaluate #MergeEvidence JSON via `agy-admin guard merge`.

  span               [--input <attrs.json>] [--redaction=true|false]
                     Evaluate OTel span attributes via `agy-admin guard span`.
EOF
}

agy_wf_require_cmd git
agy_wf_require_cmd jq

if [[ $# -eq 0 ]]; then
  usage >&2
  exit 2
fi

SUBCMD="$1"
shift

case "$SUBCMD" in
  -h|--help|help)
    usage
    exit 0
    ;;

  snapshot-tree)
    REPO_DIR="."
    REF=""
    COMMIT=""
    REPO_URL_OVERRIDE=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --repo-dir) REPO_DIR="$2"; shift 2 ;;
        --ref) REF="$2"; shift 2 ;;
        --commit) COMMIT="$2"; shift 2 ;;
        --repo-url) REPO_URL_OVERRIDE="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) agy_wf_die "unknown argument: $1" ;;
      esac
    done
    WT_ROOT="$(agy_wf_resolve_repo_root "$REPO_DIR")"
    REPO_URL="$(agy_wf_detect_repo_url "$WT_ROOT" "$REPO_URL_OVERRIDE")"
    if [[ -z "$REF" ]]; then
      REF="$(git -C "$WT_ROOT" symbolic-ref --quiet HEAD 2>/dev/null || printf 'refs/heads/main')"
    fi
    if [[ -n "$COMMIT" ]]; then
      COMMIT_OID="$(agy_wf_resolve_ref_oid "$WT_ROOT" "$COMMIT")"
      agy_wf_build_tree_snapshot_from_commit "$WT_ROOT" "$REPO_URL" "$REF" "$COMMIT_OID"
    else
      COMMIT_OID="$(git -C "$WT_ROOT" rev-parse HEAD)"
      agy_wf_build_tree_snapshot_from_worktree "$WT_ROOT" "$REPO_URL" "$REF" "$COMMIT_OID"
    fi
    ;;

  snapshot-topology)
    REPO_DIR="."
    INTEGRATION_BRANCH="integration/main"
    REPO_URL_OVERRIDE=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --repo-dir) REPO_DIR="$2"; shift 2 ;;
        --integration-branch) INTEGRATION_BRANCH="$2"; shift 2 ;;
        --repo-url) REPO_URL_OVERRIDE="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) agy_wf_die "unknown argument: $1" ;;
      esac
    done
    PRIMARY_DIR="$(agy_wf_resolve_primary_worktree "$REPO_DIR")"
    REPO_URL="$(agy_wf_detect_repo_url "$PRIMARY_DIR" "$REPO_URL_OVERRIDE")"
    agy_wf_build_topology_snapshot "$PRIMARY_DIR" "$REPO_URL" "$INTEGRATION_BRANCH"
    ;;

  tree)
    REPO_DIR="."
    REF=""
    COMMIT=""
    REPO_URL_OVERRIDE=""
    POLICY_PATH=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --repo-dir) REPO_DIR="$2"; shift 2 ;;
        --ref) REF="$2"; shift 2 ;;
        --commit) COMMIT="$2"; shift 2 ;;
        --repo-url) REPO_URL_OVERRIDE="$2"; shift 2 ;;
        --policy) POLICY_PATH="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) agy_wf_die "unknown argument: $1" ;;
      esac
    done
    WT_ROOT="$(agy_wf_resolve_repo_root "$REPO_DIR")"
    REPO_URL="$(agy_wf_detect_repo_url "$WT_ROOT" "$REPO_URL_OVERRIDE")"
    if [[ -z "$REF" ]]; then
      REF="$(git -C "$WT_ROOT" symbolic-ref --quiet HEAD 2>/dev/null || printf 'refs/heads/main')"
    fi
    if [[ -n "$COMMIT" ]]; then
      COMMIT_OID="$(agy_wf_resolve_ref_oid "$WT_ROOT" "$COMMIT")"
      TREE_JSON="$(agy_wf_build_tree_snapshot_from_commit "$WT_ROOT" "$REPO_URL" "$REF" "$COMMIT_OID")"
    else
      COMMIT_OID="$(git -C "$WT_ROOT" rev-parse HEAD)"
      TREE_JSON="$(agy_wf_build_tree_snapshot_from_worktree "$WT_ROOT" "$REPO_URL" "$REF" "$COMMIT_OID")"
    fi
    TREE_ARGS=()
    if [[ -n "$POLICY_PATH" ]]; then
      TREE_ARGS+=(--policy "$POLICY_PATH")
    fi
    printf '%s\n' "$TREE_JSON" | agy_wf_run_guard_stdin tree ${TREE_ARGS[@]+"${TREE_ARGS[@]}"}
    ;;

  topology)
    REPO_DIR="."
    INTEGRATION_BRANCH="integration/main"
    REPO_URL_OVERRIDE=""
    POLICY_PATH=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --repo-dir) REPO_DIR="$2"; shift 2 ;;
        --integration-branch) INTEGRATION_BRANCH="$2"; shift 2 ;;
        --repo-url) REPO_URL_OVERRIDE="$2"; shift 2 ;;
        --policy) POLICY_PATH="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) agy_wf_die "unknown argument: $1" ;;
      esac
    done
    PRIMARY_DIR="$(agy_wf_resolve_primary_worktree "$REPO_DIR")"
    REPO_URL="$(agy_wf_detect_repo_url "$PRIMARY_DIR" "$REPO_URL_OVERRIDE")"
    TOPO_JSON="$(agy_wf_build_topology_snapshot "$PRIMARY_DIR" "$REPO_URL" "$INTEGRATION_BRANCH")"
    TOPO_ARGS=()
    if [[ -n "$POLICY_PATH" ]]; then
      TOPO_ARGS+=(--policy "$POLICY_PATH")
    fi
    printf '%s\n' "$TOPO_JSON" | agy_wf_run_guard_stdin topology ${TOPO_ARGS[@]+"${TOPO_ARGS[@]}"}
    ;;

  seed)
    REPO_DIR="."
    ROLE=""
    BRANCH=""
    WORKTREE_PATH=""
    BASE_REF=""
    LOCKED=""
    REPO_URL_OVERRIDE=""
    CONVERSATION_ID="${AGY_CONVERSATION_ID:-}"
    SURFACE="cli"
    PROMPT_DIGEST=""
    SEED_ID=""
    POLICY_PATH=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --repo-dir) REPO_DIR="$2"; shift 2 ;;
        --role) ROLE="$2"; shift 2 ;;
        --branch) BRANCH="$2"; shift 2 ;;
        --worktree-path) WORKTREE_PATH="$2"; shift 2 ;;
        --base-ref) BASE_REF="$2"; shift 2 ;;
        --locked) LOCKED="$2"; shift 2 ;;
        --repo-url) REPO_URL_OVERRIDE="$2"; shift 2 ;;
        --conversation-id) CONVERSATION_ID="$2"; shift 2 ;;
        --surface) SURFACE="$2"; shift 2 ;;
        --prompt-digest) PROMPT_DIGEST="$2"; shift 2 ;;
        --seed-id) SEED_ID="$2"; shift 2 ;;
        --policy) POLICY_PATH="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) agy_wf_die "unknown argument: $1" ;;
      esac
    done
    [[ -n "$ROLE" ]] || agy_wf_die "--role is required"
    [[ -n "$BRANCH" ]] || agy_wf_die "--branch is required"
    [[ -n "$WORKTREE_PATH" ]] || agy_wf_die "--worktree-path is required"
    agy_wf_validate_surface "$SURFACE"
    WT_ROOT="$(agy_wf_resolve_repo_root "$REPO_DIR")"
    REPO_URL="$(agy_wf_detect_repo_url "$WT_ROOT" "$REPO_URL_OVERRIDE")"
    REPO_NAME="$(agy_wf_repo_name_from_url "$REPO_URL")"
    if [[ -z "$BASE_REF" ]]; then
      if [[ "$ROLE" == "integration" ]]; then
        BASE_REF="refs/heads/main"
      else
        BASE_REF="refs/heads/integration/main"
      fi
    fi
    if [[ -z "$LOCKED" ]]; then
      if [[ "$ROLE" == "integration" ]]; then
        LOCKED="true"
      else
        LOCKED="false"
      fi
    fi
    BASE_COMMIT="$(agy_wf_resolve_ref_oid "$WT_ROOT" "$BASE_REF" || true)"
    [[ -n "$BASE_COMMIT" ]] || agy_wf_die "could not resolve base ref '$BASE_REF'"
    if [[ -z "$SEED_ID" ]]; then
      SEED_ID="$(agy_wf_sanitize_seed_id "seed-${BRANCH}")"
    fi
    if [[ -z "$CONVERSATION_ID" ]]; then
      CONVERSATION_ID="conv-verify-${BASE_COMMIT:0:12}"
    fi
    if [[ -z "$PROMPT_DIGEST" ]]; then
      PROMPT_DIGEST="$(agy_wf_sha256_str "verify-seed|${REPO_URL}|${BASE_REF}|${BASE_COMMIT}|${BRANCH}")"
    fi
    agy_wf_validate_sha256 "$PROMPT_DIGEST" "prompt-digest"
    if [[ -d "$WORKTREE_PATH" ]]; then
      WT_HEAD="$(git -C "$WORKTREE_PATH" rev-parse HEAD 2>/dev/null || true)"
      if [[ "$WT_HEAD" == "$BASE_COMMIT" ]]; then
        TREE_JSON="$(agy_wf_build_tree_snapshot_from_worktree "$WORKTREE_PATH" "$REPO_URL" "$BASE_REF" "$BASE_COMMIT")"
      else
        TREE_JSON="$(agy_wf_build_tree_snapshot_from_commit "$WT_ROOT" "$REPO_URL" "$BASE_REF" "$BASE_COMMIT")"
      fi
    else
      TREE_JSON="$(agy_wf_build_tree_snapshot_from_commit "$WT_ROOT" "$REPO_URL" "$BASE_REF" "$BASE_COMMIT")"
    fi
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
      "${WORKTREE_PATH%/}" \
      "$LOCKED" \
      "$TREE_JSON")"
    SEED_ARGS=()
    if [[ -n "$POLICY_PATH" ]]; then
      SEED_ARGS+=(--policy "$POLICY_PATH")
    fi
    printf '%s\n' "$SEED_JSON" | agy_wf_run_guard_stdin seed ${SEED_ARGS[@]+"${SEED_ARGS[@]}"}
    ;;

  workflow|merge|span)
    exec "$(agy_wf_resolve_bin)" guard "$SUBCMD" "$@"
    ;;

  *)
    agy_wf_die "unknown subcommand '$SUBCMD' (expected snapshot-tree, snapshot-topology, tree, topology, seed, workflow, merge, or span)"
    ;;
esac
