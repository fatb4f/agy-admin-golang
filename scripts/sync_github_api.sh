#!/usr/bin/env bash
set -euo pipefail

# scripts/sync_github_api.sh
# Materializes all three GitHub API ingestion sources defined in contracts/registry.cue:
#   1. github_rest_openapi  -> cue.mod/gen/github_api/rest/openapi_gen.cue
#   2. github_graphql_sdl   -> cue.mod/gen/github_api/graphql/schema_gen.cue
#   3. gh_cli_json_captures -> cue.mod/gen/github_api/gh_cli/captures_gen.cue
#
# Optional offline/verification overrides (env vars):
#   GITHUB_OPENAPI_LOCAL=/path/to/api.github.com.json
#   GITHUB_GRAPHQL_INTROSPECTION_LOCAL=/path/to/introspection.json
#   GH_VALIDATE_LIVE_REPO=owner/repo   (validates live PR JSON in memory against generated schema; writes no raw data)
#   GH_VALIDATE_LIVE_PR=<number>       (optional PR number for GH_VALIDATE_LIVE_REPO)

usage() {
  cat <<'EOF'
Usage: scripts/sync_github_api.sh [--only all|rest|graphql|gh-cli]
EOF
}

ONLY="all"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --only)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      ONLY="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "$ONLY" in
  all|rest|graphql|gh-cli) ;;
  *)
    echo "invalid --only value: $ONLY (expected all|rest|graphql|gh-cli)" >&2
    exit 2
    ;;
esac

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

for cmd in cue jq python3; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "missing required tool: $cmd" >&2; exit 1; }
done

TMPDIR_SYNC="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_SYNC"' EXIT

# Verify registry invariants and load authoritative source definitions
cue vet -c ./contracts
SOURCES_JSON="$(cue eval ./contracts -e allGitHubApiSources --out json)"

source_field() {
  local id="$1" field="$2"
  jq -r --arg id "$id" --arg field "$field" \
    '.[] | select(.id == $id) | .[$field] // empty' <<<"$SOURCES_JSON"
}

