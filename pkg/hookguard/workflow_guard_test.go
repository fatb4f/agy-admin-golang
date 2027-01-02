package hookguard_test

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	agyadmin "github.com/agy-admin/agy-admin-go"
	"github.com/agy-admin/agy-admin-go/pkg/hookguard"
)

func runGitCmd(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git -C %s %v failed: %v\n%s", dir, args, err, string(out))
	}
	return strings.TrimSpace(string(out))
}

func initWorkflowTestRepo(t *testing.T) (primaryDir, wtRoot string) {
	t.Helper()
	base := t.TempDir()
	primaryDir = filepath.Join(base, "demo-repo")
	wtRoot = filepath.Join(base, "worktrees")
	if err := os.MkdirAll(primaryDir, 0o755); err != nil {
		t.Fatalf("mkdir primaryDir: %v", err)
	}
	if err := os.MkdirAll(wtRoot, 0o755); err != nil {
		t.Fatalf("mkdir wtRoot: %v", err)
	}
	runGitCmd(t, primaryDir, "init", "--initial-branch=main")
	runGitCmd(t, primaryDir, "config", "user.name", "AGY Test")
	runGitCmd(t, primaryDir, "config", "user.email", "agy-test@example.com")
	writeFile(t, filepath.Join(primaryDir, "readme.md"), "hello\n")
	runGitCmd(t, primaryDir, "add", ".")
	runGitCmd(t, primaryDir, "commit", "-m", "chore: init")
	return primaryDir, wtRoot
}

func TestCheckWorkflowWrite(t *testing.T) {
	primaryDir, wtRoot := initWorkflowTestRepo(t)
	t.Setenv("AGY_WORKTREE_ROOT", wtRoot)

	intWT := filepath.Join(wtRoot, "demo-repo", "integration-main")
	runGitCmd(t, primaryDir, "worktree", "add", "-b", "integration/main", intWT, "main")
	runGitCmd(t, primaryDir, "worktree", "lock", "--reason", "integration", intWT)

	validWorkerWT := filepath.Join(wtRoot, "demo-repo", "feat-auth")
	runGitCmd(t, primaryDir, "worktree", "add", "-b", "feat/auth", validWorkerWT, "integration/main")

	lockedWorkerWT := filepath.Join(wtRoot, "demo-repo", "fix-locked")
	runGitCmd(t, primaryDir, "worktree", "add", "-b", "fix/locked", lockedWorkerWT, "integration/main")
	runGitCmd(t, primaryDir, "worktree", "lock", "--reason", "bad", lockedWorkerWT)

	badBranchWT := filepath.Join(wtRoot, "demo-repo", "misc-branch")
	runGitCmd(t, primaryDir, "worktree", "add", "-b", "chore/misc", badBranchWT, "integration/main")

	outsideWT := filepath.Join(t.TempDir(), "feat-outside")
	runGitCmd(t, primaryDir, "worktree", "add", "-b", "feat/outside", outsideWT, "integration/main")

	detachedWT := filepath.Join(wtRoot, "demo-repo", "detached")
	runGitCmd(t, primaryDir, "worktree", "add", "--detach", detachedWT, "main")

	unbornDir := filepath.Join(t.TempDir(), "unborn")
	if err := os.MkdirAll(unbornDir, 0o755); err != nil {
		t.Fatalf("mkdir unborn: %v", err)
	}
	runGitCmd(t, unbornDir, "init", "--initial-branch=main")

	nonGitDir := t.TempDir()

	policy := hookguard.Policy{EnableWorkflowGate: true}

	tests := []struct {
		name       string
		path       string
		wantDeny   bool
		wantSubstr string
	}{
		{"deny_main", filepath.Join(primaryDir, "readme.md"), true, `protected branch "main"`},
		{"deny_integration", filepath.Join(intWT, "readme.md"), true, `integration branch "integration/main"`},
		{"allow_valid_worker", filepath.Join(validWorkerWT, "newfile.go"), false, ""},
		{"deny_locked_worker", filepath.Join(lockedWorkerWT, "readme.md"), true, "locked worktree"},
		{"deny_bad_branch", filepath.Join(badBranchWT, "readme.md"), true, "non-contracted branch"},
		{"deny_outside_root", filepath.Join(outsideWT, "readme.md"), true, "outside '~/src/worktrees/*'"},
		{"deny_detached", filepath.Join(detachedWT, "readme.md"), true, "detached HEAD"},
		{"allow_unborn_repo", filepath.Join(unbornDir, "readme.md"), false, ""},
		{"allow_non_git", filepath.Join(nonGitDir, "notes.txt"), false, ""},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			dec, reason, matched := hookguard.CheckWorkflowWrite(tc.path, filepath.Dir(tc.path), policy)
			if tc.wantDeny {
				if !matched || dec != "deny" {
					t.Fatalf("expected deny for %s, got dec=%q matched=%v reason=%q", tc.path, dec, matched, reason)
				}
				if tc.wantSubstr != "" && !strings.Contains(reason, tc.wantSubstr) {
					t.Fatalf("reason %q missing expected substring %q", reason, tc.wantSubstr)
				}
			} else if matched || dec == "deny" {
				t.Fatalf("expected allow for %s, got dec=%q matched=%v reason=%q", tc.path, dec, matched, reason)
			}
		})
	}

	t.Run("disabled_allows_main", func(t *testing.T) {
		dec, _, matched := hookguard.CheckWorkflowWrite(filepath.Join(primaryDir, "readme.md"), primaryDir, hookguard.Policy{EnableWorkflowGate: false})
		if matched || dec == "deny" {
			t.Fatalf("expected allow when EnableWorkflowGate=false")
		}
	})
}

