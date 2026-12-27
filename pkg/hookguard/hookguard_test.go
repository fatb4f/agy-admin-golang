package hookguard_test

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"cuelang.org/go/cue"
	agyadmin "github.com/agy-admin/agy-admin-go"
	"github.com/agy-admin/agy-admin-go/pkg/guard"
	"github.com/agy-admin/agy-admin-go/pkg/hookguard"
)

func setupRepoDir(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(dir, ".git"), 0o755); err != nil {
		t.Fatalf("mkdir .git: %v", err)
	}
	return dir
}

func writeFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", path, err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
}

func TestResolvePolicyDefaultsAndCaching(t *testing.T) {
	repo := setupRepoDir(t)
	cacheDir := t.TempDir()

	first, err := hookguard.ResolvePolicy(agyadmin.ContractFS, hookguard.ResolveOptions{
		Cwd:        repo,
		CacheDir:   cacheDir,
		DisableEnv: true,
	})
	if err != nil {
		t.Fatalf("ResolvePolicy first: %v", err)
	}
	if first.SourceKind != hookguard.SourceKindDefault {
		t.Fatalf("SourceKind=%q, want %q", first.SourceKind, hookguard.SourceKindDefault)
	}
	if first.CacheHit {
		t.Fatalf("expected first call CacheHit=false")
	}
	if first.Policy.MaxSwarmSteps != 80 || first.Policy.MaxSubagents != 3 || first.Policy.GdriveMode != "unrestricted" {
		t.Fatalf("unexpected default policy: %+v", first.Policy)
	}

	second, err := hookguard.ResolvePolicy(agyadmin.ContractFS, hookguard.ResolveOptions{
		Cwd:        repo,
		CacheDir:   cacheDir,
		DisableEnv: true,
	})
	if err != nil {
		t.Fatalf("ResolvePolicy second: %v", err)
	}
	if !second.CacheHit {
		t.Fatalf("expected second call CacheHit=true")
	}
	if second.Policy.MaxSwarmSteps != first.Policy.MaxSwarmSteps {
		t.Fatalf("cached policy mismatch: %+v vs %+v", second.Policy, first.Policy)
	}
}

