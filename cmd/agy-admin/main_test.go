package main

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func buildTestBinary(t *testing.T) string {
	t.Helper()
	bin := filepath.Join(t.TempDir(), "agy-admin")
	cmd := exec.Command("go", "build", "-o", bin, ".")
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
		if v["plugin"] != "agy-admin" || v["cueLanguage"] != "v0.18.1" {
			t.Fatalf("unexpected version output: %+v", v)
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
}
