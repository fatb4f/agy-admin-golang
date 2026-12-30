package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"
)

func runScript(t *testing.T, cwd string, env []string, script string, args ...string) (string, string, error) {
	t.Helper()
	cmd := exec.Command(script, args...)
	cmd.Dir = cwd
	cmd.Env = env
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	err := cmd.Run()
	return stdout.String(), stderr.String(), err
}

func runGit(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git -C %s %v failed: %v\n%s", dir, args, err, string(out))
	}
	return strings.TrimSpace(string(out))
}

func TestWorkflowOrchestrationAndCleanupScripts(t *testing.T) {
	for _, req := range []string{"bash", "git", "jq"} {
		if _, err := exec.LookPath(req); err != nil {
			t.Fatalf("required tool %q not found on PATH: %v", req, err)
		}
	}

	repoRoot, err := filepath.Abs(filepath.Join("..", ".."))
	if err != nil {
		t.Fatalf("abs repoRoot: %v", err)
	}
	scriptsDir := filepath.Join(repoRoot, "scripts")

	t.Run("bash_syntax_and_permissions", func(t *testing.T) {
		allScripts := []struct {
			name       string
			executable bool
		}{
			{"workflow_lib.sh", false},
			{"workflow_seed_integration.sh", true},
			{"workflow_create_worker.sh", true},
			{"workflow_open_pr.sh", true},
			{"workflow_cleanup_worktree.sh", true},
			{"workflow_verify.sh", true},
		}
		for _, sc := range allScripts {
			p := filepath.Join(scriptsDir, sc.name)
			info, err := os.Stat(p)
			if err != nil {
				t.Fatalf("stat %s: %v", p, err)
			}
			if sc.executable && info.Mode()&0o111 == 0 {
				t.Fatalf("expected %s to be executable, mode=%o", p, info.Mode())
			}
			out, err := exec.Command("bash", "-n", p).CombinedOutput()
			if err != nil {
				t.Fatalf("bash -n %s failed: %v\n%s", p, err, string(out))
			}
		}
	})

	t.Run("end_to_end_basic_workflow_lifecycle", func(t *testing.T) {
		homeDir, err := os.UserHomeDir()
		if err != nil {
			t.Fatalf("resolve home dir: %v", err)
		}
		homePattern := regexp.MustCompile(`^(/(home|Users)/[a-zA-Z0-9._-]+|/root)$`)
		if !homePattern.MatchString(homeDir) {
			t.Skipf("skipping live ~/src/worktrees root test: HOME=%q does not match contract home root pattern", homeDir)
		}

		bin := buildTestBinary(t)
		const repoURL = "https://github.com/example-org/example-repo.git"

		tmpDir := t.TempDir()
		originDir := filepath.Join(tmpDir, "origin.git")
		primaryDir := filepath.Join(tmpDir, "example-repo")
		fakeBinDir := filepath.Join(tmpDir, "fakebin")
		fakeGHLog := filepath.Join(tmpDir, "fake-gh.log")

		// Place ephemeral test worktrees under ~/src/worktrees/ so unmodified default
		// CUE contracts (`_createdWorktreePathPattern`) are exercised strictly.
		wtRoot := filepath.Join(homeDir, "src", "worktrees", fmt.Sprintf(".agy-wf-test-%d-%d", os.Getpid(), time.Now().UnixNano()))
		if err := os.MkdirAll(wtRoot, 0o755); err != nil {
			t.Fatalf("mkdir %s: %v", wtRoot, err)
		}
		t.Cleanup(func() {
			// Best-effort unlock integration worktree before deleting temp worktree root.
			intPath := filepath.Join(wtRoot, "example-repo", "integration-main")
			_ = exec.Command("git", "-C", primaryDir, "worktree", "unlock", intPath).Run()
			_ = os.RemoveAll(wtRoot)
			_ = exec.Command("git", "-C", primaryDir, "worktree", "prune").Run()
		})

		// Create fake gh CLI shim to verify exact PR creation invocations offline.
		if err := os.MkdirAll(fakeBinDir, 0o755); err != nil {
			t.Fatalf("mkdir fakebin: %v", err)
		}
		fakeGHPath := filepath.Join(fakeBinDir, "gh")
		fakeGHScript := `#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "api" && "${2:-}" == repos/*/milestones/* ]]; then
  echo "Basic Workflow"
  exit 0
fi
if [[ "${1:-}" == "pr" && "${2:-}" == "create" ]]; then
  printf '%s\n' "$@" | jq -Rn '[inputs]' >> "$FAKE_GH_LOG"
  echo "https://github.com/example-org/example-repo/pull/101"
  exit 0
fi
echo "unexpected fake gh invocation: $*" >&2
exit 1
`
		if err := os.WriteFile(fakeGHPath, []byte(fakeGHScript), 0o755); err != nil {
			t.Fatalf("write fake gh: %v", err)
		}

		// Initialize bare origin + primary main repo with contract-compliant files.
		if err := os.MkdirAll(originDir, 0o755); err != nil {
			t.Fatalf("mkdir originDir: %v", err)
		}
		runGit(t, originDir, "init", "--bare", "--initial-branch=main")

		if err := os.MkdirAll(primaryDir, 0o755); err != nil {
			t.Fatalf("mkdir primaryDir: %v", err)
		}
		runGit(t, primaryDir, "init", "--initial-branch=main")
		runGit(t, primaryDir, "config", "user.name", "AGY Test")
		runGit(t, primaryDir, "config", "user.email", "agy-test@example.com")
		runGit(t, primaryDir, "remote", "add", "origin", originDir)

		for rel, content := range map[string]string{
			"go.mod":                           "module github.com/example-org/example-repo\n\ngo 1.27\n",
			"contracts/basic_workflow/main.cue": "package basic_workflow\n",
			"scripts/placeholder.sh":           "#!/usr/bin/env bash\necho ok\n",
		} {
			full := filepath.Join(primaryDir, rel)
			if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
				t.Fatalf("mkdir %s: %v", rel, err)
			}
			if err := os.WriteFile(full, []byte(content), 0o644); err != nil {
				t.Fatalf("write %s: %v", rel, err)
			}
		}
		runGit(t, primaryDir, "add", ".")
		runGit(t, primaryDir, "commit", "-m", "chore: initial main commit")
		runGit(t, primaryDir, "push", "-u", "origin", "main")
		mainHead := runGit(t, primaryDir, "rev-parse", "HEAD")

		baseEnv := append(os.Environ(),
			"PATH="+fakeBinDir+string(os.PathListSeparator)+os.Getenv("PATH"),
			"AGY_ADMIN_BIN="+bin,
			"AGY_WORKTREE_ROOT="+wtRoot,
			"AGY_WORKFLOW_REPO_URL="+repoURL,
			"FAKE_GH_LOG="+fakeGHLog,
		)

		seedIntScript := filepath.Join(scriptsDir, "workflow_seed_integration.sh")
		createWorkerScript := filepath.Join(scriptsDir, "workflow_create_worker.sh")
		openPRScript := filepath.Join(scriptsDir, "workflow_open_pr.sh")
		cleanupScript := filepath.Join(scriptsDir, "workflow_cleanup_worktree.sh")
		verifyScript := filepath.Join(scriptsDir, "workflow_verify.sh")

		// 1. Fail-closed: cannot create worker before integration/main is seeded.
		if _, _, err := runScript(t, primaryDir, baseEnv, createWorkerScript,
			"--repo-dir", primaryDir,
			"--branch", "feat/sub-issue-42",
			"--sub-issue", "42",
			"--parent-issue", "5",
		); err == nil {
			t.Fatalf("expected create_worker before integration/main seed to fail closed")
		}

		// 2. Stage 5a: Dry-run seed integration/main (must not create directory).
		dryOut, dryErr, err := runScript(t, primaryDir, baseEnv, seedIntScript,
			"--repo-dir", primaryDir,
			"--parent-issue", "5",
			"--milestone", "1",
			"--dry-run",
		)
		if err != nil {
			t.Fatalf("seed_integration --dry-run failed: %v\nstderr=%s\nstdout=%s", err, dryErr, dryOut)
		}
		var drySeedRes struct {
			Action       string `json:"action"`
			WorktreePath string `json:"worktreePath"`
			Locked       bool   `json:"locked"`
			SeedVerdict  struct {
				Admitted bool `json:"admitted"`
			} `json:"seedVerdict"`
		}
		if err := json.Unmarshal([]byte(dryOut), &drySeedRes); err != nil {
			t.Fatalf("unmarshal dry-run seed result: %v\n%s", err, dryOut)
		}
		if drySeedRes.Action != "dry-run" || !drySeedRes.Locked || !drySeedRes.SeedVerdict.Admitted {
			t.Fatalf("unexpected dry-run seed result: %+v", drySeedRes)
		}
		if _, statErr := os.Stat(drySeedRes.WorktreePath); !os.IsNotExist(statErr) {
			t.Fatalf("dry-run should not have created %s", drySeedRes.WorktreePath)
		}

		// 3. Stage 5a: Real seed locked integration/main from main HEAD + topology check.
		intSeedFile := filepath.Join(tmpDir, "integration-seed.json")
		seedOut, seedErr, err := runScript(t, primaryDir, baseEnv, seedIntScript,
			"--repo-dir", primaryDir,
			"--parent-issue", "5",
			"--milestone", "1",
			"--verify-topology",
			"--out-seed", intSeedFile,
		)
		if err != nil {
			t.Fatalf("seed_integration failed: %v\nstderr=%s\nstdout=%s", err, seedErr, seedOut)
		}
		var intSeedRes struct {
			Action          string `json:"action"`
			BaseCommit      string `json:"baseCommit"`
			HeadCommit      string `json:"headCommit"`
			WorktreePath    string `json:"worktreePath"`
			Locked          bool   `json:"locked"`
			SeedVerdict     struct{ Admitted bool `json:"admitted"` } `json:"seedVerdict"`
			TopologyVerdict struct{ OK bool `json:"ok"` }             `json:"topologyVerdict"`
		}
		if err := json.Unmarshal([]byte(seedOut), &intSeedRes); err != nil {
			t.Fatalf("unmarshal seed result: %v\n%s", err, seedOut)
		}
		if intSeedRes.Action != "seeded" || intSeedRes.BaseCommit != mainHead || !intSeedRes.Locked || !intSeedRes.SeedVerdict.Admitted || !intSeedRes.TopologyVerdict.OK {
			t.Fatalf("unexpected integration seed result: %+v", intSeedRes)
		}
		intWTPath := intSeedRes.WorktreePath

		// Push initial integration/main to bare origin so origin/integration/main exists.
		runGit(t, intWTPath, "push", "-u", "origin", "integration/main")

		// Idempotent --sync on existing locked integration/main.
		syncOut, syncErr, err := runScript(t, primaryDir, baseEnv, seedIntScript,
			"--repo-dir", primaryDir,
			"--sync",
			"--verify-topology",
		)
		if err != nil {
			t.Fatalf("seed_integration --sync failed: %v\nstderr=%s", err, syncErr)
		}
		var syncRes struct {
			Action          string `json:"action"`
			TopologyVerdict struct{ OK bool `json:"ok"` } `json:"topologyVerdict"`
		}
		if err := json.Unmarshal([]byte(syncOut), &syncRes); err != nil || syncRes.Action != "synced-noop" || !syncRes.TopologyVerdict.OK {
			t.Fatalf("unexpected --sync result: %s", syncOut)
		}

		// 4. Stage 5b: Fail-closed worker creation checks.
		if _, _, err := runScript(t, primaryDir, baseEnv, createWorkerScript,
			"--repo-dir", primaryDir,
			"--branch", "feat/bad-base",
			"--sub-issue", "42",
			"--base-ref", "refs/heads/main",
		); err == nil {
			t.Fatalf("expected worker seeded directly from main to fail closed")
		}
		if _, _, err := runScript(t, primaryDir, baseEnv, createWorkerScript,
			"--repo-dir", primaryDir,
			"--branch", "integration/main",
			"--sub-issue", "42",
		); err == nil {
			t.Fatalf("expected worker targeting integration/main branch to fail closed")
		}
		if _, _, err := runScript(t, primaryDir, baseEnv, createWorkerScript,
			"--repo-dir", primaryDir,
			"--branch", "feat/same-issue",
			"--sub-issue", "5",
			"--parent-issue", "5",
		); err == nil {
			t.Fatalf("expected worker with sub-issue == parent-issue to fail closed")
		}

		// Real worker creation from integration/main HEAD.
		workerSeedFile := filepath.Join(tmpDir, "worker-seed-42.json")
		wOut, wErr, err := runScript(t, primaryDir, baseEnv, createWorkerScript,
			"--repo-dir", primaryDir,
			"--branch", "feat/sub-issue-42",
			"--sub-issue", "42",
			"--parent-issue", "5",
			"--verify-topology",
			"--out-seed", workerSeedFile,
		)
		if err != nil {
			t.Fatalf("create_worker failed: %v\nstderr=%s\nstdout=%s", err, wErr, wOut)
		}
		var workerRes struct {
			Action          string `json:"action"`
			Role            string `json:"role"`
			BaseCommit      string `json:"baseCommit"`
			TargetBranch    string `json:"targetBranch"`
			WorktreePath    string `json:"worktreePath"`
			Locked          bool   `json:"locked"`
			SubIssue        int    `json:"subIssue"`
			SeedVerdict     struct{ Admitted bool `json:"admitted"` } `json:"seedVerdict"`
			TopologyVerdict struct{ OK bool `json:"ok"` }             `json:"topologyVerdict"`
		}
		if err := json.Unmarshal([]byte(wOut), &workerRes); err != nil {
			t.Fatalf("unmarshal worker result: %v\n%s", err, wOut)
		}
		if workerRes.Action != "created" || workerRes.Role != "feature" || workerRes.BaseCommit != mainHead || workerRes.Locked || workerRes.SubIssue != 42 || !workerRes.SeedVerdict.Admitted || !workerRes.TopologyVerdict.OK {
			t.Fatalf("unexpected worker creation result: %+v", workerRes)
		}
		workerWTPath := workerRes.WorktreePath

		// Verify workflow_verify.sh seed + topology on live worker worktree.
		if out, stderr, err := runScript(t, primaryDir, baseEnv, verifyScript,
			"seed",
			"--repo-dir", primaryDir,
			"--role", "feature",
			"--branch", "feat/sub-issue-42",
			"--worktree-path", workerWTPath,
		); err != nil {
			t.Fatalf("workflow_verify.sh seed failed: %v\nstderr=%s\nout=%s", err, stderr, out)
		}
		if out, stderr, err := runScript(t, primaryDir, baseEnv, verifyScript,
			"topology",
			"--repo-dir", primaryDir,
		); err != nil {
			t.Fatalf("workflow_verify.sh topology failed: %v\nstderr=%s\nout=%s", err, stderr, out)
		}

		// 5. Commit compliant change in worker worktree and test Stage 6 worker PR script.
		if err := os.WriteFile(filepath.Join(workerWTPath, "scripts", "sub42.sh"), []byte("#!/usr/bin/env bash\necho 42\n"), 0o755); err != nil {
			t.Fatalf("write sub42.sh: %v", err)
		}
		runGit(t, workerWTPath, "add", "scripts/sub42.sh")
		runGit(t, workerWTPath, "commit", "-m", "feat: implement sub-issue #42")
		workerHead := runGit(t, workerWTPath, "rev-parse", "HEAD")

		// Fail-closed: worker PR cannot target main.
		if _, _, err := runScript(t, workerWTPath, baseEnv, openPRScript,
			"--repo-dir", workerWTPath,
			"--mode", "worker",
			"--base-branch", "main",
			"--sub-issue", "42",
			"--parent-issue", "5",
			"--title", "feat: sub-issue 42",
			"--dry-run",
		); err == nil {
			t.Fatalf("expected worker PR targeting main to fail closed")
		}

		// Fail-closed: worker PR cannot close parent issue #5 directly.
		if _, _, err := runScript(t, workerWTPath, baseEnv, openPRScript,
			"--repo-dir", workerWTPath,
			"--mode", "worker",
			"--sub-issue", "42",
			"--parent-issue", "5",
			"--title", "feat: sub-issue 42",
			"--body", "Implements sub-issue work. Closes #5",
			"--dry-run",
		); err == nil {
			t.Fatalf("expected worker PR closing parent issue #5 to fail closed")
		}

		// Valid worker PR creation (pushes branch to bare origin and invokes fake gh).
		prOut, prErr, err := runScript(t, workerWTPath, baseEnv, openPRScript,
			"--repo-dir", workerWTPath,
			"--sub-issue", "42",
			"--parent-issue", "5",
			"--milestone", "1",
			"--title", "feat: implement sub-issue 42",
			"--body", "Implements milestone sub-issue #42.",
			"--push",
		)
		if err != nil {
			t.Fatalf("open_pr worker failed: %v\nstderr=%s\nstdout=%s", err, prErr, prOut)
		}
		var workerPRRes struct {
			Action              string `json:"action"`
			Mode                string `json:"mode"`
			Head                string `json:"head"`
			Base                string `json:"base"`
			Draft               bool   `json:"draft"`
			ClosingIssueNumbers []int  `json:"closingIssueNumbers"`
			URL                 string `json:"url"`
		}
		if err := json.Unmarshal([]byte(prOut), &workerPRRes); err != nil {
			t.Fatalf("unmarshal worker PR result: %v\n%s", err, prOut)
		}
		if workerPRRes.Action != "created" || workerPRRes.Mode != "worker" || workerPRRes.Base != "integration/main" || workerPRRes.Draft || len(workerPRRes.ClosingIssueNumbers) != 1 || workerPRRes.ClosingIssueNumbers[0] != 42 {
			t.Fatalf("unexpected worker PR result: %+v", workerPRRes)
		}

		// 6. Simulate merging worker PR into integration/main (--no-ff advances integration/main HEAD).
		runGit(t, intWTPath, "merge", "--no-ff", "--no-edit", "feat/sub-issue-42")
		runGit(t, intWTPath, "push", "origin", "integration/main")
		advancedIntHead := runGit(t, intWTPath, "rev-parse", "HEAD")
		if advancedIntHead == mainHead {
			t.Fatalf("expected integration/main HEAD to advance beyond main")
		}

		// Fail-closed: topology MUST reject unpruned merged worker worktree before cleanup!
		staleOut, _, err := runScript(t, primaryDir, baseEnv, verifyScript, "topology", "--repo-dir", primaryDir)
		if err == nil {
			t.Fatalf("expected workflow_verify.sh topology to reject unpruned merged worker, got ok:\n%s", staleOut)
		}
		if !strings.Contains(staleOut, "must be pruned immediately after merge into integration/main") {
			t.Fatalf("expected merged-worker prune violation in topology output, got:\n%s", staleOut)
		}

		// 7. Stage 7 cleanup safety refusals: NEVER remove main or integration/main.
		if _, _, err := runScript(t, primaryDir, baseEnv, cleanupScript, "--repo-dir", primaryDir, "--worktree", primaryDir); err == nil {
			t.Fatalf("expected cleanup script to refuse removing primary main worktree")
		}
		if _, _, err := runScript(t, primaryDir, baseEnv, cleanupScript, "--repo-dir", primaryDir, "--branch", "integration/main"); err == nil {
			t.Fatalf("expected cleanup script to refuse removing integration/main worktree")
		}

		// Construct #BasicWorkflowEnvelope JSON from the saved worker seed to exercise
		// post-cleanup `agy-admin guard workflow` verification inside cleanupScript.
		rawWorkerSeed, err := os.ReadFile(workerSeedFile)
		if err != nil {
			t.Fatalf("read worker seed file: %v", err)
		}
		var savedSeed map[string]any
		if err := json.Unmarshal(rawWorkerSeed, &savedSeed); err != nil {
			t.Fatalf("unmarshal saved worker seed: %v", err)
		}
		convObj := savedSeed["conversation"].(map[string]any)
		convID := convObj["conversationId"].(string)
		surface := convObj["surface"].(string)
		promptDigest := convObj["promptDigest"].(string)
		seedID := savedSeed["seedId"].(string)

		headlessResult := map[string]any{
			"conversation_id":  convID,
			"status":           "success",
			"response":         "completed sub-issue #42",
			"duration_seconds": 4.5,
			"num_turns":        2,
			"usage": map[string]any{
				"input_tokens":      100,
				"output_tokens":     50,
				"thinking_tokens":   10,
				"cache_read_tokens": 0,
				"total_tokens":      160,
			},
		}
		milestoneObj := map[string]any{"number": 1, "state": "OPEN", "title": "Basic Workflow"}
		workflowEnv := map[string]any{
			"conversation": map[string]any{
				"seedId":       seedID,
				"conversation": convObj,
				"execution": map[string]any{
					"conversationId": convID,
					"surface":        surface,
					"promptDigest":   promptDigest,
					"events":         []map[string]any{{"event": "result", "result": headlessResult}},
					"result":         headlessResult,
				},
				"headCommit": workerHead,
			},
			"planning": map[string]any{
				"milestone": map[string]any{"graphqlMilestone": milestoneObj},
				"parentIssue": map[string]any{
					"graphqlIssue": map[string]any{
						"id":     "I_parent_5",
						"number": 5,
						"state":  "OPEN",
						"title":  "Basic Workflow",
					},
					"milestone": milestoneObj,
				},
				"subIssues": []map[string]any{
					{
						"parentIssueNumber": 5,
						"graphqlIssue": map[string]any{
							"id":     "I_sub_42",
							"number": 42,
							"state":  "OPEN",
							"title":  "Sub-issue 42",
						},
						"milestone": milestoneObj,
					},
				},
				"activeSubIssueNumber": 42,
			},
			"worktree": map[string]any{
				"seed": savedSeed,
			},
			"pullRequest": map[string]any{
				"repository": "example-org/example-repo",
				"number":     101,
				"headBranch": "feat/sub-issue-42",
				"baseBranch": "integration/main",
				"headCommit": workerHead,
				"baseCommit": mainHead,
				"draft":      false,
				"state":      "MERGED",
				"graphqlPR": map[string]any{
					"number":           101,
					"title":            "feat: implement sub-issue 42",
					"state":            "MERGED",
					"headRefName":      "feat/sub-issue-42",
					"baseRefName":      "integration/main",
					"headRefOid":       workerHead,
					"baseRefOid":       mainHead,
					"isDraft":          false,
					"mergeable":        "MERGEABLE",
					"mergeStateStatus": "CLEAN",
				},
				"cliView": map[string]any{
					"number":      101,
					"title":       "feat: implement sub-issue 42",
					"state":       "MERGED",
					"headRefName": "feat/sub-issue-42",
					"baseRefName": "integration/main",
					"headRefOid":  workerHead,
					"baseRefOid":  mainHead,
					"isDraft":     false,
				},
				"closingIssueNumbers": []int{42},
			},
			"status": "merged",
			"stageSpans": []map[string]any{
				{
					"stage": "worktree",
					"span": map[string]any{
						"spanName": "agy.workflow.worktree",
						"attributes": map[string]any{
							"agy.surface":               surface,
							"agy.conversation.id":       convID,
							"agy.workflow.stage":        "worktree",
							"agy.worktree.seed_id":      seedID,
							"agy.worktree.role":         "feature",
							"agy.worktree.branch":       "feat/sub-issue-42",
							"agy.worktree.base_ref_name": "refs/heads/integration/main",
							"agy.worktree.base_commit":  mainHead,
							"agy.worktree.locked":       false,
						},
					},
				},
				{
					"stage": "cleanup",
					"span": map[string]any{
						"spanName": "agy.workflow.cleanup",
						"attributes": map[string]any{
							"agy.surface":                        surface,
							"agy.conversation.id":                convID,
							"agy.workflow.stage":                 "cleanup",
							"agy.workflow.pruned_worktree_count": 0,
						},
					},
				},
			},
		}
		workflowInputPath := filepath.Join(tmpDir, "workflow-envelope.json")
		rawEnv, err := json.MarshalIndent(workflowEnv, "", "  ")
		if err != nil {
			t.Fatalf("marshal workflow envelope: %v", err)
		}
		if err := os.WriteFile(workflowInputPath, rawEnv, 0o644); err != nil {
			t.Fatalf("write workflow envelope: %v", err)
		}

		// Simulate real GitHub post-PR-merge state: delete remote worker branch and prune
		// origin tracking refs BEFORE cleanup so `git -C $PRIMARY_DIR branch -d` cannot rely
		// on `@{upstream}` (regression test for bug where primary HEAD is `main`, not `integration/main`).
		runGit(t, primaryDir, "push", "origin", "--delete", "feat/sub-issue-42")
		runGit(t, primaryDir, "fetch", "--prune", "origin")

		// Execute immediate post-merge cleanup + guard topology + guard workflow.
		cleanOut, cleanErr, err := runScript(t, primaryDir, baseEnv, cleanupScript,
			"--repo-dir", primaryDir,
			"--all-merged",
			"--workflow-input", workflowInputPath,
		)
		if err != nil {
			t.Fatalf("cleanup_worktree --all-merged failed: %v\nstderr=%s\nstdout=%s", err, cleanErr, cleanOut)
		}
		var cleanRes struct {
			Action           string   `json:"action"`
			PrunedCount      int      `json:"prunedCount"`
			RemovedWorktrees []string `json:"removedWorktrees"`
			DeletedBranches  []string `json:"deletedBranches"`
			TopologyVerdict  struct {
				OK         bool     `json:"ok"`
				Violations []string `json:"violations"`
			} `json:"topologyVerdict"`
			WorkflowVerdict struct {
				OK         bool     `json:"ok"`
				Violations []string `json:"violations"`
			} `json:"workflowVerdict"`
		}
		if err := json.Unmarshal([]byte(cleanOut), &cleanRes); err != nil {
			t.Fatalf("unmarshal cleanup result: %v\n%s", err, cleanOut)
		}
		if cleanRes.Action != "cleaned" || cleanRes.PrunedCount != 1 || len(cleanRes.DeletedBranches) != 1 || cleanRes.DeletedBranches[0] != "feat/sub-issue-42" {
			t.Fatalf("unexpected cleanup result: %+v", cleanRes)
		}
		if !cleanRes.TopologyVerdict.OK || !cleanRes.WorkflowVerdict.OK {
			t.Fatalf("expected post-cleanup topology and workflow verdicts OK, got: %+v", cleanRes)
		}
		if _, statErr := os.Stat(workerWTPath); !os.IsNotExist(statErr) {
			t.Fatalf("expected removed worker worktree %s to be deleted from disk", workerWTPath)
		}

		// Regression test: `--sync` on an integration/main worktree that is ahead of `main`
		// (`headCommit != baseCommit`) must keep #SyntheticHeadSeed.treeSnapshot pinned to
		// `baseCommit` (without worker-only files) and separately validate live HEAD via `guard tree`.
		syncedSeedFile := filepath.Join(tmpDir, "integration-synced-seed.json")
		syncAdvOut, syncAdvErr, err := runScript(t, primaryDir, baseEnv, seedIntScript,
			"--repo-dir", primaryDir,
			"--sync",
			"--verify-topology",
			"--out-seed", syncedSeedFile,
		)
		if err != nil {
			t.Fatalf("seed_integration --sync (ahead of main) failed: %v\nstderr=%s\nstdout=%s", err, syncAdvErr, syncAdvOut)
		}
		var syncAdvRes struct {
			Action          string `json:"action"`
			BaseCommit      string `json:"baseCommit"`
			HeadCommit      string `json:"headCommit"`
			SeedVerdict     struct{ Admitted bool `json:"admitted"` } `json:"seedVerdict"`
			HeadTreeVerdict struct{ OK bool `json:"ok"` }             `json:"headTreeVerdict"`
			TopologyVerdict struct{ OK bool `json:"ok"` }             `json:"topologyVerdict"`
		}
		if err := json.Unmarshal([]byte(syncAdvOut), &syncAdvRes); err != nil {
			t.Fatalf("unmarshal syncAdvRes: %v\n%s", err, syncAdvOut)
		}
		if syncAdvRes.Action != "synced-noop" || syncAdvRes.BaseCommit != mainHead || syncAdvRes.HeadCommit != advancedIntHead || !syncAdvRes.SeedVerdict.Admitted || !syncAdvRes.HeadTreeVerdict.OK || !syncAdvRes.TopologyVerdict.OK {
			t.Fatalf("unexpected --sync (ahead of main) result: %+v", syncAdvRes)
		}
		syncedSeedBytes, err := os.ReadFile(syncedSeedFile)
		if err != nil {
			t.Fatalf("read syncedSeedFile: %v", err)
		}
		if strings.Contains(string(syncedSeedBytes), "scripts/sub42.sh") {
			t.Fatalf("expected baseCommit treeSnapshot in synced seed to exclude post-merge file scripts/sub42.sh")
		}

		// 8. Next worker seeded from ADVANCED integration/main HEAD (strictly != mainHead).
		w2Out, w2Err, err := runScript(t, primaryDir, baseEnv, createWorkerScript,
			"--repo-dir", primaryDir,
			"--branch", "test/sub-issue-43",
			"--sub-issue", "43",
			"--parent-issue", "5",
			"--verify-topology",
		)
		if err != nil {
			t.Fatalf("create second worker failed: %v\nstderr=%s\nstdout=%s", err, w2Err, w2Out)
		}
		var w2Res struct {
			Role         string `json:"role"`
			BaseCommit   string `json:"baseCommit"`
			WorktreePath string `json:"worktreePath"`
			SeedVerdict  struct{ Admitted bool `json:"admitted"` } `json:"seedVerdict"`
		}
		if err := json.Unmarshal([]byte(w2Out), &w2Res); err != nil {
			t.Fatalf("unmarshal second worker result: %v\n%s", err, w2Out)
		}
		if w2Res.Role != "test" || w2Res.BaseCommit != advancedIntHead || !w2Res.SeedVerdict.Admitted {
			t.Fatalf("expected test worker based on advanced integration/main HEAD (%s), got %+v", advancedIntHead, w2Res)
		}

		// Add an unmerged commit in worker 2 (never pushed to origin), verify cleanup rejects without --allow-unmerged.
		if err := os.WriteFile(filepath.Join(w2Res.WorktreePath, "scripts", "sub43.sh"), []byte("#!/usr/bin/env bash\necho 43\n"), 0o755); err != nil {
			t.Fatalf("write sub43.sh: %v", err)
		}
		runGit(t, w2Res.WorktreePath, "add", "scripts/sub43.sh")
		runGit(t, w2Res.WorktreePath, "commit", "-m", "test: unmerged work")

		// Verify `workflow_verify.sh tree` and `workflow_verify.sh seed` on a diverged worker worktree.
		if out, stderr, err := runScript(t, primaryDir, baseEnv, verifyScript,
			"tree",
			"--repo-dir", w2Res.WorktreePath,
		); err != nil {
			t.Fatalf("workflow_verify.sh tree failed on diverged worker: %v\nstderr=%s\nout=%s", err, stderr, out)
		}
		if out, stderr, err := runScript(t, primaryDir, baseEnv, verifyScript,
			"seed",
			"--repo-dir", primaryDir,
			"--role", "test",
			"--branch", "test/sub-issue-43",
			"--worktree-path", w2Res.WorktreePath,
		); err != nil {
			t.Fatalf("workflow_verify.sh seed failed on diverged worker: %v\nstderr=%s\nout=%s", err, stderr, out)
		}

		if _, _, err := runScript(t, primaryDir, baseEnv, cleanupScript,
			"--repo-dir", primaryDir,
			"--branch", "test/sub-issue-43",
		); err == nil {
			t.Fatalf("expected cleanup of unmerged worker without --allow-unmerged to fail closed")
		}

		// Regression test: `--reuse-branch` on an existing unattached worker branch with commits
		// (`headCommit != baseCommit`) must keep seed treeSnapshot honest to `baseCommit` and
		// validate the branch HEAD via `agy-admin guard tree`.
		if out, stderr, err := runScript(t, primaryDir, baseEnv, cleanupScript,
			"--repo-dir", primaryDir,
			"--branch", "test/sub-issue-43",
			"--allow-unmerged",
			"--keep-branch",
		); err != nil {
			t.Fatalf("cleanup --allow-unmerged --keep-branch failed: %v\nstderr=%s\nout=%s", err, stderr, out)
		}
		reusedSeedFile := filepath.Join(tmpDir, "reused-worker-seed.json")
		reuseOut, reuseErr, err := runScript(t, primaryDir, baseEnv, createWorkerScript,
			"--repo-dir", primaryDir,
			"--branch", "test/sub-issue-43",
			"--sub-issue", "43",
			"--parent-issue", "5",
			"--reuse-branch",
			"--verify-topology",
			"--out-seed", reusedSeedFile,
		)
		if err != nil {
			t.Fatalf("create_worker --reuse-branch failed: %v\nstderr=%s\nstdout=%s", err, reuseErr, reuseOut)
		}
		var reuseRes struct {
			BaseCommit      string `json:"baseCommit"`
			HeadCommit      string `json:"headCommit"`
			WorktreePath    string `json:"worktreePath"`
			SeedVerdict     struct{ Admitted bool `json:"admitted"` } `json:"seedVerdict"`
			HeadTreeVerdict struct{ OK bool `json:"ok"` }             `json:"headTreeVerdict"`
			TopologyVerdict struct{ OK bool `json:"ok"` }             `json:"topologyVerdict"`
		}
		if err := json.Unmarshal([]byte(reuseOut), &reuseRes); err != nil {
			t.Fatalf("unmarshal reuseRes: %v\n%s", err, reuseOut)
		}
		if reuseRes.BaseCommit != advancedIntHead || reuseRes.HeadCommit == advancedIntHead || !reuseRes.SeedVerdict.Admitted || !reuseRes.HeadTreeVerdict.OK || !reuseRes.TopologyVerdict.OK {
			t.Fatalf("unexpected --reuse-branch result: %+v", reuseRes)
		}
		reusedSeedBytes, err := os.ReadFile(reusedSeedFile)
		if err != nil {
			t.Fatalf("read reusedSeedFile: %v", err)
		}
		if strings.Contains(string(reusedSeedBytes), "scripts/sub43.sh") {
			t.Fatalf("expected baseCommit treeSnapshot in reused worker seed to exclude branch-only file scripts/sub43.sh")
		}

		// Regression test: local-only merged worker branch (NEVER pushed, zero upstream tracking ref)
		// merged into integration/main must be cleaned up cleanly without aborting `git branch -d`.
		runGit(t, intWTPath, "merge", "--no-ff", "--no-edit", "test/sub-issue-43")
		if out, stderr, err := runScript(t, primaryDir, baseEnv, cleanupScript,
			"--repo-dir", primaryDir,
			"--branch", "test/sub-issue-43",
		); err != nil {
			t.Fatalf("cleanup of local-only merged worker branch failed: %v\nstderr=%s\nout=%s", err, stderr, out)
		}

		// Regression test: `--reuse-branch` containing a disallowed root must fail closed via `guard tree`.
		badBranchWT := filepath.Join(tmpDir, "temp-bad-wt")
		runGit(t, primaryDir, "worktree", "add", "-b", "fix/bad-reused-root", badBranchWT, advancedIntHead)
		if err := os.MkdirAll(filepath.Join(badBranchWT, "scratch"), 0o755); err != nil {
			t.Fatalf("mkdir scratch: %v", err)
		}
		if err := os.WriteFile(filepath.Join(badBranchWT, "scratch", "bad.txt"), []byte("disallowed\n"), 0o644); err != nil {
			t.Fatalf("write scratch/bad.txt: %v", err)
		}
		runGit(t, badBranchWT, "add", "scratch/bad.txt")
		runGit(t, badBranchWT, "commit", "-m", "chore: disallowed root")
		runGit(t, primaryDir, "worktree", "remove", badBranchWT)
		if _, _, err := runScript(t, primaryDir, baseEnv, createWorkerScript,
			"--repo-dir", primaryDir,
			"--branch", "fix/bad-reused-root",
			"--sub-issue", "44",
			"--parent-issue", "5",
			"--reuse-branch",
		); err == nil {
			t.Fatalf("expected --reuse-branch with disallowed root to fail closed via guard tree")
		}
		// Clean up the rejected worktree/branch before continuing.
		badCreatedPath := filepath.Join(wtRoot, "example-repo", "fix-bad-reused-root")
		_ = exec.Command("git", "-C", primaryDir, "worktree", "remove", "--force", badCreatedPath).Run()
		_ = exec.Command("git", "-C", primaryDir, "branch", "-D", "fix/bad-reused-root").Run()
		_ = exec.Command("git", "-C", primaryDir, "worktree", "prune").Run()

		// 9. Stage 6 integration PR (integration/main -> main, Closes #5, default --draft).
		intPROut, intPRErr, err := runScript(t, intWTPath, baseEnv, openPRScript,
			"--repo-dir", intWTPath,
			"--parent-issue", "5",
			"--milestone", "1",
			"--title", "Basic Workflow (Parent #5)",
			"--body", "Integration PR representing milestone #1 parent issue.",
		)
		if err != nil {
			t.Fatalf("open_pr integration failed: %v\nstderr=%s\nstdout=%s", err, intPRErr, intPROut)
		}
		var intPRRes struct {
			Action              string `json:"action"`
			Mode                string `json:"mode"`
			Head                string `json:"head"`
			Base                string `json:"base"`
			Draft               bool   `json:"draft"`
			ClosingIssueNumbers []int  `json:"closingIssueNumbers"`
		}
		if err := json.Unmarshal([]byte(intPROut), &intPRRes); err != nil {
			t.Fatalf("unmarshal integration PR result: %v\n%s", err, intPROut)
		}
		if intPRRes.Action != "created" || intPRRes.Mode != "integration" || intPRRes.Head != "integration/main" || intPRRes.Base != "main" || !intPRRes.Draft || len(intPRRes.ClosingIssueNumbers) != 1 || intPRRes.ClosingIssueNumbers[0] != 5 {
			t.Fatalf("unexpected integration PR result: %+v", intPRRes)
		}

		// Verify fake gh received both worker and integration PR invocations with exact flags.
		ghLogRaw, err := os.ReadFile(fakeGHLog)
		if err != nil {
			t.Fatalf("read fake gh log: %v", err)
		}
		ghLog := string(ghLogRaw)
		if !strings.Contains(ghLog, `"--base"`) || !strings.Contains(ghLog, `"integration/main"`) || !strings.Contains(ghLog, `"Closes #42"`) || !strings.Contains(ghLog, `"Closes #5"`) || !strings.Contains(ghLog, `"--draft"`) {
			t.Fatalf("fake gh log missing expected contract arguments:\n%s", ghLog)
		}

		// Fail-closed: unlocking integration/main must block opening an integration PR.
		runGit(t, primaryDir, "worktree", "unlock", intWTPath)
		if _, _, err := runScript(t, intWTPath, baseEnv, openPRScript,
			"--repo-dir", intWTPath,
			"--parent-issue", "5",
			"--title", "Should fail unlocked",
			"--dry-run",
		); err == nil {
			t.Fatalf("expected integration PR from unlocked integration/main worktree to fail closed")
		}
		runGit(t, primaryDir, "worktree", "lock", "--reason", "re-lock after test", intWTPath)

		// Regression test: detached-HEAD worktrees must emit valid JSON in snapshot-topology
		// (without collapsing empty TSV branch fields) and gitignored build artifacts in primary
		// checkout must not falsely mark the primary checkout dirty in topology snapshots.
		if err := os.WriteFile(filepath.Join(primaryDir, ".gitignore"), []byte("bin/\n"), 0o644); err != nil {
			t.Fatalf("write .gitignore: %v", err)
		}
		runGit(t, primaryDir, "add", ".gitignore")
		runGit(t, primaryDir, "commit", "-m", "chore: add gitignore for bin/")
		if err := os.MkdirAll(filepath.Join(primaryDir, "bin"), 0o755); err != nil {
			t.Fatalf("mkdir bin: %v", err)
		}
		if err := os.WriteFile(filepath.Join(primaryDir, "bin", "ignored-artifact"), []byte("x\n"), 0o644); err != nil {
			t.Fatalf("write bin/ignored-artifact: %v", err)
		}

		detachedPath := filepath.Join(wtRoot, "example-repo", "detached-check")
		runGit(t, primaryDir, "worktree", "add", "--detach", detachedPath, mainHead)
		snapOut, snapErr, err := runScript(t, primaryDir, baseEnv, verifyScript, "snapshot-topology", "--repo-dir", primaryDir)
		if err != nil {
			t.Fatalf("snapshot-topology failed with detached worktree: %v\nstderr=%s\nstdout=%s", err, snapErr, snapOut)
		}
		var snap struct {
			Worktrees []struct {
				Path   string `json:"path"`
				Branch string `json:"branch"`
				Clean  bool   `json:"clean"`
			} `json:"worktrees"`
		}
		if err := json.Unmarshal([]byte(snapOut), &snap); err != nil {
			t.Fatalf("unmarshal snapshot-topology with detached worktree: %v\n%s", err, snapOut)
		}
		foundDetached := false
		foundCleanPrimary := false
		for _, w := range snap.Worktrees {
			if w.Path == detachedPath && w.Branch == "HEAD" {
				foundDetached = true
			}
			if w.Path == primaryDir && w.Clean {
				foundCleanPrimary = true
			}
		}
		if !foundDetached {
			t.Fatalf("expected detached worktree with branch HEAD in snapshot, got: %s", snapOut)
		}
		if !foundCleanPrimary {
			t.Fatalf("expected primary checkout with only ignored bin/ to report clean=true, got: %s", snapOut)
		}
		runGit(t, primaryDir, "worktree", "remove", detachedPath)
	})
}