func TestResolvePolicyWorkspaceCUEAndPrecedence(t *testing.T) {
	repo := setupRepoDir(t)
	subDir := filepath.Join(repo, "pkg", "nested")
	if err := os.MkdirAll(subDir, 0o755); err != nil {
		t.Fatalf("mkdir subdir: %v", err)
	}

	// Write legacy .admin/contracts/agy/swarm/profile.cue first (ivac-compatible)
	profilePath := filepath.Join(repo, ".admin", "contracts", "agy", "swarm", "profile.cue")
	writeFile(t, profilePath, `@experiment(functions, openlists, try, shortcircuit)

package swarm

import "list"

#SwarmProfile: close({
	guardPolicy!: close({
		blockedModels!:      #["claude-opus", "claude-sonnet"]
		blockedRoles!:       #["monitor", "poller", "watcher"]
		maxTurnInvocations!: int & >=1 & <=200
		maxSwarmSteps!:      int & >=1 & <=500
		maxSubagents!:       int & >=1 & <=3
		maxReadLines!:       int & >=50 & <=800
		largeFileBytes!:     int & >=4096 & <=1048576
		gdriveMode!:         "readonly-only"
		timeout!:            int & >=3 & <=60
	})
})

profile: #SwarmProfile & {
	guardPolicy: {
		blockedModels:      #["claude-opus", "claude-sonnet"]
		blockedRoles:       #["monitor", "poller", "watcher"]
		maxTurnInvocations: 25
		maxSwarmSteps:      95
		maxSubagents:       3
		maxReadLines:       300
		largeFileBytes:     32768
		gdriveMode:         "readonly-only"
		timeout:            5
	}
}
_check: list.Contains(profile.guardPolicy.blockedRoles, "monitor") & true
`)

	cacheDir := t.TempDir()
	fromProfile, err := hookguard.ResolvePolicy(agyadmin.ContractFS, hookguard.ResolveOptions{
		Cwd:        subDir,
		CacheDir:   cacheDir,
		DisableEnv: true,
	})
	if err != nil {
		t.Fatalf("ResolvePolicy from profile.cue: %v", err)
	}
	if fromProfile.SourceKind != hookguard.SourceKindAdminSwarmProfile {
		t.Fatalf("SourceKind=%q, want %q", fromProfile.SourceKind, hookguard.SourceKindAdminSwarmProfile)
	}
	if fromProfile.Policy.MaxSwarmSteps != 95 || fromProfile.Policy.GdriveMode != "readonly-only" {
		t.Fatalf("unexpected profile policy: %+v", fromProfile.Policy)
	}

	// .agents/agy-admin.json overrides .admin/.../profile.cue
	jsonPath := filepath.Join(repo, ".agents", "agy-admin.json")
	writeFile(t, jsonPath, `{"maxSwarmSteps": 110, "gdriveMode": "readonly-only"}`)

	fromJSON, err := hookguard.ResolvePolicy(agyadmin.ContractFS, hookguard.ResolveOptions{
		Cwd:        subDir,
		CacheDir:   cacheDir,
		DisableEnv: true,
	})
	if err != nil {
		t.Fatalf("ResolvePolicy from json: %v", err)
	}
	if fromJSON.SourceKind != hookguard.SourceKindWorkspaceJSON {
		t.Fatalf("SourceKind=%q, want %q", fromJSON.SourceKind, hookguard.SourceKindWorkspaceJSON)
	}
	if fromJSON.Policy.MaxSwarmSteps != 110 || fromJSON.Policy.MaxSubagents != 3 {
		t.Fatalf("unexpected json policy: %+v", fromJSON.Policy)
	}

	// .agents/agy-admin.cue has highest precedence
	cuePath := filepath.Join(repo, ".agents", "agy-admin.cue")
	writeFile(t, cuePath, `
_stepBudget: 150
maxSwarmSteps: _stepBudget
gdriveMode: "readonly-only"
blockedCommands: [
	{
		id: "no-force-push"
		pattern: "git\\s+push\\b.*--force"
		decision: "deny"
		reason: "Force push forbidden"
	},
]
`)

	fromCUE, err := hookguard.ResolvePolicy(agyadmin.ContractFS, hookguard.ResolveOptions{
		Cwd:        subDir,
		CacheDir:   cacheDir,
		DisableEnv: true,
	})
	if err != nil {
		t.Fatalf("ResolvePolicy from cue: %v", err)
	}
	if fromCUE.SourceKind != hookguard.SourceKindWorkspaceCUE {
		t.Fatalf("SourceKind=%q, want %q", fromCUE.SourceKind, hookguard.SourceKindWorkspaceCUE)
	}
	if fromCUE.Policy.MaxSwarmSteps != 150 || fromCUE.Policy.GdriveMode != "readonly-only" || len(fromCUE.Policy.BlockedCommands) != 1 {
		t.Fatalf("unexpected cue policy: %+v", fromCUE.Policy)
	}
}

func TestResolvePolicyAdminProfileWithoutGuardPolicyFallsBackToDefaults(t *testing.T) {
	repo := setupRepoDir(t)
	profilePath := filepath.Join(repo, ".admin", "contracts", "agy", "swarm", "profile.cue")
	writeFile(t, profilePath, `package swarm
#SwarmProfile: {
	apiVersion: "agy.swarm/v1"
	repository: "pinnacle-desktop"
}
profile: #SwarmProfile
`)
	res, err := hookguard.ResolvePolicy(agyadmin.ContractFS, hookguard.ResolveOptions{
		Cwd:          repo,
		DisableCache: true,
		DisableEnv:   true,
	})
	if err != nil {
		t.Fatalf("expected profile.cue without guardPolicy to inherit defaults, got error: %v", err)
	}
	if res.SourceKind != hookguard.SourceKindAdminSwarmProfile {
		t.Fatalf("SourceKind=%q, want %q", res.SourceKind, hookguard.SourceKindAdminSwarmProfile)
	}
	if res.Policy.MaxSwarmSteps != 80 || res.Policy.MaxSubagents != 3 || res.Policy.GdriveMode != "unrestricted" {
		t.Fatalf("unexpected fallback policy: %+v", res.Policy)
	}
}