sync_rest_openapi() {
  local repo ref url out_cue raw_json filtered_json cue_tmp
  repo="$(source_field github_rest_openapi repo)"
  ref="$(source_field github_rest_openapi ref)"
  url="$(source_field github_rest_openapi url)"
  out_cue="$(source_field github_rest_openapi outCue)"
  [[ -n "$url" && -n "$out_cue" ]] || { echo "missing github_rest_openapi metadata in contracts/registry.cue" >&2; exit 1; }

  raw_json="$TMPDIR_SYNC/api.github.com.json"
  filtered_json="$TMPDIR_SYNC/filtered_openapi.json"
  cue_tmp="$TMPDIR_SYNC/openapi_gen.cue"

  if [[ -n "${GITHUB_OPENAPI_LOCAL:-}" ]]; then
    cp "$GITHUB_OPENAPI_LOCAL" "$raw_json"
  else
    command -v curl >/dev/null 2>&1 || { echo "missing required tool: curl" >&2; exit 1; }
    curl -fsSL "$url" -o "$raw_json"
  fi

  local api_version
  api_version="$(python3 - "$raw_json" "$filtered_json" <<'PY'
import json
import sys

src_path, dst_path = sys.argv[1], sys.argv[2]
with open(src_path, "r", encoding="utf-8") as f:
    doc = json.load(f)

wanted_ops = [
    ("/repos/{owner}/{repo}/pulls", "post"),
    ("/repos/{owner}/{repo}/pulls/{pull_number}", "patch"),
    ("/repos/{owner}/{repo}/pulls/{pull_number}/merge", "put"),
    ("/repos/{owner}/{repo}/pulls/{pull_number}/reviews", "post"),
    ("/repos/{owner}/{repo}/issues", "post"),
    ("/repos/{owner}/{repo}/issues/{issue_number}", "patch"),
    ("/repos/{owner}/{repo}/issues/{issue_number}/comments", "post"),
    ("/repos/{owner}/{repo}/issues/{issue_number}/sub_issues", "post"),
    ("/repos/{owner}/{repo}/milestones", "post"),
    ("/repos/{owner}/{repo}/milestones/{milestone_number}", "patch"),
    ("/repos/{owner}/{repo}/check-runs", "post"),
    ("/repos/{owner}/{repo}/check-runs/{check_run_id}", "patch"),
    ("/repos/{owner}/{repo}/branches/{branch}/protection", "put"),
]

# Confirm read endpoints exist in upstream spec even when they have no requestBody.
expected_read_ops = [
    ("/repos/{owner}/{repo}/pulls/{pull_number}", "get"),
    ("/repos/{owner}/{repo}/issues/{issue_number}", "get"),
    ("/repos/{owner}/{repo}/issues/{issue_number}/sub_issues", "get"),
    ("/repos/{owner}/{repo}/check-runs/{check_run_id}", "get"),
    ("/repos/{owner}/{repo}/check-suites/{check_suite_id}", "get"),
    ("/repos/{owner}/{repo}/branches/{branch}/protection", "get"),
]

seed_schemas = [
    "branch-protection",
    "check-run",
    "check-suite",
    "issue",
    "issue-comment",
    "issue-dependencies-summary",
    "label",
    "milestone",
    "protected-branch-required-status-check",
    "pull-request",
    "pull-request-merge-result",
    "pull-request-minimal",
    "pull-request-review",
    "pull-request-simple",
    "reaction-rollup",
    "simple-user",
    "status-check-policy",
    "sub-issues-summary",
]

paths = doc.get("paths", {})
for path, method in expected_read_ops:
    if method not in paths.get(path, {}):
        raise SystemExit(f"missing expected read operation: {method.upper()} {path}")

all_schemas = doc["components"]["schemas"]
req_schemas = {}

def find_refs(obj):
    refs = set()
    if isinstance(obj, dict):
        r = obj.get("$ref")
        if isinstance(r, str) and r.startswith("#/components/schemas/"):
            refs.add(r.split("/", 3)[3])
        for v in obj.values():
            refs.update(find_refs(v))
    elif isinstance(obj, list):
        for item in obj:
            refs.update(find_refs(item))
    return refs

for path, method in wanted_ops:
    op = paths.get(path, {}).get(method)
    if not op:
        raise SystemExit(f"missing expected write operation: {method.upper()} {path}")
    rb = op.get("requestBody", {}).get("content", {}).get("application/json", {}).get("schema")
    if not rb:
        raise SystemExit(f"missing application/json requestBody schema for {method.upper()} {path}")
    op_id = op["operationId"].replace("/", "_")
    req_schemas[f"request-{op_id}"] = rb

selected = {}
queue = list(seed_schemas)
for rb in req_schemas.values():
    queue.extend(find_refs(rb))

while queue:
    name = queue.pop()
    if name in selected:
        continue
    if name not in all_schemas:
        raise SystemExit(f"missing referenced component schema: {name}")
    selected[name] = all_schemas[name]
    for r in find_refs(all_schemas[name]):
        if r not in selected:
            queue.append(r)

def strip_noise(obj):
    if isinstance(obj, dict):
        out = {}
        for k, v in obj.items():
            # Strip sample payloads and vendor extensions to keep CUE compact and clean.
            if k in ("example", "examples", "externalDocs") or k.startswith("x-"):
                continue
            out[k] = strip_noise(v)
        return out
    if isinstance(obj, list):
        return [strip_noise(x) for x in obj]
    return obj

merged_schemas = {}
for k in sorted(selected):
    merged_schemas[k] = strip_noise(selected[k])
for k in sorted(req_schemas):
    merged_schemas[k] = strip_noise(req_schemas[k])

filtered = {
    "openapi": doc["openapi"],
    "info": {
        "title": doc["info"]["title"],
        "version": doc["info"]["version"],
    },
    "paths": {},
    "components": {
        "schemas": merged_schemas,
    },
}

with open(dst_path, "w", encoding="utf-8") as f:
    json.dump(filtered, f, indent=2, sort_keys=True)
    f.write("\n")

print(doc["info"]["version"])
PY
)"

  cue import -f -p rest openapi: "$filtered_json" -o "$cue_tmp"
  mkdir -p "$(dirname "$out_cue")"
  {
    printf '// Code generated by scripts/sync_github_api.sh. DO NOT EDIT.\n'
    printf '// Source: github_rest_openapi (%s@%s, OpenAPI info.version=%s)\n' "${repo}" "${ref:-unpinned}" "${api_version}"
    printf '// Filtered slice with transitive $ref closure; examples and x-* metadata stripped.\n'
    cat "$cue_tmp"
  } > "$out_cue"
  cue fmt "$out_cue"
  echo "wrote $out_cue"
}

