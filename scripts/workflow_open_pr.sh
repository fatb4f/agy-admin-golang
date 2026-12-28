#!/usr/bin/env bash
# Stage 6: Open a contract-compliant worker PR targeting `integration/main`
# (closing a milestone sub-issue, never closing the parent issue) OR an
# integration PR targeting `main` (from locked `integration/main`, closing the
# milestone parent issue).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/workflow_lib.sh
source "$SCRIPT_DIR/workflow_lib.sh"

usage() {
  cat <<'EOF'
Usage: workflow_open_pr.sh [options]

Enforces basic_workflow/pull_request branch-flow and issue-closing invariants
fail-closed before pushing or calling `gh pr create`:
  - worker mode:      head=<feat|fix|test/*>  -> base=integration/main  (Closes #<sub-issue>; forbids closing #<parent-issue>)
  - integration mode: head=integration/main   -> base=main              (Closes #<parent-issue>; requires locked integration worktree; defaults to --draft)

Options:
  --mode <worker|integration> PR mode (auto-inferred from head branch if omitted)
  --repo-dir <dir>            Worktree / repository directory (default: current directory)
  --head-branch <branch>      Head branch (default: current checked-out branch of --repo-dir)
  --base-branch <branch>      Explicit base branch check (must match mode's contracted base)
  --title <text>              Pull request title (required)
  --body <text>               Pull request body text (optional; closing line added if absent)
  --body-file <file>          Read pull request body text from file
  --sub-issue <num>           Milestone sub-issue number (required in worker mode)
  --parent-issue <num>        Milestone parent issue number (required in integration mode;
                              used in worker mode to forbid closing the parent issue directly)
  --milestone <num-or-title>  Milestone title or number to attach via `gh pr create --milestone`
  --draft                     Open PR as draft (default in integration mode)
  --ready                     Open PR ready for review (default in worker mode)
  --push                      Push head branch to origin (`git push -u origin <head>`, never --force)
  --allow-empty-diff          Allow 0 commits ahead of base ref (only for staged dry-run checks)
  --repo-url <https-url>      GitHub HTTPS URL override (defaults to normalized origin URL)
  --workflow-input <file>     Optional #BasicWorkflowEnvelope JSON to validate via `agy-admin guard workflow`
  --dry-run                   Validate invariants and print PR creation plan JSON without pushing or calling `gh`
  -h, --help                  Show this help
EOF
}

agy_wf_require_cmd git
agy_wf_require_cmd jq

MODE=""
REPO_DIR="."
HEAD_BRANCH=""
BASE_BRANCH=""
TITLE=""
BODY=""
BODY_FILE=""
SUB_ISSUE=""
PARENT_ISSUE=""
MILESTONE=""
DRAFT_FLAG=""
DO_PUSH=false
ALLOW_EMPTY_DIFF=false
REPO_URL_OVERRIDE=""
WORKFLOW_INPUT=""
DRY_RUN=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) MODE="$2"; shift 2 ;;
    --repo-dir) REPO_DIR="$2"; shift 2 ;;
    --head-branch) HEAD_BRANCH="$2"; shift 2 ;;
    --base-branch) BASE_BRANCH="$2"; shift 2 ;;
    --title) TITLE="$2"; shift 2 ;;
    --body) BODY="$2"; shift 2 ;;
    --body-file) BODY_FILE="$2"; shift 2 ;;
    --sub-issue) SUB_ISSUE="$2"; shift 2 ;;
    --parent-issue) PARENT_ISSUE="$2"; shift 2 ;;
    --milestone) MILESTONE="$2"; shift 2 ;;
    --draft) DRAFT_FLAG="true"; shift ;;
    --ready) DRAFT_FLAG="false"; shift ;;
    --push) DO_PUSH=true; shift ;;
    --allow-empty-diff) ALLOW_EMPTY_DIFF=true; shift ;;
    --repo-url) REPO_URL_OVERRIDE="$2"; shift 2 ;;
    --workflow-input) WORKFLOW_INPUT="$2"; shift 2 ;;
    --dry-run) DRY_RUN=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) agy_wf_die "unknown argument: $1" ;;
  esac
done

[[ -n "$TITLE" ]] || agy_wf_die "--title is required"
if [[ -n "$BODY" && -n "$BODY_FILE" ]]; then
  agy_wf_die "specify at most one of --body or --body-file"
fi
if [[ -n "$BODY_FILE" ]]; then
  [[ -f "$BODY_FILE" ]] || agy_wf_die "body file not found: $BODY_FILE"
  BODY="$(cat "$BODY_FILE")"
fi

WT_ROOT="$(agy_wf_resolve_repo_root "$REPO_DIR")"
PRIMARY_DIR="$(agy_wf_resolve_primary_worktree "$WT_ROOT")"
REPO_URL="$(agy_wf_detect_repo_url "$PRIMARY_DIR" "$REPO_URL_OVERRIDE")"
REPO_SLUG="$(agy_wf_repo_slug_from_url "$REPO_URL")"

if [[ -z "$HEAD_BRANCH" ]]; then
  HEAD_BRANCH="$(git -C "$WT_ROOT" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
  [[ -n "$HEAD_BRANCH" ]] || agy_wf_die "detached HEAD in '$WT_ROOT'; pass --head-branch explicitly"
fi

if [[ -z "$MODE" ]]; then
  if [[ "$HEAD_BRANCH" == "integration/main" ]]; then
    MODE="integration"
  else
    MODE="worker"
  fi
fi

case "$MODE" in
  worker|integration) ;;
  *) agy_wf_die "--mode must be 'worker' or 'integration', got '$MODE'" ;;
esac

if [[ -n "$SUB_ISSUE" ]]; then
  agy_wf_validate_positive_int "$SUB_ISSUE" "sub-issue"
fi
if [[ -n "$PARENT_ISSUE" ]]; then
  agy_wf_validate_positive_int "$PARENT_ISSUE" "parent-issue"
fi

# Helper: checks if text contains a GitHub closing keyword targeting `#<num>`
body_closes_issue() {
  local text="$1"
  local num="$2"
  grep -Eiq "(close|closes|closed|fix|fixes|fixed|resolve|resolves|resolved)[[:space:]]+#${num}([^0-9]|$)" <<<"$text"
}

EXPECTED_BASE=""
CLOSING_NUM=""
if [[ "$MODE" == "worker" ]]; then
  agy_wf_validate_worker_branch "$HEAD_BRANCH"
  EXPECTED_BASE="integration/main"
  if [[ -n "$BASE_BRANCH" && "$BASE_BRANCH" != "$EXPECTED_BASE" ]]; then
    agy_wf_die "worker PR must target 'integration/main', got '$BASE_BRANCH'"
  fi
  BASE_BRANCH="$EXPECTED_BASE"
  [[ -n "$SUB_ISSUE" ]] || agy_wf_die "worker PR requires --sub-issue <num>"
  if [[ -n "$PARENT_ISSUE" && "$SUB_ISSUE" == "$PARENT_ISSUE" ]]; then
    agy_wf_die "worker PR --sub-issue (#$SUB_ISSUE) must differ from --parent-issue (#$PARENT_ISSUE)"
  fi
  if [[ -n "$PARENT_ISSUE" ]] && body_closes_issue "$BODY" "$PARENT_ISSUE"; then
    agy_wf_die "worker PR must not close parent issue #${PARENT_ISSUE} directly; parent issue is represented by integration/main"
  fi
  CLOSING_NUM="$SUB_ISSUE"
  if [[ -z "$DRAFT_FLAG" ]]; then
    DRAFT_FLAG="false"
  fi
else
  if [[ "$HEAD_BRANCH" != "integration/main" ]]; then
    agy_wf_die "integration PR must originate from branch 'integration/main', got '$HEAD_BRANCH'"
  fi
  EXPECTED_BASE="main"
  if [[ -n "$BASE_BRANCH" && "$BASE_BRANCH" != "$EXPECTED_BASE" ]]; then
    agy_wf_die "integration PR must target 'main', got '$BASE_BRANCH'"
  fi
  BASE_BRANCH="$EXPECTED_BASE"
  [[ -n "$PARENT_ISSUE" ]] || agy_wf_die "integration PR requires --parent-issue <num>"
  if [[ -n "$SUB_ISSUE" ]]; then
    agy_wf_die "integration PR represents parent issue #${PARENT_ISSUE} and must not set --sub-issue"
  fi

  # Verify locked integration/main worktree exists
  INT_LOCKED=false
  while IFS=$'\t' read -r _wt_p _wt_h wt_b wt_l _wt_pr; do
    if [[ "$wt_b" == "integration/main" && "$wt_l" == "true" ]]; then
      INT_LOCKED=true
      break
    fi
  done < <(agy_wf_list_worktrees_tsv "$PRIMARY_DIR")
  if [[ "$INT_LOCKED" != "true" ]]; then
    agy_wf_die "integration/main worktree must exist and be locked before opening an integration PR"
  fi

  CLOSING_NUM="$PARENT_ISSUE"
  if [[ -z "$DRAFT_FLAG" ]]; then
    DRAFT_FLAG="true"
  fi
fi

# Ensure closing reference is present in PR body
if ! body_closes_issue "$BODY" "$CLOSING_NUM"; then
  if [[ -n "$BODY" ]]; then
    BODY="${BODY}"$'\n\n'"Closes #${CLOSING_NUM}"
  else
    BODY="Closes #${CLOSING_NUM}"
  fi
fi

# Re-check worker parent-issue guard on final assembled body
if [[ "$MODE" == "worker" && -n "$PARENT_ISSUE" ]] && body_closes_issue "$BODY" "$PARENT_ISSUE"; then
  agy_wf_die "worker PR must not close parent issue #${PARENT_ISSUE} directly; parent issue is represented by integration/main"
fi

# Verify head and base commits exist and head is ahead of base
HEAD_COMMIT="$(agy_wf_resolve_ref_oid "$PRIMARY_DIR" "refs/heads/${HEAD_BRANCH}" || true)"
[[ -n "$HEAD_COMMIT" ]] || agy_wf_die "local branch 'refs/heads/${HEAD_BRANCH}' not found"

BASE_REF="refs/heads/${BASE_BRANCH}"
BASE_COMMIT="$(agy_wf_resolve_ref_oid "$PRIMARY_DIR" "$BASE_REF" || true)"
if [[ -z "$BASE_COMMIT" ]]; then
  BASE_REF="refs/remotes/origin/${BASE_BRANCH}"
  BASE_COMMIT="$(agy_wf_resolve_ref_oid "$PRIMARY_DIR" "$BASE_REF" || true)"
fi
[[ -n "$BASE_COMMIT" ]] || agy_wf_die "base branch '${BASE_BRANCH}' could not be resolved locally or on origin"

AHEAD_COUNT="$(git -C "$PRIMARY_DIR" rev-list --count "${BASE_COMMIT}..${HEAD_COMMIT}")"
if [[ "$AHEAD_COUNT" -eq 0 && "$ALLOW_EMPTY_DIFF" != "true" ]]; then
  agy_wf_die "branch '${HEAD_BRANCH}' ($HEAD_COMMIT) has 0 commits ahead of '${BASE_BRANCH}' ($BASE_COMMIT)"
fi

WORKFLOW_VERDICT="null"
if [[ -n "$WORKFLOW_INPUT" ]]; then
  [[ -f "$WORKFLOW_INPUT" ]] || agy_wf_die "workflow input file not found: $WORKFLOW_INPUT"
  agy_wf_log "evaluating basic workflow envelope via agy-admin guard workflow..."
  WORKFLOW_VERDICT="$("$(agy_wf_resolve_bin)" guard workflow --input "$WORKFLOW_INPUT")"
fi

MILESTONE_ARG="$MILESTONE"
if [[ "$DRY_RUN" != "true" ]]; then
  agy_wf_require_cmd gh
  if [[ -n "$MILESTONE_ARG" && "$MILESTONE_ARG" =~ ^[1-9][0-9]*$ ]]; then
    MILESTONE_ARG="$(gh api "repos/${REPO_SLUG}/milestones/${MILESTONE_ARG}" --jq '.title')" \
      || agy_wf_die "failed to resolve milestone #${MILESTONE} in ${REPO_SLUG}"
  fi
fi

GH_ARGS=(
  pr create
  --repo "$REPO_SLUG"
  --base "$BASE_BRANCH"
  --head "$HEAD_BRANCH"
  --title "$TITLE"
  --body "$BODY"
)
if [[ "$DRAFT_FLAG" == "true" ]]; then
  GH_ARGS+=(--draft)
fi
if [[ -n "$MILESTONE_ARG" ]]; then
  GH_ARGS+=(--milestone "$MILESTONE_ARG")
fi

if [[ "$DRY_RUN" == "true" ]]; then
  CMD_JSON="$(printf '%s\n' "gh" "${GH_ARGS[@]}" | jq -Rn '[inputs]')"
  jq -n \
    --arg action "dry-run" \
    --arg mode "$MODE" \
    --arg repository "$REPO_SLUG" \
    --arg head "$HEAD_BRANCH" \
    --arg base "$BASE_BRANCH" \
    --arg headCommit "$HEAD_COMMIT" \
    --arg baseCommit "$BASE_COMMIT" \
    --arg title "$TITLE" \
    --arg body "$BODY" \
    --arg milestone "$MILESTONE" \
    --argjson draft "$DRAFT_FLAG" \
    --argjson aheadCommits "$AHEAD_COUNT" \
    --argjson closingIssue "$CLOSING_NUM" \
    --argjson command "$CMD_JSON" \
    --argjson workflowVerdict "$WORKFLOW_VERDICT" \
    '{
      action: $action,
      mode: $mode,
      repository: $repository,
      head: $head,
      base: $base,
      headCommit: $headCommit,
      baseCommit: $baseCommit,
      aheadCommits: $aheadCommits,
      draft: $draft,
      closingIssueNumbers: [$closingIssue],
      milestone: (if ($milestone | length) > 0 then $milestone else null end),
      createRequest: {
        title: $title,
        head: $head,
        base: $base,
        body: $body,
        draft: $draft
      },
      command: $command,
      workflowVerdict: $workflowVerdict
    }'
  exit 0
fi

if [[ "$DO_PUSH" == "true" ]]; then
  agy_wf_log "pushing '$HEAD_BRANCH' to origin..."
  git -C "$WT_ROOT" push -u origin "$HEAD_BRANCH" >&2
fi

agy_wf_log "opening $MODE PR ($HEAD_BRANCH -> $BASE_BRANCH) via gh pr create..."
PR_URL="$(gh "${GH_ARGS[@]}")"
PR_URL="$(printf '%s' "$PR_URL" | tail -n 1 | tr -d '\r')"

jq -n \
  --arg action "created" \
  --arg mode "$MODE" \
  --arg repository "$REPO_SLUG" \
  --arg head "$HEAD_BRANCH" \
  --arg base "$BASE_BRANCH" \
  --arg headCommit "$HEAD_COMMIT" \
  --arg baseCommit "$BASE_COMMIT" \
  --arg title "$TITLE" \
  --arg url "$PR_URL" \
  --argjson draft "$DRAFT_FLAG" \
  --argjson closingIssue "$CLOSING_NUM" \
  --argjson workflowVerdict "$WORKFLOW_VERDICT" \
  '{
    action: $action,
    mode: $mode,
    repository: $repository,
    head: $head,
    base: $base,
    headCommit: $headCommit,
    baseCommit: $baseCommit,
    title: $title,
    draft: $draft,
    closingIssueNumbers: [$closingIssue],
    url: $url,
    workflowVerdict: $workflowVerdict
  }'