func TestResolvePolicyRejectsInvalidOverlaysFailClosed(t *testing.T) {
	cases := []struct {
		name    string
		relPath string
		content string
	}{
		{
			name:    "unknown_cue_key",
			relPath: ".agents/agy-admin.cue",
			content: `maxSwarmStep: 120`,
		},
		{
			name:    "out_of_range_steps",
			relPath: ".agents/agy-admin.cue",
			content: `maxSwarmSteps: 9999`,
		},
		{
			name:    "invalid_gdrive_mode",
			relPath: ".agents/agy-admin.json",
			content: `{"gdriveMode": "write-all"}`,
		},
		{
			name:    "invalid_command_regex",
			relPath: ".agents/agy-admin.json",
			content: `{"blockedCommands":[{"id":"bad-re","pattern":"[unclosed","decision":"deny","reason":"bad"}]}`,
		},
		{
			name:    "malformed_json",
			relPath: ".agents/agy-admin.json",
			content: `{broken`,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			repo := setupRepoDir(t)
			writeFile(t, filepath.Join(repo, tc.relPath), tc.content)
			if _, err := hookguard.ResolvePolicy(agyadmin.ContractFS, hookguard.ResolveOptions{
				Cwd:          repo,
				DisableCache: true,
				DisableEnv:   true,
			}); err == nil {
				t.Fatalf("expected error for %s, got nil", tc.name)
			}
		})
	}
}

func TestIsGdriveMutateCommand(t *testing.T) {
	shouldBlock := []string{
		`gdrive mutate upload /tmp/a.txt`,
		`AGY_ACCOUNT=me@example.com gdrive mutate trash FILE_ID`,
		`gdrive --json mutate share FILE_ID --type anyone`,
		`/home/user/.gemini/config/plugins/gdrive/skills/gdrive/scripts/gdrive mutate mkdir "Foo"`,
		`gdrive.cmd mutate empty-trash --confirm`,
		`ls -la && gdrive mutate rename ID "New"`,
		`env FOO=1 gdrive mutate cp ID "Copy"`,
		`timeout 10 gdrive mutate delete ID`,
		`bash -c 'gdrive mutate upload /tmp/x'`,
		`sh -lc "gdrive --account=a@b.com mutate mv A B"`,
		`echo $(gdrive mutate trash ID)`,
		"echo `gdrive mutate untrash ID`",
		`eval "gdrive mutate add-comment ID hi"`,
	}
	for _, cmd := range shouldBlock {
		if !hookguard.IsGdriveMutateCommand(cmd) {
			t.Errorf("expected IsGdriveMutateCommand(%q) = true, got false", cmd)
		}
	}

	shouldAllow := []string{
		`gdrive readonly ls`,
		`gdrive readonly download FILE_ID --out /tmp/a.pdf`,
		`gdrive --version`,
		`AGY_ACCOUNT=me@example.com gdrive --json readonly search --name-contains "mutate"`,
		`git commit -m "add PreToolUse gdrive mutate block"`,
		`rg "gdrive mutate" pkg/`,
		`echo "do not run gdrive mutate"`,
		`cat notes.txt | grep mutate`,
	}
	for _, cmd := range shouldAllow {
		if hookguard.IsGdriveMutateCommand(cmd) {
			t.Errorf("expected IsGdriveMutateCommand(%q) = false, got true", cmd)
		}
	}
}