sync_graphql_introspection() {
  local repo out_cue raw_json
  repo="$(source_field github_graphql_sdl repo)"
  out_cue="$(source_field github_graphql_sdl outCue)"
  [[ -n "$out_cue" ]] || { echo "missing github_graphql_sdl metadata in contracts/registry.cue" >&2; exit 1; }

  raw_json="$TMPDIR_SYNC/graphql_introspection.json"

  if [[ -n "${GITHUB_GRAPHQL_INTROSPECTION_LOCAL:-}" ]]; then
    cp "$GITHUB_GRAPHQL_INTROSPECTION_LOCAL" "$raw_json"
  else
    command -v gh >/dev/null 2>&1 || { echo "missing required tool: gh" >&2; exit 1; }
    if command -v graphql-json-schema >/dev/null 2>&1; then
      echo "note: graphql-json-schema is installed, using inline deterministic introspection-to-CUE emitter for schema consistency" >&2
    else
      echo "note: graphql-json-schema not on PATH; using inline gh api graphql introspection-to-CUE converter" >&2
    fi

    local query_file="$TMPDIR_SYNC/introspection.graphql"
    # GitHub caps repeated introspection fields (max 2 per query); fetch __schema once and filter locally.
    cat > "$query_file" <<'GQL'
query AgyGitHubIntrospection {
  __schema {
    types {
      kind
      name
      enumValues(includeDeprecated: true) {
        name
        isDeprecated
      }
      possibleTypes {
        kind
        name
      }
      interfaces {
        kind
        name
      }
      fields(includeDeprecated: true) {
        name
        isDeprecated
        type {
          kind
          name
          ofType {
            kind
            name
            ofType {
              kind
              name
              ofType {
                kind
                name
                ofType {
                  kind
                  name
                  ofType {
                    kind
                    name
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
GQL
    gh api graphql -F query="@${query_file}" > "$raw_json"
  fi

  mkdir -p "$(dirname "$out_cue")"
  python3 - "$raw_json" "$out_cue" "$repo" <<'PY'
import json
import re
import sys

src_path, dst_path, repo = sys.argv[1], sys.argv[2], sys.argv[3]
with open(src_path, "r", encoding="utf-8") as f:
    payload = json.load(f)

if payload.get("errors"):
    raise SystemExit(f"GraphQL introspection returned errors: {payload['errors']}")

WANTED_TYPES = {
    "Actor",
    "BranchProtectionRule",
    "CheckConclusionState",
    "CheckRun",
    "CheckStatusState",
    "CheckSuite",
    "Comment",
    "Commit",
    "Discussion",
    "DiscussionComment",
    "Issue",
    "IssueComment",
    "IssueDependenciesSummary",
    "IssueState",
    "IssueStateReason",
    "IssueType",
    "Label",
    "MergeStateStatus",
    "MergeableState",
    "Milestone",
    "MilestoneState",
    "PullRequest",
    "PullRequestReview",
    "PullRequestReviewState",
    "PullRequestState",
    "ReactionGroup",
    "Ref",
    "StatusCheckRollup",
    "StatusCheckRollupContext",
    "StatusContext",
    "StatusState",
    "SubIssuesSummary",
    "User",
}

schema_types = ((payload.get("data") or {}).get("__schema") or {}).get("types")
if not isinstance(schema_types, list):
    raise SystemExit("GraphQL introspection missing data.__schema.types")

all_types = {t["name"]: t for t in schema_types if t and t.get("name")}
missing = sorted(WANTED_TYPES - set(all_types))
if missing:
    raise SystemExit(f"GraphQL schema missing expected types: {missing}")

types = {name: all_types[name] for name in sorted(WANTED_TYPES)}

known_names = set(types.keys())

SCALAR_MAP = {
    "String": "string",
    "ID": "string",
    "URI": "string",
    "DateTime": "string",
    "Date": "string",
    "HTML": "string",
    "BigInt": "string",
    "GitObjectID": "string",
    "GitSSHRemote": "string",
    "GitTimestamp": "string",
    "PreciseDateTime": "string",
    "X509Certificate": "string",
    "Base64String": "string",
    "Int": "int",
    "Float": "number",
    "Boolean": "bool",
}

CUE_RESERVED = {
    "null", "true", "false", "package", "import", "for", "in", "if", "let",
}

IDENT_RE = re.compile(r"^[A-Za-z][A-Za-z0-9_]*$")

def fmt_label(name):
    if IDENT_RE.match(name) and name not in CUE_RESERVED:
        return name
    return json.dumps(name)

def gql_sig(tref):
    kind = tref["kind"]
    if kind == "NON_NULL":
        return f"{gql_sig(tref['ofType'])}!"
    if kind == "LIST":
        return f"[{gql_sig(tref['ofType'])}]"
    return tref["name"]

def unwrap_base(tref):
    while tref.get("ofType") is not None:
        tref = tref["ofType"]
    return tref

def cue_type(tref, allow_null=True):
    kind = tref["kind"]
    if kind == "NON_NULL":
        if tref.get("ofType") is None:
            raise SystemExit(f"truncated NON_NULL type wrapper: {tref}")
        return cue_type(tref["ofType"], allow_null=False)
    if kind == "LIST":
        if tref.get("ofType") is None:
            raise SystemExit(f"truncated LIST type wrapper: {tref}")
        inner = cue_type(tref["ofType"], allow_null=True)
        expr = f"[...{inner}]"
        return f"null | {expr}" if allow_null else expr
    name = tref["name"]
    if kind == "SCALAR":
        expr = SCALAR_MAP.get(name, "string")
    elif name in known_names:
        expr = f"#{name}"
    elif kind == "ENUM":
        expr = "string"
    elif kind in ("OBJECT", "INTERFACE", "UNION"):
        expr = "{...}"
    elif kind == "INPUT_OBJECT":
        expr = "{...}"
    else:
        expr = "_"
    return f"null | {expr}" if allow_null else expr

lines = [
    "// Code generated by scripts/sync_github_api.sh. DO NOT EDIT.",
    f"// Source: github_graphql_sdl (gh api graphql introspection; reference repo: {repo})",
    "// All types and fields are derived directly from live GraphQL __type introspection.",
    "// Fields are optional (?) because GraphQL queries select arbitrary field subsets.",
    "package graphql",
    "",
]

for name in sorted(types):
    t = types[name]
    kind = t["kind"]
    lines.append(f"// GraphQL {kind}: {name}")
    if kind == "ENUM":
        vals = sorted(t.get("enumValues") or [], key=lambda v: v["name"])
        if not vals:
            lines.append(f"#{name}: string")
        else:
            rendered = " | ".join(json.dumps(v["name"]) for v in vals)
            lines.append(f"#{name}: {rendered}")
            deprecated = [v["name"] for v in vals if v.get("isDeprecated")]
            if deprecated:
                lines.append(f"// Deprecated enum values: {', '.join(deprecated)}")
    elif kind == "UNION":
        members = sorted(t.get("possibleTypes") or [], key=lambda m: m["name"])
        exprs = [f"#{m['name']}" if m["name"] in known_names else "{...}" for m in members]
        lines.append(f"#{name}: {' | '.join(exprs) if exprs else '{...}'}")
    elif kind in ("OBJECT", "INTERFACE"):
        ifaces = sorted(i["name"] for i in (t.get("interfaces") or []))
        if ifaces:
            lines.append(f"// Implements: {', '.join(ifaces)}")
        possible = sorted(p["name"] for p in (t.get("possibleTypes") or []))
        if possible:
            lines.append(f"// Possible types: {', '.join(possible)}")
        fields = sorted(t.get("fields") or [], key=lambda fld: fld["name"])
        lines.append(f"#{name}: {{")
        for fld in fields:
            sig = gql_sig(fld["type"])
            base = unwrap_base(fld["type"])
            extra = ""
            if base["name"] not in known_names and base["kind"] not in ("SCALAR",):
                extra = f" ({base['kind']}: {base['name']})"
            elif base["kind"] == "SCALAR" and base["name"] not in SCALAR_MAP:
                extra = f" (scalar: {base['name']})"
            lines.append(f"\t// GraphQL: {sig}{extra}")
            ctype = cue_type(fld["type"], allow_null=True)
            attr = " @deprecated()" if fld.get("isDeprecated") else ""
            lines.append(f"\t{fmt_label(fld['name'])}?: {ctype}{attr}")
        lines.append("}")
    else:
        raise SystemExit(f"unsupported GraphQL kind {kind} for {name}")
    lines.append("")

with open(dst_path, "w", encoding="utf-8") as f:
    f.write("\n".join(lines).rstrip() + "\n")
PY
  cue fmt "$out_cue"
  echo "wrote $out_cue"
}

sync_gh_cli_captures() {
  local repo out_cue pr_view_raw pr_checks_raw gh_ver
  repo="$(source_field gh_cli_json_captures repo)"
  out_cue="$(source_field gh_cli_json_captures outCue)"
  [[ -n "$out_cue" ]] || { echo "missing gh_cli_json_captures metadata in contracts/registry.cue" >&2; exit 1; }

  command -v gh >/dev/null 2>&1 || { echo "missing required tool: gh" >&2; exit 1; }

  gh_ver="$(gh --version | head -n 1)"
  pr_view_raw="$TMPDIR_SYNC/gh_pr_view_fields.txt"
  pr_checks_raw="$TMPDIR_SYNC/gh_pr_checks_fields.txt"

  # `gh pr view --json` and `gh pr checks --json` exit 1 when invoked without field names and list every valid field.
  gh pr view --json > "$pr_view_raw" 2>&1 || true
  gh pr checks --json > "$pr_checks_raw" 2>&1 || true

  grep -q 'Specify one or more comma-separated fields for `--json`:' "$pr_view_raw" \
    || { echo "unexpected gh pr view --json output" >&2; exit 1; }
  grep -q 'Specify one or more comma-separated fields for `--json`:' "$pr_checks_raw" \
    || { echo "unexpected gh pr checks --json output" >&2; exit 1; }

  local gh_checks_help="$TMPDIR_SYNC/gh_pr_checks_help.txt"
  gh pr checks --help > "$gh_checks_help" 2>&1
  grep -q '`pass`, `fail`, `pending`, `skipping`, or `cancel`' "$gh_checks_help" \
    || { echo "unexpected gh pr checks --help bucket documentation" >&2; exit 1; }

  mkdir -p "$(dirname "$out_cue")"
  python3 - "$pr_view_raw" "$pr_checks_raw" "$out_cue" "$repo" "$gh_ver" <<'PY'
import json
import sys

pr_view_path, pr_checks_path, dst_path, repo, gh_ver = sys.argv[1:6]

def parse_fields(path):
    fields = []
    for line in open(path, "r", encoding="utf-8"):
        s = line.strip()
        if not s or s.startswith("Specify one or more"):
            continue
        fields.append(s)
    if not fields:
        raise SystemExit(f"no fields parsed from {path}")
    return sorted(set(fields))

pr_view_fields = parse_fields(pr_view_path)
pr_checks_fields = parse_fields(pr_checks_path)

# Sanitized structural field types for `gh pr view --json` (no raw payload values).
PR_VIEW_TYPES = {
    "additions": "int",
    "assignees": "[...#Actor]",
    "author": "null | #Actor",
    "autoMergeRequest": "null | #AutoMergeRequest",
    "baseRefName": "string",
    "baseRefOid": "string",
    "body": "string",
    "changedFiles": "int",
    "closed": "bool",
    "closedAt": "null | string",
    "closingIssuesReferences": "[...#ClosingIssueRef]",
    "comments": "[...#Comment]",
    "commits": "[...#Commit]",
    "createdAt": "string",
    "deletions": "int",
    "files": "[...#FileChange]",
    "fullDatabaseId": "string",
    "headRefName": "string",
    "headRefOid": "string",
    "headRepository": "null | #RepositoryRef",
    "headRepositoryOwner": "null | #RepositoryOwner",
    "id": "string",
    "isCrossRepository": "bool",
    "isDraft": "bool",
    "labels": "[...#Label]",
    "latestReviews": "[...#Review]",
    "maintainerCanModify": "bool",
    "mergeCommit": "null | #CommitOid",
    "mergeStateStatus": "string",
    "mergeable": "string",
    "mergedAt": "null | string",
    "mergedBy": "null | #Actor",
    "milestone": "null | #MilestoneRef",
    "number": "int",
    "potentialMergeCommit": "null | #CommitOid",
    "projectCards": "null | [...#ProjectCard]",
    "projectItems": "[...#ProjectItem]",
    "reactionGroups": "[...#ReactionGroup]",
    "reviewDecision": "string",
    "reviewRequests": "[...#ReviewRequest]",
    "reviews": "[...#Review]",
    "state": "#PullRequestState",
    "statusCheckRollup": "null | [...#StatusCheckRollupItem]",
    "title": "string",
    "updatedAt": "string",
    "url": "string",
}

PR_CHECK_TYPES = {
    "bucket": "#CheckBucket",
    "completedAt": "string",
    "description": "string",
    "event": "string",
    "link": "string",
    "name": "string",
    "startedAt": "string",
    "state": "string",
    "workflow": "string",
}

missing_view = set(pr_view_fields) - set(PR_VIEW_TYPES)
extra_view = set(PR_VIEW_TYPES) - set(pr_view_fields)
if missing_view or extra_view:
    raise SystemExit(f"gh pr view --json field drift: missing={sorted(missing_view)} extra={sorted(extra_view)}")

missing_checks = set(pr_checks_fields) - set(PR_CHECK_TYPES)
extra_checks = set(PR_CHECK_TYPES) - set(pr_checks_fields)
if missing_checks or extra_checks:
    raise SystemExit(f"gh pr checks --json field drift: missing={sorted(missing_checks)} extra={sorted(extra_checks)}")

lines = [
    "// Code generated by scripts/sync_github_api.sh. DO NOT EDIT.",
    f"// Source: gh_cli_json_captures ({repo}; {gh_ver})",
    "// Sanitized structural schemas derived from `gh pr view --json` and `gh pr checks --json`.",
    "// Contains zero raw payloads, tokens, emails, local paths, or private repository data.",
    "package gh_cli",
    "",
    "#PullRequestState: \"OPEN\" | \"CLOSED\" | \"MERGED\"",
    "",
    "// Documented by `gh pr checks --help`.",
    "#CheckBucket: \"pass\" | \"fail\" | \"pending\" | \"skipping\" | \"cancel\"",
    "",
    "#Actor: {",
    "\tid?:     string",
    "\tis_bot?: bool",
    "\tlogin?:  string",
    "\tname?:   string",
    "}",
    "",
    "#CommitOid: {",
    "\toid: string",
    "}",
    "",
    "#CommitAuthor: {",
    "\temail?: string",
    "\tid?:    null | string",
    "\tlogin?: string",
    "\tname?:  string",
    "}",
    "",
    "#Commit: {",
    "\tauthoredDate?:    string",
    "\tauthors?:         [...#CommitAuthor]",
    "\tcommittedDate?:   string",
    "\tmessageBody?:     string",
    "\tmessageHeadline?: string",
    "\toid?:             string",
    "}",
    "",
    "#ReactionGroup: {",
    "\tcontent?: string",
    "\tusers?:   {totalCount?: int}",
    "}",
    "",
    "#Comment: {",
    "\tauthor?:              null | #Actor",
    "\tauthorAssociation?:   string",
    "\tbody?:                string",
    "\tcreatedAt?:           string",
    "\tid?:                  string",
    "\tincludesCreatedEdit?: bool",
    "\tisMinimized?:         bool",
    "\tminimizedReason?:     string",
    "\treactionGroups?:      [...#ReactionGroup]",
    "\turl?:                 string",
    "\tviewerDidAuthor?:     bool",
    "}",
    "",
    "#FileChange: {",
    "\tadditions?:  int",
    "\tchangeType?: string",
    "\tdeletions?:  int",
    "\tpath?:       string",
    "}",
    "",
    "#Label: {",
    "\tcolor?:       string",
    "\tdescription?: string",
    "\tid?:          string",
    "\tname?:        string",
    "}",
    "",
    "#Review: {",
    "\tauthor?:              null | #Actor",
    "\tauthorAssociation?:   string",
    "\tbody?:                string",
    "\tcommit?:              null | #CommitOid",
    "\tid?:                  string",
    "\tincludesCreatedEdit?: bool",
    "\treactionGroups?:      [...#ReactionGroup]",
    "\tstate?:               string",
    "\tsubmittedAt?:         null | string",
    "}",
    "",
    "#RepositoryRef: {",
    "\tid?:            string",
    "\tname?:          string",
    "\tnameWithOwner?: string",
    "}",
    "",
    "#RepositoryOwner: {",
    "\tid?:    string",
    "\tlogin?: string",
    "\tname?:  string",
    "}",
    "",
    "#MilestoneRef: {",
    "\tdescription?: string",
    "\tdueOn?:       null | string",
    "\tnumber?:      int",
    "\ttitle?:       string",
    "}",
    "",
    "#ClosingIssueRef: {",
    "\tid?:     string",
    "\tnumber?: int",
    "\trepository?: {",
    "\t\tid?:   string",
    "\t\tname?: string",
    "\t\towner?: {",
    "\t\t\tid?:    string",
    "\t\t\tlogin?: string",
    "\t\t}",
    "\t}",
    "\turl?: string",
    "}",
    "",
    "#AutoMergeRequest: {",
    "\tauthorEmail?:    null | string",
    "\tcommitBody?:     null | string",
    "\tcommitHeadline?: null | string",
    "\tenabledAt?:      string",
    "\tenabledBy?:      null | #Actor",
    "\tmergeMethod?:    string",
    "}",
    "",
    "#ProjectCard: {",
    "\t...}",
    "",
    "#ProjectItem: {",
    "\tstatus?: string",
    "\ttitle?:  string",
    "}",
    "",
    "#ReviewRequest: {",
    "\t\"__typename\": \"User\"",
    "\tlogin:      string",
    "} | {",
    "\t\"__typename\": \"Team\"",
    "\tname:       string",
    "\tslug:       string",
    "}",
    "",
    "#CheckRunRollupItem: {",
    "\t\"__typename\":    \"CheckRun\"",
    "\tcompletedAt?:  string",
    "\tconclusion?:   string",
    "\tdetailsUrl?:   string",
    "\tname?:         string",
    "\tstartedAt?:    string",
    "\tstatus?:       string",
    "\tworkflowName?: string",
    "}",
    "",
    "#StatusContextRollupItem: {",
    "\t\"__typename\": \"StatusContext\"",
    "\tcontext?:   string",
    "\tstartedAt?: string",
    "\tstate?:     string",
    "\ttargetUrl?: string",
    "}",
    "",
    "#StatusCheckRollupItem: #CheckRunRollupItem | #StatusContextRollupItem",
    "",
    f"// All {len(pr_view_fields)} fields supported by `gh pr view --json`.",
    "#PrView: {",
]

for f in pr_view_fields:
    lines.append(f"\t{f}?: {PR_VIEW_TYPES[f]}")

lines.extend([
    "}",
    "",
    f"// All {len(pr_checks_fields)} fields supported by `gh pr checks --json`.",
    "// Note: `gh pr checks` exits 8 when checks are pending.",
    "#PrCheck: {",
])

for f in pr_checks_fields:
    lines.append(f"\t{f}?: {PR_CHECK_TYPES[f]}")

lines.extend([
    "}",
    "",
    "#PrChecksOutput: [...#PrCheck]",
    "",
])

with open(dst_path, "w", encoding="utf-8") as f:
    f.write("\n".join(lines))
PY
  cue fmt "$out_cue"
  echo "wrote $out_cue"

  if [[ -n "${GH_VALIDATE_LIVE_REPO:-}" ]]; then
    local pr_num="${GH_VALIDATE_LIVE_PR:-}"
    if [[ -z "$pr_num" ]]; then
      pr_num="$(gh pr list -R "$GH_VALIDATE_LIVE_REPO" --state all --limit 1 --json number --jq '.[0].number')"
    fi
    local view_fields checks_fields checks_rc
    view_fields="$(awk 'NF==1 && $1 != "Specify" {print $1}' "$pr_view_raw" | paste -sd, -)"
    checks_fields="$(awk 'NF==1 && $1 != "Specify" {print $1}' "$pr_checks_raw" | paste -sd, -)"
    # Validate in memory via stdin; never write raw PR payloads into the repository.
    gh pr view "$pr_num" -R "$GH_VALIDATE_LIVE_REPO" --json "$view_fields" \
      | cue vet -c "$out_cue" -d '#PrView' json: -
    echo "validated live gh pr view payload against #PrView"
    set +e
    gh pr checks "$pr_num" -R "$GH_VALIDATE_LIVE_REPO" --json "$checks_fields" > "$TMPDIR_SYNC/checks_live.json" 2>"$TMPDIR_SYNC/checks_live.err"
    checks_rc=$?
    set -e
    if [[ "$checks_rc" -eq 0 || "$checks_rc" -eq 8 ]]; then
      cue vet -c "$out_cue" -d '#PrChecksOutput' json: "$TMPDIR_SYNC/checks_live.json"
      echo "validated live gh pr checks payload against #PrChecksOutput (exit=$checks_rc)"
    else
      echo "note: live gh pr checks validation skipped (exit=$checks_rc)" >&2
    fi
  fi
}

case "$ONLY" in
  all)
    sync_rest_openapi
    sync_graphql_introspection
    sync_gh_cli_captures
    ;;
  rest) sync_rest_openapi ;;
  graphql) sync_graphql_introspection ;;
  gh-cli) sync_gh_cli_captures ;;
esac

cue fmt --check ./cue.mod/gen/github_api/*/*.cue
# CUE v0.18.1 disallows `...` wildcards and `./cue.mod/gen/...` local paths;
# validate each generated file and its module-qualified import path directly.
for spec in \
  "./cue.mod/gen/github_api/rest/openapi_gen.cue:github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/rest" \
  "./cue.mod/gen/github_api/graphql/schema_gen.cue:github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/graphql" \
  "./cue.mod/gen/github_api/gh_cli/captures_gen.cue:github.com/agy-admin/agy-admin-go/cue.mod/gen/github_api/gh_cli"; do
  cue_file="${spec%%:*}"
  cue_import="${spec#*:}"
  if [[ -f "$cue_file" ]]; then
    cue vet -c "$cue_file"
    cue vet -c "$cue_import"
  fi
done
echo "github_api sync and validation succeeded"