func TestCheckWorkflowCommand(t *testing.T) {
	primaryDir, wtRoot := initWorkflowTestRepo(t)
	t.Setenv("AGY_WORKTREE_ROOT", wtRoot)

	intWT := filepath.Join(wtRoot, "demo-repo", "integration-main")
	runGitCmd(t, primaryDir, "worktree", "add", "-b", "integration/main", intWT, "main")

	workerWT := filepath.Join(wtRoot, "demo-repo", "feat-gate")
	runGitCmd(t, primaryDir, "worktree", "add", "-b", "feat/gate", workerWT, "integration/main")

	policy := hookguard.Policy{EnableWorkflowGate: true}

	tests := []struct {
		name     string
		cwd      string
		cmd      string
		wantDeny bool
	}{
		{"deny_commit_on_main", primaryDir, `git commit -m "direct"`, true},
		{"deny_commit_on_integration", intWT, `git commit -m "direct"`, true},
		{"deny_commit_via_dash_C", workerWT, "git -C " + primaryDir + ` commit -m "direct"`, true},
		{"allow_commit_in_worker", workerWT, `git commit -m "feat: ok"`, false},
		{"deny_push_main_implicit", primaryDir, "git push origin", true},
		{"deny_push_main_explicit", workerWT, "git push origin main", true},
		{"deny_push_head_to_main", workerWT, "git push origin HEAD:refs/heads/main", true},
		{"deny_force_push_integration", intWT, "git push --force origin integration/main", true},
		{"allow_normal_push_integration", intWT, "git push origin integration/main", false},
		{"allow_push_worker", workerWT, "git push -u origin feat/gate", false},
		{"allow_delete_remote_worker", primaryDir, "git push origin --delete feat/gate", false},
		{"deny_worktree_add_outside", primaryDir, "git worktree add -b feat/bad /tmp/bad-wt integration/main", true},
		{"allow_worktree_add_contracted", primaryDir, "git worktree add -b feat/ok " + filepath.Join(wtRoot, "demo-repo", "feat-ok") + " integration/main", false},
		{"deny_nested_bash_c", primaryDir, `bash -c "git commit -m nope"`, true},
		{"allow_git_status_on_main", primaryDir, "git status --short", false},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			dec, reason, matched := hookguard.CheckWorkflowCommand(tc.cmd, tc.cwd, policy)
			if tc.wantDeny {
				if !matched || dec != "deny" {
					t.Fatalf("expected deny for %q in %s, got dec=%q matched=%v reason=%q", tc.cmd, tc.cwd, dec, matched, reason)
				}
			} else if matched || dec == "deny" {
				t.Fatalf("expected allow for %q in %s, got dec=%q matched=%v reason=%q", tc.cmd, tc.cwd, dec, matched, reason)
			}
		})
	}
}

func TestDispatchWorkflowGateEndToEnd(t *testing.T) {
	primaryDir, wtRoot := initWorkflowTestRepo(t)
	t.Setenv("AGY_WORKTREE_ROOT", wtRoot)
	t.Setenv("AGY_ADMIN_CACHE_DIR", t.TempDir())

	payload := map[string]any{
		"cwd": primaryDir,
		"toolCall": map[string]any{
			"name": "write_file",
			"args": map[string]any{
				"Path": filepath.Join(primaryDir, "readme.md"),
			},
		},
	}
	raw, _ := json.Marshal(payload)
	outBytes := hookguard.Dispatch(agyadmin.ContractFS, "pre-write", raw)
	var out hookguard.PreToolUseOutput
	if err := json.Unmarshal(outBytes, &out); err != nil {
		t.Fatalf("unmarshal pre-write output: %v (%s)", err, string(outBytes))
	}
	if out.Decision != "deny" || !strings.Contains(out.Reason, "agy-admin:workflow-gate") {
		t.Fatalf("expected workflow-gate deny, got %+v", out)
	}
}