func TestHookHandlersEndToEndAndOutputSchemaParity(t *testing.T) {
	repo := setupRepoDir(t)
	artifactDir := t.TempDir()
	cacheDir := t.TempDir()
	t.Setenv("AGY_ADMIN_CACHE_DIR", cacheDir)
	t.Setenv("AGY_ADMIN_STATE_DIR", filepath.Join(artifactDir, "state"))

	writeFile(t, filepath.Join(repo, ".agents", "agy-admin.cue"), `
maxTurnInvocations: 4
maxSwarmSteps: 3
maxSubagents: 2
maxReadLines: 120
largeFileBytes: 4096
gdriveMode: "readonly-only"
blockedCommands: [
	{
		id: "no-force-push"
		pattern: "git\\s+push\\b.*--force"
		decision: "deny"
		reason: "Force push is forbidden."
	},
	{
		id: "ask-deploy"
		pattern: "\\bdeploy-prod\\b"
		decision: "ask"
		reason: "Confirm production deploy."
	},
]
`)

	// Load CUE output schemas to verify every Dispatch response strictly matches Antigravity protojson contracts.
	g, err := guard.LoadEmbeddedContracts(agyadmin.ContractFS, "./contracts/agy")
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts: %v", err)
	}
	agyPkg, _ := g.Package("agy")
	ctx := g.Context()

	validateOutput := func(t *testing.T, schemaName string, raw []byte) map[string]any {
		t.Helper()
		schema := agyPkg.LookupPath(cue.ParsePath(schemaName))
		val := ctx.CompileBytes(raw)
		if err := schema.Unify(val).Validate(cue.Concrete(true)); err != nil {
			t.Fatalf("output %s failed %s validation: %v", string(raw), schemaName, err)
		}
		var out map[string]any
		if err := json.Unmarshal(raw, &out); err != nil {
			t.Fatalf("unmarshal output: %v", err)
		}
		return out
	}

	dispatchJSON := func(t *testing.T, mode string, payload map[string]any) []byte {
		t.Helper()
		payload["cwd"] = repo
		payload["artifactDirectoryPath"] = artifactDir
		if _, ok := payload["conversationId"]; !ok {
			payload["conversationId"] = "conv-e2e-01"
		}
		raw, err := json.Marshal(payload)
		if err != nil {
			t.Fatalf("marshal payload: %v", err)
		}
		return hookguard.Dispatch(agyadmin.ContractFS, mode, raw)
	}

	t.Run("pre_command_blocks_gdrive_mutate_and_custom_rules", func(t *testing.T) {
		raw := dispatchJSON(t, "pre-command", map[string]any{
			"toolCall": map[string]any{
				"name": "run_command",
				"args": map[string]any{"CommandLine": "gdrive mutate trash ABC"},
			},
		})
		out := validateOutput(t, "#PreToolUseOutput", raw)
		if out["decision"] != "deny" {
			t.Fatalf("expected deny for gdrive mutate, got %+v", out)
		}

		rawReadonly := dispatchJSON(t, "pre-command", map[string]any{
			"toolCall": map[string]any{
				"name": "run_command",
				"args": map[string]any{"CommandLine": "gdrive readonly ls"},
			},
		})
		outRO := validateOutput(t, "#PreToolUseOutput", rawReadonly)
		if outRO["decision"] != "allow" {
			t.Fatalf("expected allow for gdrive readonly, got %+v", outRO)
		}

		rawForce := dispatchJSON(t, "pre-command", map[string]any{
			"toolCall": map[string]any{
				"name": "run_command",
				"args": map[string]any{"CommandLine": "git push origin main --force"},
			},
		})
		outForce := validateOutput(t, "#PreToolUseOutput", rawForce)
		if outForce["decision"] != "deny" {
			t.Fatalf("expected deny for force push, got %+v", outForce)
		}

		rawAsk := dispatchJSON(t, "pre-command", map[string]any{
			"toolCall": map[string]any{
				"name": "run_command",
				"args": map[string]any{"CommandLine": "./scripts/deploy-prod.sh"},
			},
		})
		outAsk := validateOutput(t, "#PreToolUseOutput", rawAsk)
		if outAsk["decision"] != "ask" {
			t.Fatalf("expected ask for deploy-prod, got %+v", outAsk)
		}
	})

	t.Run("pre_subagent_caps_fanout_and_blocks_roles_models", func(t *testing.T) {
		// Strip MCP tools on define_subagent
		rawDef := dispatchJSON(t, "pre-subagent", map[string]any{
			"conversationId": "conv-sub-1",
			"toolCall": map[string]any{
				"name": "define_subagent",
				"args": map[string]any{"Name": "helper", "EnableMCPTools": true},
			},
		})
		outDef := validateOutput(t, "#PreToolUseOutput", rawDef)
		ov, _ := outDef["overwrite"].(map[string]any)
		if outDef["decision"] != "allow" || ov["EnableMCPTools"] != false {
			t.Fatalf("expected EnableMCPTools overwrite=false, got %+v", outDef)
		}

		// Block monitor role
		rawMon := dispatchJSON(t, "pre-subagent", map[string]any{
			"conversationId": "conv-sub-1",
			"toolCall": map[string]any{
				"name": "invoke_subagent",
				"args": map[string]any{"Role": "Swarm Monitor", "Model": "inherit"},
			},
		})
		if out := validateOutput(t, "#PreToolUseOutput", rawMon); out["decision"] != "deny" {
			t.Fatalf("expected blocked monitor role deny, got %+v", out)
		}

		// Block claude-opus model
		rawOpus := dispatchJSON(t, "pre-subagent", map[string]any{
			"conversationId": "conv-sub-1",
			"toolCall": map[string]any{
				"name": "swarm",
				"args": map[string]any{"action": "add", "name": "worker-a", "model": "Claude Opus 4"},
			},
		})
		if out := validateOutput(t, "#PreToolUseOutput", rawOpus); out["decision"] != "deny" {
			t.Fatalf("expected blocked opus model deny, got %+v", out)
		}

		// Allow 2 workers (cap is 2), deny 3rd
		for i := 0; i < 2; i++ {
			rawOK := dispatchJSON(t, "pre-subagent", map[string]any{
				"conversationId": "conv-sub-1",
				"toolCall": map[string]any{
					"name": "invoke_subagent",
					"args": map[string]any{"Role": "Verifier", "Model": "inherit"},
				},
			})
			if out := validateOutput(t, "#PreToolUseOutput", rawOK); out["decision"] != "allow" {
				t.Fatalf("expected worker %d allowed, got %+v", i+1, out)
			}
		}
		rawCap := dispatchJSON(t, "pre-subagent", map[string]any{
			"conversationId": "conv-sub-1",
			"toolCall": map[string]any{
				"name": "invoke_subagent",
				"args": map[string]any{"Role": "Extra Worker", "Model": "inherit"},
			},
		})
		if out := validateOutput(t, "#PreToolUseOutput", rawCap); out["decision"] != "deny" {
			t.Fatalf("expected 3rd worker denied by cap=2, got %+v", out)
		}
	})

	t.Run("pre_invocation_blocks_model_turn_and_swarm_ceilings", func(t *testing.T) {
		rawBlocked := dispatchJSON(t, "pre-invocation", map[string]any{
			"conversationId": "conv-inv-1",
			"modelName":      "claude-sonnet-4",
			"invocationNum":  0,
			"lastUserInput":  "hello",
		})
		outBlocked := validateOutput(t, "#PreInvocationOutput", rawBlocked)
		if outBlocked["terminationBehavior"] != "terminate" {
			t.Fatalf("expected terminate on blocked model, got %+v", outBlocked)
		}

		rawTurnCap := dispatchJSON(t, "pre-invocation", map[string]any{
			"conversationId": "conv-inv-1",
			"modelName":      "Gemini Neon (High)",
			"invocationNum":  4,
			"lastUserInput":  "hello",
		})
		if out := validateOutput(t, "#PreInvocationOutput", rawTurnCap); out["terminationBehavior"] != "terminate" {
			t.Fatalf("expected terminate at invocationNum=4, got %+v", out)
		}

		// Activate swarm on conv-inv-2 (maxSwarmSteps=3)
		_ = dispatchJSON(t, "pre-subagent", map[string]any{
			"conversationId": "conv-inv-2",
			"toolCall": map[string]any{
				"name": "invoke_subagent",
				"args": map[string]any{"Role": "Implementer"},
			},
		})
		for step := 1; step <= 3; step++ {
			rawStep := dispatchJSON(t, "pre-invocation", map[string]any{
				"conversationId": "conv-inv-2",
				"modelName":      "Gemini Neon (High)",
				"invocationNum":  step - 1,
				"lastUserInput":  "prompt A",
			})
			if out := validateOutput(t, "#PreInvocationOutput", rawStep); out["terminationBehavior"] == "terminate" {
				t.Fatalf("expected step %d <= 3 to pass, got %+v", step, out)
			}
		}
		rawOver := dispatchJSON(t, "pre-invocation", map[string]any{
			"conversationId": "conv-inv-2",
			"modelName":      "Gemini Neon (High)",
			"invocationNum":  1,
			"lastUserInput":  "prompt A",
		})
		if out := validateOutput(t, "#PreInvocationOutput", rawOver); out["terminationBehavior"] != "terminate" {
			t.Fatalf("expected 4th swarm step to terminate, got %+v", out)
		}

		// New human prompt resets swarm counters cleanly
		rawReset := dispatchJSON(t, "pre-invocation", map[string]any{
			"conversationId": "conv-inv-2",
			"modelName":      "Gemini Neon (High)",
			"invocationNum":  0,
			"lastUserInput":  "prompt B (new human request)",
		})
		if out := validateOutput(t, "#PreInvocationOutput", rawReset); out["terminationBehavior"] == "terminate" {
			t.Fatalf("expected new human prompt to reset swarm steps, got %+v", out)
		}
	})

	t.Run("pre_read_caps_large_text_only", func(t *testing.T) {
		largeText := filepath.Join(repo, "big.txt")
		writeFile(t, largeText, strings.Repeat("hello world line\n", 400))
		rawLarge := dispatchJSON(t, "pre-read", map[string]any{
			"toolCall": map[string]any{
				"name": "read_file",
				"args": map[string]any{"Path": "big.txt"},
			},
		})
		outLarge := validateOutput(t, "#PreToolUseOutput", rawLarge)
		ov, _ := outLarge["overwrite"].(map[string]any)
		if outLarge["decision"] != "allow" || ov["EndLine"] != float64(120) {
			t.Fatalf("expected EndLine=120 cap, got %+v", outLarge)
		}

		// Bounded read untouched
		rawBounded := dispatchJSON(t, "pre-read", map[string]any{
			"toolCall": map[string]any{
				"name": "read_file",
				"args": map[string]any{"Path": "big.txt", "StartLine": 10, "EndLine": 50},
			},
		})
		if out := validateOutput(t, "#PreToolUseOutput", rawBounded); out["overwrite"] != nil {
			t.Fatalf("expected bounded read not overwritten, got %+v", out)
		}

		// Binary file untouched
		binFile := filepath.Join(repo, "image.png")
		writeFile(t, binFile, strings.Repeat("\x00PNGDATA", 1000))
		rawBin := dispatchJSON(t, "pre-read", map[string]any{
			"toolCall": map[string]any{
				"name": "read_file",
				"args": map[string]any{"Path": "image.png"},
			},
		})
		if out := validateOutput(t, "#PreToolUseOutput", rawBin); out["overwrite"] != nil {
			t.Fatalf("expected binary file not overwritten, got %+v", out)
		}
	})

	t.Run("stop_records_ledger", func(t *testing.T) {
		rawStop := dispatchJSON(t, "stop", map[string]any{
			"conversationId":    "conv-stop-1",
			"modelName":         "Gemini Neon (High)",
			"terminationReason": "NO_TOOL_CALL",
			"executionNum":      1,
			"fullyIdle":         true,
		})
		out := validateOutput(t, "#StopOutput", rawStop)
		if out["decision"] != "stop" {
			t.Fatalf("expected decision=stop, got %+v", out)
		}
	})

	t.Run("malformed_stdin_fails_closed", func(t *testing.T) {
		rawTool := hookguard.Dispatch(agyadmin.ContractFS, "pre-command", []byte("{not-json"))
		if out := validateOutput(t, "#PreToolUseOutput", rawTool); out["decision"] != "deny" {
			t.Fatalf("expected deny on malformed pre-command stdin, got %+v", out)
		}
		rawInv := hookguard.Dispatch(agyadmin.ContractFS, "pre-invocation", []byte("{not-json"))
		if out := validateOutput(t, "#PreInvocationOutput", rawInv); out["terminationBehavior"] != "terminate" {
			t.Fatalf("expected terminate on malformed pre-invocation stdin, got %+v", out)
		}
	})
}
