package main

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func buildTestBinary(t *testing.T) string {
	t.Helper()
	bin := filepath.Join(t.TempDir(), "agy-admin")
	cmd := exec.Command("go", "build", "-tags=cuenotemplate", "-o", bin, ".")
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("go build cmd/agy-admin: %v\n%s", err, string(out))
	}
	return bin
}

func TestCLIVersionPolicyGuardAndHookScript(t *testing.T) {
	bin := buildTestBinary(t)
	repoRoot, err := filepath.Abs(filepath.Join("..", ".."))
	if err != nil {
		t.Fatalf("abs repoRoot: %v", err)
	}

	t.Run("version", func(t *testing.T) {
		out, err := exec.Command(bin, "version").Output()
		if err != nil {
			t.Fatalf("agy-admin version: %v", err)
		}
		var v map[string]any
		if err := json.Unmarshal(out, &v); err != nil {
			t.Fatalf("unmarshal version: %v", err)
		}
		if v["plugin"] != "agy-admin" || v["cueLanguage"] != "v0.19.0" {
			t.Fatalf("unexpected version output: %+v", v)
		}
		if modVer, _ := v["cueModuleVersion"].(string); !strings.HasPrefix(modVer, "v0.19.0") {
			t.Fatalf("unexpected cueModuleVersion: %+v", v)
		}
	})

	t.Run("policy_show_and_check_external_workspace", func(t *testing.T) {
		ws := t.TempDir()
		if err := os.MkdirAll(filepath.Join(ws, ".agents"), 0o755); err != nil {
			t.Fatalf("mkdir .agents: %v", err)
		}
		overlay := filepath.Join(ws, ".agents", "agy-admin.cue")
		if err := os.WriteFile(overlay, []byte("maxSwarmSteps: 120\ngdriveMode: \"readonly-only\"\n"), 0o644); err != nil {
			t.Fatalf("write overlay: %v", err)
		}

		checkOut, err := exec.Command(bin, "policy", "check", "--workspace", ws).Output()
		if err != nil {
			t.Fatalf("policy check failed: %v", err)
		}
		var checkRes map[string]any
		if err := json.Unmarshal(checkOut, &checkRes); err != nil || checkRes["ok"] != true {
			t.Fatalf("unexpected policy check output: %s", string(checkOut))
		}

		showOut, err := exec.Command(bin, "policy", "show", "--workspace", ws, "--no-cache").Output()
		if err != nil {
			t.Fatalf("policy show failed: %v", err)
		}
		var showRes struct {
			SourceKind string `json:"sourceKind"`
			Policy     struct {
				MaxSwarmSteps int    `json:"maxSwarmSteps"`
				GdriveMode    string `json:"gdriveMode"`
			} `json:"policy"`
		}
		if err := json.Unmarshal(showOut, &showRes); err != nil {
			t.Fatalf("unmarshal policy show: %v", err)
		}
		if showRes.SourceKind != "workspace-cue" || showRes.Policy.MaxSwarmSteps != 120 || showRes.Policy.GdriveMode != "readonly-only" {
			t.Fatalf("unexpected policy show result: %+v", showRes)
		}
	})

	t.Run("guard_span_enforces_redaction", func(t *testing.T) {
		okCmd := exec.Command(bin, "guard", "span")
		okCmd.Stdin = bytes.NewBufferString(`{"gen_ai.operation.name":"execute_tool","gen_ai.tool.name":"git_status"}`)
		if out, err := okCmd.CombinedOutput(); err != nil {
			t.Fatalf("expected clean span to pass, got err=%v out=%s", err, string(out))
		}

		leakCmd := exec.Command(bin, "guard", "span")
		leakCmd.Stdin = bytes.NewBufferString(`{"gen_ai.operation.name":"execute_tool","gen_ai.prompt":"secret"}`)
		if err := leakCmd.Run(); err == nil {
			t.Fatalf("expected leaky span to exit non-zero")
		}
	})

	t.Run("guard_tree_valid_and_rejected", func(t *testing.T) {
		const commit = "1111111111111111111111111111111111111111"
		validTree := map[string]any{
			"repo":      "https://github.com/example-org/example-repo.git",
			"ref":       "refs/heads/integration/main",
			"commitOID": commit,
			"entries": []map[string]any{
				{"path": "go.mod", "kind": "file", "mode": "100644"},
				{"path": "contracts/basic_workflow/main.cue", "kind": "file", "mode": "100644"},
			},
			"untracked":    []string{},
			"ignoredDirty": []string{},
		}
		rawValid, _ := json.Marshal(validTree)
		okCmd := exec.Command(bin, "guard", "tree")
		okCmd.Stdin = bytes.NewReader(rawValid)
		out, err := okCmd.CombinedOutput()
		if err != nil {
			t.Fatalf("expected valid tree to pass, got err=%v out=%s", err, string(out))
		}
		var verdict struct {
			OK         bool     `json:"ok"`
			Violations []string `json:"violations"`
		}
		if err := json.Unmarshal(out, &verdict); err != nil || !verdict.OK || len(verdict.Violations) != 0 {
			t.Fatalf("unexpected valid tree verdict: %s", string(out))
		}

		badTree := map[string]any{
			"repo":      "https://github.com/example-org/example-repo.git",
			"ref":       "refs/heads/feat/bad-tree",
			"commitOID": commit,
			"entries": []map[string]any{
				{"path": "scratch/disallowed.txt", "kind": "file", "mode": "100644"},
			},
			"untracked":    []string{},
			"ignoredDirty": []string{},
		}
		rawBad, _ := json.Marshal(badTree)
		badCmd := exec.Command(bin, "guard", "tree")
		badCmd.Stdin = bytes.NewReader(rawBad)
		badOut, err := badCmd.Output()
		if err == nil {
			t.Fatalf("expected disallowed root tree to exit non-zero")
		}
		var badVerdict struct {
			OK         bool     `json:"ok"`
			Violations []string `json:"violations"`
		}
		if err := json.Unmarshal(badOut, &badVerdict); err != nil || badVerdict.OK || len(badVerdict.Violations) == 0 {
			t.Fatalf("expected structured rejection verdict on stdout, got: %s", string(badOut))
		}
	})

	t.Run("guard_topology_valid_and_rejected", func(t *testing.T) {
		const commit = "1111111111111111111111111111111111111111"
		validTopo := map[string]any{
			"repository":        "https://github.com/example-org/example-repo.git",
			"integrationBranch": "integration/main",
			"worktrees": []map[string]any{
				{
					"path":       "/srv/repos/example-repo",
					"role":       "main",
					"branch":     "main",
					"headCommit": commit,
					"locked":     false,
					"clean":      true,
				},
				{
					"path":       "/home/dev/src/worktrees/example-repo/integration-main",
					"role":       "integration",
					"branch":     "integration/main",
					"headCommit": commit,
					"locked":     true,
					"clean":      true,
				},
			},
		}
		rawValid, _ := json.Marshal(validTopo)
		okCmd := exec.Command(bin, "guard", "topology")
		okCmd.Stdin = bytes.NewReader(rawValid)
		out, err := okCmd.CombinedOutput()
		if err != nil {
			t.Fatalf("expected valid topology to pass, got err=%v out=%s", err, string(out))
		}
		var verdict struct {
			OK         bool     `json:"ok"`
			Violations []string `json:"violations"`
		}
		if err := json.Unmarshal(out, &verdict); err != nil || !verdict.OK || len(verdict.Violations) != 0 {
			t.Fatalf("unexpected valid topology verdict: %s", string(out))
		}

		badTopo := map[string]any{
			"repository":        "https://github.com/example-org/example-repo.git",
			"integrationBranch": "integration/main",
			"worktrees": []map[string]any{
				{
					"path":       "/srv/repos/example-repo",
					"role":       "main",
					"branch":     "main",
					"headCommit": commit,
					"locked":     false,
					"clean":      true,
				},
				{
					"path":       "/home/dev/src/worktrees/example-repo/integration-main",
					"role":       "integration",
					"branch":     "integration/main",
					"headCommit": commit,
					"locked":     true,
					"clean":      true,
				},
				{
					"path":                  "/home/dev/src/worktrees/example-repo/feat-merged",
					"role":                  "feature",
					"branch":                "feat/merged",
					"headCommit":            commit,
					"locked":                false,
					"clean":                 true,
					"mergedIntoIntegration": true,
				},
			},
		}
		rawBad, _ := json.Marshal(badTopo)
		badCmd := exec.Command(bin, "guard", "topology")
		badCmd.Stdin = bytes.NewReader(rawBad)
		badOut, err := badCmd.Output()
		if err == nil {
			t.Fatalf("expected unpruned merged worker topology to exit non-zero")
		}
		var badVerdict struct {
			OK         bool     `json:"ok"`
			Violations []string `json:"violations"`
		}
		if err := json.Unmarshal(badOut, &badVerdict); err != nil || badVerdict.OK || len(badVerdict.Violations) == 0 {
			t.Fatalf("expected structured rejection verdict on stdout, got: %s", string(badOut))
		}
	})

	t.Run("guard_workflow_valid_and_missing_milestone_rejected", func(t *testing.T) {
		const (
			digest     = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
			baseCommit = "1111111111111111111111111111111111111111"
			headCommit = "2222222222222222222222222222222222222222"
		)
		result := map[string]any{
			"conversation_id":  "conv-cli-001",
			"status":           "success",
			"response":         "ok",
			"duration_seconds": 1.0,
			"num_turns":        1,
			"usage": map[string]any{
				"input_tokens":      10,
				"output_tokens":     5,
				"thinking_tokens":   0,
				"cache_read_tokens": 0,
				"total_tokens":      15,
			},
		}
		milestone := map[string]any{"number": 1, "state": "OPEN", "title": "Milestone 1"}
		makeEnv := func(includeParentMilestone bool) map[string]any {
			parent := map[string]any{
				"graphqlIssue": map[string]any{
					"id":     "I_cli_001",
					"number": 12,
					"state":  "OPEN",
					"title":  "CLI workflow test",
				},
			}
			if includeParentMilestone {
				parent["milestone"] = milestone
			}
			return map[string]any{
				"conversation": map[string]any{
					"seedId": "seed-cli-012",
					"conversation": map[string]any{
						"conversationId": "conv-cli-001",
						"surface":        "cli",
						"promptDigest":   digest,
					},
					"execution": map[string]any{
						"conversationId": "conv-cli-001",
						"surface":        "cli",
						"promptDigest":   digest,
						"events":         []map[string]any{{"event": "result", "result": result}},
						"result":         result,
					},
					"headCommit": headCommit,
				},
				"planning": map[string]any{
					"milestone":   map[string]any{"graphqlMilestone": milestone},
					"parentIssue": parent,
					"subIssues": []map[string]any{
						{
							"parentIssueNumber": 12,
							"graphqlIssue": map[string]any{
								"id":     "I_cli_002",
								"number": 13,
								"state":  "OPEN",
								"title":  "CLI workflow sub-issue",
							},
							"milestone": milestone,
						},
					},
					"activeSubIssueNumber": 13,
				},
				"worktree": map[string]any{
					"seed": map[string]any{
						"seedId": "seed-cli-012",
						"conversation": map[string]any{
							"conversationId": "conv-cli-001",
							"surface":        "cli",
							"promptDigest":   digest,
						},
						"repository":   "https://github.com/example-org/example-repo.git",
						"baseRef":      "refs/heads/integration/main",
						"baseCommit":   baseCommit,
						"targetRole":   "feature",
						"targetBranch": "feat/cli-workflow",
						"worktreePath": "/home/dev/src/worktrees/example-repo/feat-cli-workflow",
						"locked":       false,
						"storage":      "memory",
						"treeSnapshot": map[string]any{
							"repo":      "https://github.com/example-org/example-repo.git",
							"ref":       "refs/heads/integration/main",
							"commitOID": baseCommit,
							"entries":   []map[string]any{{"path": "contracts/basic_workflow/main.cue", "kind": "file"}},
						},
					},
				},
				"pullRequest": map[string]any{
					"repository": "example-org/example-repo",
					"number":     120,
					"headBranch": "feat/cli-workflow",
					"baseBranch": "integration/main",
					"headCommit": headCommit,
					"baseCommit": baseCommit,
					"draft":      false,
					"state":      "OPEN",
					"graphqlPR": map[string]any{
						"number":           120,
						"title":            "feat: cli workflow",
						"state":            "OPEN",
						"headRefName":      "feat/cli-workflow",
						"baseRefName":      "integration/main",
						"headRefOid":       headCommit,
						"baseRefOid":       baseCommit,
						"isDraft":          false,
						"mergeable":        "MERGEABLE",
						"mergeStateStatus": "CLEAN",
					},
					"cliView": map[string]any{
						"number":      120,
						"title":       "feat: cli workflow",
						"state":       "OPEN",
						"headRefName": "feat/cli-workflow",
						"baseRefName": "integration/main",
						"headRefOid":  headCommit,
						"baseRefOid":  baseCommit,
						"isDraft":     false,
					},
					"closingIssueNumbers": []int{13},
				},
				"status": "in_review",
			}
		}

		rawOK, _ := json.Marshal(makeEnv(true))
		okCmd := exec.Command(bin, "guard", "workflow")
		okCmd.Stdin = bytes.NewReader(rawOK)
		if out, err := okCmd.CombinedOutput(); err != nil {
			t.Fatalf("expected valid workflow to pass, got err=%v out=%s", err, string(out))
		}

		rawBad, _ := json.Marshal(makeEnv(false))
		badCmd := exec.Command(bin, "guard", "workflow")
		badCmd.Stdin = bytes.NewReader(rawBad)
		if err := badCmd.Run(); err == nil {
			t.Fatalf("expected workflow without parent milestone to exit non-zero")
		}

		legacyCmd := exec.Command(bin, "guard", "implementation")
		legacyCmd.Stdin = bytes.NewReader(rawOK)
		if err := legacyCmd.Run(); err == nil {
			t.Fatalf("expected legacy `guard implementation` subcommand to exit non-zero")
		}
	})

	t.Run("hook_launcher_script_pre_command_fail_closed", func(t *testing.T) {
		ws := t.TempDir()
		if err := os.MkdirAll(filepath.Join(ws, ".agents"), 0o755); err != nil {
			t.Fatalf("mkdir .agents: %v", err)
		}
		if err := os.WriteFile(filepath.Join(ws, ".agents", "agy-admin.json"), []byte(`{"gdriveMode":"readonly-only"}`), 0o644); err != nil {
			t.Fatalf("write json overlay: %v", err)
		}

		payload, _ := json.Marshal(map[string]any{
			"cwd":                   ws,
			"conversationId":        "conv-script-01",
			"artifactDirectoryPath": t.TempDir(),
			"toolCall": map[string]any{
				"name": "run_command",
				"args": map[string]any{"CommandLine": "gdrive mutate upload /tmp/secret.pdf"},
			},
		})

		hookScript := filepath.Join(repoRoot, "scripts", "agy-admin-hook.sh")
		cmd := exec.Command(hookScript, "pre-command")
		cmd.Dir = repoRoot
		cmd.Env = append(os.Environ(), "AGY_ADMIN_BIN="+bin, "PLUGIN_ROOT="+repoRoot, "PLUGIN_DATA="+t.TempDir())
		cmd.Stdin = bytes.NewReader(payload)
		out, err := cmd.Output()
		if err != nil {
			t.Fatalf("hook script exited non-zero: %v", err)
		}
		var resp map[string]any
		if err := json.Unmarshal(out, &resp); err != nil {
			t.Fatalf("unmarshal hook script stdout %q: %v", string(out), err)
		}
		if resp["decision"] != "deny" {
			t.Fatalf("expected deny from hook script, got %+v", resp)
		}
	})

	t.Run("bootstrap_doctor_and_mcp_router_cli", func(t *testing.T) {
		dir := t.TempDir()
		envPath := filepath.Join(dir, "bootstrap.env")
		envContent := strings.Join([]string{
			"CUE_VERSION=v0.19.0-0.dev.0.20261225232148-95018159ac01",
			"WEAVER_VERSION=v0.30.0",
			"UV_PYTHON_PREFERENCE=only-system",
			"XONSH_NO_FG_TAKEOVER=1",
			"BRAIN_PUSH_BIN=/usr/bin/true",
			"KERNEL_CONTRACTS_DIR=" + dir,
			"LEDGER_STAGE_ROOT=" + filepath.Join(dir, "stage"),
		}, "\n") + "\n"
		if err := os.WriteFile(envPath, []byte(envContent), 0o600); err != nil {
			t.Fatalf("write bootstrap.env: %v", err)
		}
		jfPath := filepath.Join(dir, "justfile")
		jfContent := `set dotenv-load := true
set dotenv-required := true
set dotenv-path := "bootstrap.env"

[group("readonly")]
[script("uv", "run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc")]
ping-ro:
    print('{"ok": true}')
`
		if err := os.WriteFile(jfPath, []byte(jfContent), 0o644); err != nil {
			t.Fatalf("write justfile: %v", err)
		}

		bootCmd := exec.Command(bin, "bootstrap", "--check-first", "--env-file", envPath)
		bootOut, err := bootCmd.Output()
		if len(bootOut) == 0 {
			t.Fatalf("expected JSON output from bootstrap --check-first (err=%v)", err)
		}
		var bootRes struct {
			EnvValid bool `json:"envValid"`
		}
		if uErr := json.Unmarshal(bootOut, &bootRes); uErr != nil || !bootRes.EnvValid {
			t.Fatalf("unexpected bootstrap output (err=%v): %s", err, string(bootOut))
		}

		docCmd := exec.Command(bin, "doctor", "--surface=auto", "--json", "--workspace", dir, "--env-file", envPath, "--justfile", jfPath)
		docOut, err := docCmd.Output()
		if len(docOut) == 0 {
			t.Fatalf("expected JSON output from doctor (err=%v)", err)
		}
		var docRes struct {
			Surface   string `json:"surface"`
			Justfiles []struct {
				OK bool `json:"ok"`
			} `json:"justfiles"`
		}
		if uErr := json.Unmarshal(docOut, &docRes); uErr != nil || len(docRes.Justfiles) != 1 || !docRes.Justfiles[0].OK {
			t.Fatalf("unexpected doctor output (err=%v): %s", err, string(docOut))
		}

		// Require --just-router flag fail-closed.
		if err := exec.Command(bin, "mcp", "serve", "--justfile", jfPath).Run(); err == nil {
			t.Fatalf("expected mcp serve without --just-router to fail closed")
		}

		mcpCmd := exec.Command(bin, "mcp", "serve", "--just-router", "--justfile", "demo:"+jfPath, "--dotenv-path", envPath)
		mcpCmd.Stdin = strings.NewReader(
			`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}` + "\n" +
				`{"jsonrpc":"2.0","id":2,"method":"tools/list"}` + "\n",
		)
		mcpOut, err := mcpCmd.Output()
		if err != nil {
			t.Fatalf("mcp serve --just-router failed: %v\n%s", err, string(mcpOut))
		}
		if !strings.Contains(string(mcpOut), `"demo_ping-ro"`) {
			t.Fatalf("expected demo_ping-ro tool in MCP output, got: %s", string(mcpOut))
		}
	})
}