func TestCheckWorkflowCommandRouterInterlock(t *testing.T) {
	primaryDir, wtRoot := initWorkflowTestRepo(t)
	t.Setenv("AGY_WORKTREE_ROOT", wtRoot)
	workerWT := filepath.Join(wtRoot, "demo-repo", "feat-ok")
	runGitCmd(t, primaryDir, "worktree", "add", "-b", "feat/ok", workerWT, "main")

	policy := hookguard.Policy{
		EnableWorkflowGate:    true,
		EnableRouterInterlock: true,
	}

	tests := []struct {
		name     string
		cwd      string
		cmd      string
		wantDeny bool
	}{
		// Raw mutating git denied
		{"deny_git_add", workerWT, "git add foo.go", true},
		{"deny_git_commit", workerWT, `git commit -m "feat: x"`, true},
		{"deny_git_push", workerWT, "git push -u origin feat/ok", true},
		{"deny_git_worktree_add", primaryDir, "git worktree add -b feat/new " + filepath.Join(wtRoot, "demo-repo", "feat-new") + " main", true},
		{"deny_git_worktree_remove", primaryDir, "git worktree remove " + workerWT, true},
		{"deny_git_worktree_lock", primaryDir, "git worktree lock " + workerWT, true},
		{"deny_git_checkout_b", primaryDir, "git checkout -b feat/bad", true},
		{"deny_git_switch_c", primaryDir, "git switch -c feat/bad", true},
		{"deny_git_merge_on_main", primaryDir, "git merge feat/ok", true},
		{"deny_git_reset_hard_on_main", primaryDir, "git reset --hard HEAD~1", true},
		// Raw mutating gh denied
		{"deny_gh_pr_create", workerWT, `gh pr create --title "x" --body "y"`, true},
		{"deny_gh_pr_merge", primaryDir, "gh pr merge 12", true},
		{"deny_gh_api_post", primaryDir, "gh api -X POST repos/o/r/milestones -f title=m", true},
		{"deny_gh_api_field", primaryDir, "gh api repos/o/r/issues -f title=x", true},
		// Subagent shell bypass closure
		{"deny_just_router_workflow_file", workerWT, "just -f workflow/justfile workflow-verify", true},
		{"deny_just_router_home_file", workerWT, "just --justfile ~/.config/agy-admin/justfile pull-ledger", true},
		{"deny_just_mutating_recipe", workerWT, "just workflow-commit", true},
		{"deny_just_sync_brain", workerWT, "just sync-brain", true},
		{"deny_brain_push_apply", workerWT, "brain-push --file /tmp/t.json --apply", true},
		{"deny_brain_push_apply_true", workerWT, "brain-push --file /tmp/t.json --apply=true", true},
		// Read-only / safe operations allowed
		{"allow_git_status", primaryDir, "git status --short", false},
		{"allow_git_diff", primaryDir, "git diff --stat", false},
		{"allow_gh_pr_view", primaryDir, "gh pr view 12 --json number,state", false},
		{"allow_gh_pr_list", primaryDir, "gh pr list --state open", false},
		{"allow_gh_api_get", primaryDir, "gh api repos/o/r --jq .default_branch", false},
		{"allow_just_vet", workerWT, "just vet", false},
		{"allow_just_dump_router", workerWT, "just --justfile workflow/justfile --dump --dump-format json", false},
		{"allow_just_list_router", workerWT, "just -f workflow/justfile --list", false},
		{"allow_brain_push_dry_run", workerWT, "brain-push --file /tmp/t.json --dry-run", false},
		{"allow_brain_push_apply_false", workerWT, "brain-push --file /tmp/t.json --apply=false", false},
		{"allow_brain_push_validate_only", workerWT, "brain-push --file /tmp/t.json --validate-only", false},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			dec, reason, matched := hookguard.CheckWorkflowCommand(tc.cmd, tc.cwd, policy)
			if tc.wantDeny {
				if !matched || dec != "deny" {
					t.Fatalf("expected deny for %q, got dec=%q matched=%v reason=%q", tc.cmd, dec, matched, reason)
				}
			} else if matched || dec == "deny" {
				t.Fatalf("expected allow for %q, got dec=%q matched=%v reason=%q", tc.cmd, dec, matched, reason)
			}
		})
	}
}
