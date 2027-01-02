"""Shared xonsh helper library for agy-admin Basic Workflow recipes (workflow/justfile)."""

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

WORKTREE_BRANCH_RE = re.compile(
    r"^(integration/main|integration/[a-z0-9][a-z0-9._/-]*|feat/[a-z0-9][a-z0-9._/-]*|fix/[a-z0-9][a-z0-9._/-]*|test/[a-z0-9][a-z0-9._/-]*)$"
)
WORKER_BRANCH_RE = re.compile(r"^(feat|fix|test)/[a-z0-9][a-z0-9._/-]*$")
CREATED_ROOT_RE = re.compile(r"^(/(home|Users)/[a-zA-Z0-9._-]+|/root)/src/worktrees/[^/].*$")
POSITIVE_INT_RE = re.compile(r"^[1-9][0-9]*$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
GH_URL_SSH_RE = re.compile(r"^git@github\.com:([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)$")
GH_URL_SSH_PROTO_RE = re.compile(r"^ssh://git@github\.com/([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)$")
GH_URL_HTTPS_RE = re.compile(r"^https://github\.com/([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)/?$")
GH_URL_CONTRACT_RE = re.compile(r"^https://github\.com/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+(\.git)?$")


def die(msg: str, code: int = 1):
    print(f"[agy-workflow] error: {msg}", file=sys.stderr)
    sys.exit(code)


def log(msg: str):
    print(f"[agy-workflow] {msg}", file=sys.stderr)


def parse_bool(raw: str, label: str = "boolean") -> bool:
    s = (raw or "").strip().lower()
    if s in ("true", "1", "yes"):
        return True
    if s in ("false", "0", "no", ""):
        return False
    die(f"{label} must be 'true' or 'false', got '{raw}'")


def emit_json(obj):
    print(json.dumps(obj, indent=2))


def require_cmd(cmd: str) -> str:
    found = shutil.which(cmd)
    if not found:
        die(f"required command not found on PATH: {cmd}")
    return found


def sha256_str(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def resolve_bin(wf_dir: str) -> str:
    override = os.environ.get("AGY_ADMIN_BIN", "").strip()
    if override:
        if not (os.path.isfile(override) and os.access(override, os.X_OK)):
            die(f"AGY_ADMIN_BIN is not executable: {override}")
        return override
    wrapper = Path(wf_dir).parent / "scripts" / "agy-admin.sh"
    if wrapper.is_file() and os.access(str(wrapper), os.X_OK):
        return str(wrapper)
    on_path = shutil.which("agy-admin")
    if on_path:
        return on_path
    die(f"agy-admin binary not found (checked AGY_ADMIN_BIN, {wrapper}, and PATH)")


def run_cmd(args: list[str], cwd: str | None = None, stdin_data: str | None = None, check: bool = True) -> subprocess.CompletedProcess:
    proc = subprocess.run(
        args,
        cwd=cwd,
        input=stdin_data,
        capture_output=True,
        text=True,
    )
    if check and proc.returncode != 0:
        err = proc.stderr.strip() or proc.stdout.strip() or f"exit code {proc.returncode}"
        die(f"command failed ({' '.join(args)}): {err}")
    return proc


def run_guard_stdin(wf_dir: str, subcmd: str, payload_str: str, policy: str = "", extra_args: list[str] | None = None, check: bool = True):
    bin_path = resolve_bin(wf_dir)
    cmd = [bin_path, "guard", subcmd]
    if policy:
        cmd.extend(["--policy", policy])
    if extra_args:
        cmd.extend(extra_args)
    proc = subprocess.run(cmd, input=payload_str, capture_output=True, text=True)
    if proc.returncode != 0:
        if check:
            # Print structured verdict JSON to stdout when guard emitted one so callers can inspect violations.
            out = proc.stdout.strip()
            if out:
                print(out)
            err = proc.stderr.strip()
            if err:
                print(f"[agy-workflow] error: {err}", file=sys.stderr)
            else:
                print(f"[agy-workflow] error: agy-admin guard {subcmd} rejected payload (exit {proc.returncode})", file=sys.stderr)
            sys.exit(proc.returncode)
        return None
    out = proc.stdout.strip()
    if not out:
        if check:
            die(f"agy-admin guard {subcmd} returned empty output")
        return None
    return json.loads(out)


def run_guard_file(wf_dir: str, subcmd: str, input_path: str, policy: str = "", extra_args: list[str] | None = None):
    if not input_path or not os.path.isfile(input_path):
        die(f"{subcmd} input file not found: {input_path}")
    data = Path(input_path).read_text(encoding="utf-8")
    return run_guard_stdin(wf_dir, subcmd, data, policy=policy, extra_args=extra_args, check=True)


def canon_path(p: str) -> str:
    path = Path(p)
    if path.is_dir():
        return os.path.realpath(str(path))
    parent = path.parent
    if parent.is_dir():
        return os.path.join(os.path.realpath(str(parent)), path.name)
    return str(path).rstrip("/") or "/"


def is_contracted_worktree_root(path: str) -> bool:
    cleaned = os.path.normpath(path).replace("\\", "/")
    if CREATED_ROOT_RE.match(cleaned):
        return True
    custom_root = os.environ.get("AGY_WORKTREE_ROOT", "").strip()
    if custom_root:
        cr = os.path.normpath(custom_root).replace("\\", "/").rstrip("/")
        if cr and cleaned.startswith(cr + "/"):
            return True
    return False


def resolve_repo_root(repo_dir: str) -> str:
    d = repo_dir or "."
    proc = run_cmd(["git", "-C", d, "rev-parse", "--show-toplevel"], check=False)
    if proc.returncode != 0:
        die(f"not inside a git repository: {d}")
    return proc.stdout.strip()


def resolve_primary_worktree(repo_dir: str) -> str:
    d = repo_dir or "."
    proc = run_cmd(["git", "-C", d, "rev-parse", "--path-format=absolute", "--git-common-dir"], check=False)
    if proc.returncode != 0:
        die(f"unable to resolve git common dir for: {d}")
    common_dir = proc.stdout.strip()
    if os.path.basename(common_dir) == ".git":
        return os.path.dirname(common_dir)
    wts = list_worktrees(d)
    if not wts:
        die(f"unable to resolve primary worktree for: {d}")
    return wts[0]["path"]


def normalize_repo_url(raw: str) -> str:
    normalized = raw.strip()
    m = GH_URL_SSH_RE.match(normalized) or GH_URL_SSH_PROTO_RE.match(normalized) or GH_URL_HTTPS_RE.match(normalized)
    if m:
        slug = m.group(1)
        if slug.endswith(".git"):
            slug = slug[:-4]
        normalized = f"https://github.com/{slug}.git"
    if not GH_URL_CONTRACT_RE.match(normalized):
        die(
            f"repository URL '{raw}' does not match GitHub HTTPS contract pattern "
            "(pass repo_url=https://github.com/<owner>/<repo>.git)"
        )
    return normalized


def detect_repo_url(repo_dir: str, override: str = "") -> str:
    raw = (override or os.environ.get("AGY_WORKFLOW_REPO_URL", "")).strip()
    if not raw:
        proc = run_cmd(["git", "-C", repo_dir, "remote", "get-url", "origin"], check=False)
        if proc.returncode == 0:
            raw = proc.stdout.strip()
    if not raw:
        die(f"could not determine origin remote URL for '{repo_dir}'; pass repo_url=...")
    return normalize_repo_url(raw)


def repo_slug_from_url(url: str) -> str:
    slug = url
    if slug.startswith("https://github.com/"):
        slug = slug[len("https://github.com/"):]
    if slug.endswith(".git"):
        slug = slug[:-4]
    return slug


def repo_name_from_url(url: str) -> str:
    return repo_slug_from_url(url).rsplit("/", 1)[-1]


def validate_positive_int(val: str, label: str) -> int:
    s = (val or "").strip()
    if not POSITIVE_INT_RE.match(s):
        die(f"{label} must be a positive integer, got '{val}'")
    return int(s)


def validate_sha256(val: str, label: str):
    if not SHA256_RE.match((val or "").strip()):
        die(f"{label} must be a 64-character lowercase hex SHA-256 digest, got '{val}'")


def validate_surface(val: str):
    if val not in ("cli", "desktop"):
        die(f"surface must be 'cli' or 'desktop', got '{val}'")


def validate_worktree_branch(branch: str):
    if not WORKTREE_BRANCH_RE.match(branch):
        die(f"branch '{branch}' does not match contracted worktree branch pattern")


def validate_worker_branch(branch: str):
    if branch in ("main", "integration/main") or branch.startswith("integration/"):
        die(f"worker branch must not be '{branch}' (expected feat/*, fix/*, or test/*)")
    if not WORKER_BRANCH_RE.match(branch):
        die(f"worker branch '{branch}' must match ^(feat|fix|test)/[a-z0-9][a-z0-9._/-]*$")


def sanitize_seed_id(raw: str) -> str:
    s = re.sub(r"[^a-z0-9_-]+", "-", raw.lower())
    s = re.sub(r"^[^a-z0-9]+", "", s)
    s = re.sub(r"-+$", "", s)
    if not s:
        s = "seed-agy"
    while len(s) < 3:
        s += "0"
    return s[:64]


def default_worktree_path(repo_name: str, branch: str) -> str:
    root = os.environ.get("AGY_WORKTREE_ROOT", "").strip()
    if not root:
        root = os.path.join(os.path.expanduser("~"), "src", "worktrees")
    root = root.rstrip("/")
    slug = branch.replace("/", "-")
    return f"{root}/{repo_name}/{slug}"


def resolve_ref_oid(repo_dir: str, ref: str) -> str:
    proc = run_cmd(["git", "-C", repo_dir, "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}"], check=False)
    if proc.returncode != 0:
        return ""
    return proc.stdout.strip()


def is_ancestor(repo_dir: str, commit: str, target_ref: str) -> bool:
    proc = run_cmd(["git", "-C", repo_dir, "merge-base", "--is-ancestor", commit, target_ref], check=False)
    return proc.returncode == 0


def ref_exists(repo_dir: str, ref: str) -> bool:
    proc = run_cmd(["git", "-C", repo_dir, "show-ref", "--verify", "--quiet", ref], check=False)
    return proc.returncode == 0


def worktree_is_clean(wt_dir: str) -> bool:
    proc = run_cmd(["git", "-C", wt_dir, "status", "--porcelain", "--ignored=matching"], check=False)
    if proc.returncode != 0:
        return False
    return proc.stdout == ""


def _parse_ls_entries(output: str) -> list[dict]:
    entries = []
    for line in output.splitlines():
        if not line:
            continue
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        meta = parts[0].split(" ")
        path = "\t".join(parts[1:])
        if not path or not meta:
            continue
        mode = meta[0]
        if mode == "120000":
            kind = "symlink"
        elif mode == "160000":
            kind = "dir"
        else:
            kind = "file"
        entries.append({"path": path, "kind": kind, "mode": mode})
    return entries


def build_tree_snapshot_from_commit(repo_dir: str, repo_url: str, ref: str, commit_oid: str) -> dict:
    proc = run_cmd(["git", "-C", repo_dir, "-c", "core.quotepath=false", "ls-tree", "-r", "--full-tree", commit_oid])
    return {
        "repo": repo_url,
        "ref": ref,
        "commitOID": commit_oid,
        "entries": _parse_ls_entries(proc.stdout),
        "untracked": [],
        "ignoredDirty": [],
    }


def build_tree_snapshot_from_worktree(wt_dir: str, repo_url: str, ref: str, commit_oid: str) -> dict:
    ls_proc = run_cmd(["git", "-C", wt_dir, "-c", "core.quotepath=false", "ls-files", "-s"])
    st_proc = run_cmd(
        ["git", "-C", wt_dir, "-c", "core.quotepath=false", "status", "--porcelain=v1", "-uall", "--ignored=matching"]
    )
    untracked = []
    ignored = []
    for line in st_proc.stdout.splitlines():
        if line.startswith("?? "):
            p = line[3:].rstrip("/")
            if p:
                untracked.append(p)
        elif line.startswith("!! "):
            p = line[3:].rstrip("/")
            if p:
                ignored.append(p)
    return {
        "repo": repo_url,
        "ref": ref,
        "commitOID": commit_oid,
        "entries": _parse_ls_entries(ls_proc.stdout),
        "untracked": untracked,
        "ignoredDirty": ignored,
    }


def build_seed_json(
    seed_id: str,
    conversation_id: str,
    surface: str,
    project_id: str,
    prompt_digest: str,
    repo_url: str,
    base_ref: str,
    base_commit: str,
    target_role: str,
    target_branch: str,
    worktree_path: str,
    locked: bool,
    tree_snapshot: dict,
) -> dict:
    conv = {
        "conversationId": conversation_id,
        "surface": surface,
        "promptDigest": prompt_digest,
    }
    if project_id:
        conv["projectId"] = project_id
    return {
        "seedId": seed_id,
        "conversation": conv,
        "repository": repo_url,
        "baseRef": base_ref,
        "baseCommit": base_commit,
        "targetRole": target_role,
        "targetBranch": target_branch,
        "worktreePath": worktree_path,
        "locked": locked,
        "storage": "filesystem",
        "treeSnapshot": tree_snapshot,
    }


def list_worktrees(repo_dir: str) -> list[dict]:
    proc = run_cmd(["git", "-C", repo_dir, "worktree", "list", "--porcelain"])
    items = []
    cur = {}

    def flush():
        if cur.get("path") and not cur.get("bare"):
            items.append({
                "path": cur["path"],
                "head": cur.get("head") or ("0" * 40),
                "branch": cur.get("branch") or "HEAD",
                "locked": bool(cur.get("locked", False)),
                "prunable": bool(cur.get("prunable", False)),
            })

    for line in proc.stdout.splitlines():
        if not line:
            flush()
            cur = {}
            continue
        if line.startswith("worktree "):
            flush()
            cur = {"path": line[len("worktree "):]}
        elif line.startswith("HEAD "):
            cur["head"] = line[len("HEAD "):]
        elif line.startswith("branch "):
            b = line[len("branch "):]
            if b.startswith("refs/heads/"):
                b = b[len("refs/heads/"):]
            cur["branch"] = b
        elif line == "locked" or line.startswith("locked "):
            cur["locked"] = True
        elif line == "prunable" or line.startswith("prunable "):
            cur["prunable"] = True
        elif line == "bare":
            cur["bare"] = True
    flush()
    return items


def build_topology_snapshot(repo_dir: str, repo_url: str, integration_branch: str = "integration/main") -> dict:
    main_ref = "refs/heads/main"
    main_oid = resolve_ref_oid(repo_dir, main_ref)
    if not main_oid:
        main_ref = "refs/remotes/origin/main"
        main_oid = resolve_ref_oid(repo_dir, main_ref)

    int_ref = f"refs/heads/{integration_branch}"
    int_oid = resolve_ref_oid(repo_dir, int_ref)
    if not int_oid:
        int_ref = f"refs/remotes/origin/{integration_branch}"
        int_oid = resolve_ref_oid(repo_dir, int_ref)

    worktrees = []
    for wt in list_worktrees(repo_dir):
        wt_path = wt["path"]
        wt_head = wt["head"]
        wt_branch = wt["branch"] or "HEAD"
        wt_locked = wt["locked"]
        wt_prunable = wt["prunable"]

        if wt_branch == "main":
            role = "main"
        elif wt_branch == integration_branch:
            role = "integration"
        elif wt_branch.startswith("test/"):
            role = "test"
        else:
            role = "feature"

        freshly_seeded = bool(
            (main_oid and wt_head == main_oid) or (int_oid and wt_head == int_oid)
        )
        merged_int = False
        merged_main = False
        if role not in ("main", "integration") and wt_head and not freshly_seeded:
            if int_oid and is_ancestor(repo_dir, wt_head, int_ref):
                merged_int = True
            if main_oid and is_ancestor(repo_dir, wt_head, main_ref):
                merged_main = True

        clean = False
        if not wt_prunable and os.path.isdir(wt_path):
            st = run_cmd(["git", "-C", wt_path, "status", "--porcelain=v1"], check=False)
            clean = st.returncode == 0 and st.stdout == ""

        worktrees.append({
            "path": wt_path,
            "role": role,
            "branch": wt_branch,
            "headCommit": wt_head,
            "locked": wt_locked,
            "prunable": wt_prunable,
            "clean": clean,
            "mergedIntoIntegration": merged_int,
            "mergedIntoMain": merged_main,
        })

    return {
        "repository": repo_url,
        "integrationBranch": integration_branch,
        "worktrees": worktrees,
    }


def find_worktree_for_path(repo_dir: str) -> dict:
    wt_root = resolve_repo_root(repo_dir)
    wt_canon = canon_path(wt_root)
    primary = resolve_primary_worktree(wt_root)
    for wt in list_worktrees(primary):
        if canon_path(wt["path"]) == wt_canon:
            return {**wt, "primary": primary}
    die(f"could not locate worktree metadata for '{wt_root}'")


def write_json_file(path: str, data: dict):
    p = Path(path)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def validate_explicit_rel_paths(paths_json: str) -> list[str]:
    try:
        parsed = json.loads(paths_json)
    except json.JSONDecodeError as exc:
        die(f"paths_json must be a valid JSON array of relative paths: {exc}")
    if not isinstance(parsed, list) or len(parsed) == 0:
        die("paths_json must be a non-empty JSON array of explicit relative file paths")
    out = []
    for idx, item in enumerate(parsed):
        if not isinstance(item, str) or not item.strip():
            die(f"paths_json[{idx}] must be a non-empty string")
        if item in (".", "*", "..", "./"):
            die(f"paths_json[{idx}] rejects wildcard/directory shorthand '{item}'; pass explicit file paths")
        if item.startswith("/") or "\\" in item:
            die(f"paths_json[{idx}] must be a relative POSIX path, got '{item}'")
        if "\x00" in item:
            die(f"paths_json[{idx}] contains NUL byte")
        parts = item.split("/")
        for seg in parts:
            if seg in ("", "..", "."):
                die(f"paths_json[{idx}] contains invalid path segment in '{item}'")
        out.append(item)
    return out


def body_closes_issue(text: str, issue_num: int) -> bool:
    pat = re.compile(
        rf"(close|closes|closed|fix|fixes|fixed|resolve|resolves|resolved)\s+#{issue_num}([^0-9]|$)",
        re.IGNORECASE,
    )
    return bool(pat.search(text or ""))
