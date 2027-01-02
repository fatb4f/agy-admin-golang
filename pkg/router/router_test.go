package router

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	agyadmin "github.com/agy-admin/agy-admin-go"
)

const validRouterJustfile = `set dotenv-load := true
set dotenv-required := true
set dotenv-path := "bootstrap.env"

[group("readonly")]
[doc("Echo caller info as JSON")]
[script("uv", "run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc")]
echo-ro $repo_dir=invocation_directory() label="hi":
    import json
    print(json.dumps({"ok": True, "repo_dir": "{{repo_dir}}", "label": "{{label}}"}))

[group("mutating")]
[doc("Mutating recipe defaulting dry_run to true")]
[script("uv", "run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc")]
do-mut target dry_run="true":
    import json
    print(json.dumps({"target": "{{target}}", "dry_run": "{{dry_run}}"}))
`

func writeTempJustfileWithEnv(t *testing.T, content string) (string, string) {
	t.Helper()
	dir := t.TempDir()
	envPath := filepath.Join(dir, "bootstrap.env")
	envContent := strings.Join([]string{
		"CUE_VERSION=" + PinnedCUEVersion,
		"WEAVER_VERSION=" + PinnedWeaverVersion,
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
	if err := os.WriteFile(jfPath, []byte(content), 0o644); err != nil {
		t.Fatalf("write justfile: %v", err)
	}
	return jfPath, envPath
}

func TestRouterCacheInvalidationAndLatency(t *testing.T) {
	jfPath, envPath := writeTempJustfileWithEnv(t, validRouterJustfile)
	r, err := NewRouter(agyadmin.ContractFS, RouterOptions{DotenvPath: envPath})
	if err != nil {
		t.Fatalf("NewRouter: %v", err)
	}

	mod1, hit1, err := r.LoadJustfile(jfPath)
	if err != nil {
		t.Fatalf("LoadJustfile #1: %v", err)
	}
	if hit1 {
		t.Fatalf("expected cache miss on first load")
	}
	if len(mod1.Recipes) != 2 {
		t.Fatalf("expected 2 recipes, got %d", len(mod1.Recipes))
	}

	start := time.Now()
	mod2, hit2, err := r.LoadJustfile(jfPath)
	elapsed := time.Since(start)
	if err != nil {
		t.Fatalf("LoadJustfile #2: %v", err)
	}
	if !hit2 {
		t.Fatalf("expected cache hit on second load")
	}
	if mod2.SHA256 != mod1.SHA256 {
		t.Fatalf("expected matching sha256 on cache hit")
	}
	if elapsed > 150*time.Millisecond {
		t.Fatalf("warm cache load exceeded 150ms gate: %v", elapsed)
	}

	// Modify file to trigger cache invalidation.
	updated := validRouterJustfile + "\n# touched\n"
	if err := os.WriteFile(jfPath, []byte(updated), 0o644); err != nil {
		t.Fatalf("rewrite justfile: %v", err)
	}
	future := time.Now().Add(2 * time.Second)
	_ = os.Chtimes(jfPath, future, future)

	mod3, hit3, err := r.LoadJustfile(jfPath)
	if err != nil {
		t.Fatalf("LoadJustfile #3: %v", err)
	}
	if hit3 {
		t.Fatalf("expected cache miss after file edit")
	}
	if mod3.SHA256 == mod1.SHA256 {
		t.Fatalf("expected new sha256 after file edit")
	}
}

func TestRouterRejectsInvalidJustfilesFailClosed(t *testing.T) {
	r, err := NewRouter(agyadmin.ContractFS, RouterOptions{})
	if err != nil {
		t.Fatalf("NewRouter: %v", err)
	}

	cases := []struct {
		name    string
		content string
	}{
		{
			name: "duplicate_group",
			content: `set dotenv-load := true
set dotenv-required := true
set dotenv-path := "bootstrap.env"

[group("readonly")]
[group("mutating")]
[script("uv", "run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc")]
bad:
    print("nope")
`,
		},
		{
			name: "missing_script",
			content: `set dotenv-load := true
set dotenv-required := true
set dotenv-path := "bootstrap.env"

[group("readonly")]
bad:
    echo nope
`,
		},
		{
			name: "bare_script_attr",
			content: `set dotenv-load := true
set dotenv-required := true
set dotenv-path := "bootstrap.env"

[group("readonly")]
[script]
bad:
    echo nope
`,
		},
		{
			name: "global_set_shell",
			content: `set shell := ["bash", "-euo", "pipefail", "-c"]
set dotenv-load := true
set dotenv-required := true
set dotenv-path := "bootstrap.env"

[group("readonly")]
[script("uv", "run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc")]
bad:
    print("nope")
`,
		},
		{
			name: "tilde_dotenv_path",
			content: `set dotenv-load := true
set dotenv-required := true
set dotenv-path := "~/.config/agy-admin/bootstrap.env"

[group("readonly")]
[script("uv", "run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc")]
bad:
    print("nope")
`,
		},
		{
			name: "missing_dotenv_required",
			content: `set dotenv-load := true
set dotenv-path := "bootstrap.env"

[group("readonly")]
[script("uv", "run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc")]
bad:
    print("nope")
`,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			jfPath, _ := writeTempJustfileWithEnv(t, tc.content)
			if _, _, err := r.LoadJustfile(jfPath); err == nil {
				t.Fatalf("expected %s to be rejected fail-closed", tc.name)
			}
		})
	}
}

func TestRouterInvokeDryRunDefaultAndUnknownParam(t *testing.T) {
	jfPath, envPath := writeTempJustfileWithEnv(t, validRouterJustfile)
	r, err := NewRouter(agyadmin.ContractFS, RouterOptions{DotenvPath: envPath})
	if err != nil {
		t.Fatalf("NewRouter: %v", err)
	}
	wd := t.TempDir()

	// Unknown parameter rejected fail-closed.
	if _, err := r.Invoke(context.Background(), jfPath, "do-mut", map[string]any{"target": "x", "bogus": "y"}, wd); err == nil {
		t.Fatalf("expected unknown parameter to fail closed")
	}

	// Mutating recipe omits dry_run -> defaults to "true".
	res1, err := r.Invoke(context.Background(), jfPath, "do-mut", map[string]any{"target": "alpha"}, wd)
	if err != nil {
		t.Fatalf("Invoke do-mut default dry_run: %v", err)
	}
	if !res1.OK || !res1.DryRunDefault {
		t.Fatalf("expected ok=true and dryRunDefault=true, got %+v", res1)
	}
	if !strings.Contains(res1.Stdout, `"dry_run": "true"`) {
		t.Fatalf("expected dry_run true in stdout, got %q", res1.Stdout)
	}

	// Explicit dry_run: false passes "false".
	res2, err := r.Invoke(context.Background(), jfPath, "do-mut", map[string]any{"target": "beta", "dry_run": false}, wd)
	if err != nil {
		t.Fatalf("Invoke do-mut explicit false: %v", err)
	}
	if !res2.OK || res2.DryRunDefault {
		t.Fatalf("expected ok=true and dryRunDefault=false, got %+v", res2)
	}
	if !strings.Contains(res2.Stdout, `"dry_run": "false"`) {
		t.Fatalf("expected dry_run false in stdout, got %q", res2.Stdout)
	}

	// invocation_directory() default resolved to workingDir when later param is supplied.
	res3, err := r.Invoke(context.Background(), jfPath, "echo-ro", map[string]any{"label": "world"}, wd)
	if err != nil {
		t.Fatalf("Invoke echo-ro: %v", err)
	}
	if !res3.OK {
		t.Fatalf("echo-ro failed: %+v", res3)
	}
	if !strings.Contains(res3.Stdout, wd) || !strings.Contains(res3.Stdout, `"label": "world"`) {
		t.Fatalf("unexpected echo-ro stdout: %q (want wd=%q)", res3.Stdout, wd)
	}
}

func TestMCPServeStdioRoundTrip(t *testing.T) {
	jfPath, envPath := writeTempJustfileWithEnv(t, validRouterJustfile)
	r, err := NewRouter(agyadmin.ContractFS, RouterOptions{DotenvPath: envPath})
	if err != nil {
		t.Fatalf("NewRouter: %v", err)
	}
	srv := NewServer(r, ServerOptions{
		Justfiles:  []JustfileSpec{{Namespace: "wf", Path: jfPath}},
		DotenvPath: envPath,
	})

	input := strings.Join([]string{
		`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}`,
		`{"jsonrpc":"2.0","method":"notifications/initialized"}`,
		`{"jsonrpc":"2.0","id":2,"method":"ping"}`,
		`{"jsonrpc":"2.0","id":3,"method":"tools/list"}`,
		`{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"wf_echo-ro","arguments":{"label":"mcp"}}}`,
		`{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"wf_do-mut","arguments":{"target":"t1"}}}`,
		`{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"missing_tool","arguments":{}}}`,
	}, "\n") + "\n"

	var out bytes.Buffer
	if err := srv.ServeStdio(context.Background(), strings.NewReader(input), &out); err != nil {
		t.Fatalf("ServeStdio: %v", err)
	}

	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 6 {
		t.Fatalf("expected 6 JSON-RPC responses (notification skipped), got %d:\n%s", len(lines), out.String())
	}

	var listResp struct {
		Result struct {
			Tools []mcpTool `json:"tools"`
		} `json:"result"`
	}
	if err := json.Unmarshal([]byte(lines[2]), &listResp); err != nil {
		t.Fatalf("unmarshal tools/list: %v", err)
	}
	if len(listResp.Result.Tools) != 2 {
		t.Fatalf("expected 2 tools, got %+v", listResp.Result.Tools)
	}
	if listResp.Result.Tools[0].Name != "wf_do-mut" || listResp.Result.Tools[0].Annotations["destructiveHint"] != true {
		t.Fatalf("unexpected mutating tool metadata: %+v", listResp.Result.Tools[0])
	}
	if listResp.Result.Tools[1].Name != "wf_echo-ro" || listResp.Result.Tools[1].Annotations["readOnlyHint"] != true {
		t.Fatalf("unexpected readonly tool metadata: %+v", listResp.Result.Tools[1])
	}

	for _, tc := range []struct {
		line string
		want string
	}{
		{lines[3], `"label": "mcp"`},
		{lines[4], `"dry_run": "true"`},
	} {
		var callResp struct {
			Result struct {
				IsError bool `json:"isError"`
				Content []struct {
					Text string `json:"text"`
				} `json:"content"`
			} `json:"result"`
		}
		if err := json.Unmarshal([]byte(tc.line), &callResp); err != nil {
			t.Fatalf("unmarshal tool call response: %v (%s)", err, tc.line)
		}
		if callResp.Result.IsError || len(callResp.Result.Content) == 0 {
			t.Fatalf("unexpected tool call error: %s", tc.line)
		}
		var invokeRes InvokeResult
		if err := json.Unmarshal([]byte(callResp.Result.Content[0].Text), &invokeRes); err != nil {
			t.Fatalf("unmarshal invoke result: %v (%s)", err, callResp.Result.Content[0].Text)
		}
		if !invokeRes.OK || !strings.Contains(invokeRes.Stdout, tc.want) {
			t.Fatalf("expected stdout containing %q, got %+v", tc.want, invokeRes)
		}
	}
	if !strings.Contains(lines[5], `"error"`) {
		t.Fatalf("expected error response for missing_tool, got %s", lines[5])
	}
}

func TestBootstrapEnvAndDoctor(t *testing.T) {
	jfPath, envPath := writeTempJustfileWithEnv(t, validRouterJustfile)

	envMap, err := ParseDotEnv(envPath)
	if err != nil {
		t.Fatalf("ParseDotEnv: %v", err)
	}
	if err := ValidateBootstrapEnv(agyadmin.ContractFS, envMap); err != nil {
		t.Fatalf("ValidateBootstrapEnv valid failed: %v", err)
	}

	badMap := map[string]string{}
	for k, v := range envMap {
		badMap[k] = v
	}
	badMap["UV_PYTHON_PREFERENCE"] = "managed"
	if err := ValidateBootstrapEnv(agyadmin.ContractFS, badMap); err == nil {
		t.Fatalf("expected invalid UV_PYTHON_PREFERENCE to fail closed")
	}

	boot, err := RunBootstrap(agyadmin.ContractFS, BootstrapOptions{
		EnvPath:    envPath,
		CheckFirst: true,
	})
	if err != nil {
		t.Fatalf("RunBootstrap: %v", err)
	}
	if !boot.EnvExists || !boot.EnvValid {
		t.Fatalf("expected valid bootstrap env, got %+v", boot)
	}

	ws := t.TempDir()
	doc, err := RunDoctor(agyadmin.ContractFS, DoctorOptions{
		Surface:   "auto",
		Workspace: ws,
		EnvPath:   envPath,
		Justfiles: []string{jfPath},
	})
	if err != nil {
		t.Fatalf("RunDoctor: %v", err)
	}
	if doc.Surface != "cli" && doc.Surface != "desktop" {
		t.Fatalf("unexpected surface: %q", doc.Surface)
	}
	if !doc.Policy.OK || len(doc.Justfiles) != 1 || !doc.Justfiles[0].OK {
		t.Fatalf("unexpected doctor report: %+v", doc)
	}
}

func TestRepoWorkflowJustfileValidates(t *testing.T) {
	jfPath, err := filepath.Abs(filepath.Join("..", "..", "workflow", "justfile"))
	if err != nil {
		t.Fatalf("abs workflow/justfile: %v", err)
	}
	r, err := NewRouter(agyadmin.ContractFS, RouterOptions{})
	if err != nil {
		t.Fatalf("NewRouter: %v", err)
	}
	mod, hit1, err := r.LoadJustfile(jfPath)
	if err != nil {
		t.Fatalf("LoadJustfile workflow/justfile: %v", err)
	}
	if hit1 {
		t.Fatalf("expected cache miss on initial load")
	}
	if len(mod.Recipes) != 11 {
		t.Fatalf("expected 11 recipes in workflow/justfile, got %d", len(mod.Recipes))
	}
	mutating, readonly := 0, 0
	for _, meta := range mod.Recipes {
		switch meta.Group {
		case "mutating":
			mutating++
		case "readonly":
			readonly++
		}
	}
	if mutating != 7 || readonly != 4 {
		t.Fatalf("expected 7 mutating and 4 readonly recipes, got mutating=%d readonly=%d", mutating, readonly)
	}

	start := time.Now()
	_, hit2, err := r.LoadJustfile(jfPath)
	elapsed := time.Since(start)
	if err != nil || !hit2 || elapsed > 150*time.Millisecond {
		t.Fatalf("warm cache check failed: hit=%v elapsed=%v err=%v", hit2, elapsed, err)
	}
}
