package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"runtime/debug"
	"strings"
	"syscall"

	agyadmin "github.com/agy-admin/agy-admin-go"
	"github.com/agy-admin/agy-admin-go/pkg/guard"
	"github.com/agy-admin/agy-admin-go/pkg/hookguard"
	"github.com/agy-admin/agy-admin-go/pkg/router"
)

func main() {
	os.Exit(run(os.Args[1:]))
}

func run(args []string) int {
	if len(args) == 0 {
		printUsage(os.Stderr)
		return 2
	}

	switch args[0] {
	case "hook":
		return runHook(args[1:])
	case "policy":
		return runPolicy(args[1:])
	case "guard":
		return runGuard(args[1:])
	case "bootstrap":
		return runBootstrap(args[1:])
	case "doctor":
		return runDoctor(args[1:])
	case "mcp":
		return runMCP(args[1:])
	case "version", "--version", "-v":
		return runVersion()
	case "-h", "--help", "help":
		printUsage(os.Stdout)
		return 0
	default:
		fmt.Fprintf(os.Stderr, "unknown subcommand %q\n", args[0])
		printUsage(os.Stderr)
		return 2
	}
}

func printUsage(w io.Writer) {
	fmt.Fprint(w, `agy-admin — Contract-first Antigravity governance plugin CLI (CUE v0.19.0-edge)

Usage:
  agy-admin hook <pre-invocation|pre-subagent|pre-read|pre-write|pre-command|stop>
      Execute an Antigravity lifecycle hook fail-closed (reads stdin JSON, writes stdout JSON, exits 0).

  agy-admin policy show [--workspace <dir>] [--no-cache] [--no-env]
      Resolve and print the effective guard policy for a target workspace.

  agy-admin policy check [--workspace <dir>]
      Strictly validate a target workspace's policy overlay against embedded CUE v0.19.0-edge contracts.

  agy-admin guard <tree|seed|topology|workflow|merge|span> [--input <file>] [--policy <file>] [--redaction=true|false]
      Evaluate embedded CUE basic_workflow/telemetry contract gates fail-closed.

  agy-admin bootstrap [--check-first] [--write] [--env-file <path>]
      Verify required toolchain binaries, Python GNU readline, and pinned bootstrap.env.

  agy-admin doctor [--surface=auto|cli|desktop] [--json] [--workspace <dir>] [--env-file <path>] [--justfile <path>]...
      Run plain-Go health diagnostics across bootstrap, workspace policy, and router justfiles.

  agy-admin mcp serve --just-router [--justfile <path>]... [--dotenv-path <path>] [--working-dir <dir>]
      Serve validated #WorkflowRouterJustModule recipes over JSON-RPC 2.0 MCP stdio.

  agy-admin version
      Print plugin and embedded CUE contract metadata.
`)
}

func runHook(args []string) int {
	mode := ""
	if len(args) > 0 {
		mode = args[0]
	}
	stdin, err := io.ReadAll(os.Stdin)
	if err != nil {
		// Fail closed without exiting non-zero so Antigravity does not fail open.
		out := hookguard.Dispatch(agyadmin.ContractFS, mode, []byte("{invalid-stdin-read"))
		_, _ = os.Stdout.Write(out)
		return 0
	}
	out := hookguard.Dispatch(agyadmin.ContractFS, mode, stdin)
	_, _ = os.Stdout.Write(out)
	return 0
}

func runPolicy(args []string) int {
	if len(args) == 0 {
		fmt.Fprintln(os.Stderr, "usage: agy-admin policy <show|check> [--workspace <dir>]")
		return 2
	}
	sub := args[0]
	fs := flag.NewFlagSet("policy "+sub, flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	workspace := fs.String("workspace", "", "target workspace directory (defaults to current directory)")
	noCache := fs.Bool("no-cache", false, "bypass on-disk policy cache")
	noEnv := fs.Bool("no-env", false, "ignore AGY_* environment overrides")
	if err := fs.Parse(args[1:]); err != nil {
		return 2
	}

	cwd := strings.TrimSpace(*workspace)
	if cwd == "" {
		var err error
		cwd, err = os.Getwd()
		if err != nil {
			fmt.Fprintf(os.Stderr, "resolve working directory: %v\n", err)
			return 1
		}
	}

	switch sub {
	case "show":
		resolved, err := hookguard.ResolvePolicy(agyadmin.ContractFS, hookguard.ResolveOptions{
			Cwd:          cwd,
			DisableCache: *noCache,
			DisableEnv:   *noEnv,
		})
		if err != nil {
			fmt.Fprintf(os.Stderr, "policy resolution failed: %v\n", err)
			return 1
		}
		return writeJSON(os.Stdout, resolved)

	case "check":
		resolved, err := hookguard.ResolvePolicy(agyadmin.ContractFS, hookguard.ResolveOptions{
			Cwd:          cwd,
			DisableCache: true,
			DisableEnv:   true,
		})
		if err != nil {
			fmt.Fprintf(os.Stderr, "policy check failed: %v\n", err)
			return 1
		}
		return writeJSON(os.Stdout, map[string]any{
			"ok":            true,
			"workspaceRoot": resolved.WorkspaceRoot,
			"sourceKind":    resolved.SourceKind,
			"sourcePath":    resolved.SourcePath,
		})

	default:
		fmt.Fprintf(os.Stderr, "unknown policy subcommand %q (expected show or check)\n", sub)
		return 2
	}
}

func runGuard(args []string) int {
	if len(args) == 0 {
		fmt.Fprintln(os.Stderr, "usage: agy-admin guard <tree|seed|topology|workflow|merge|span> [--input <file>] [--policy <file>]")
		return 2
	}
	sub := args[0]
	fs := flag.NewFlagSet("guard "+sub, flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	inputPath := fs.String("input", "", "JSON input file path (defaults to stdin)")
	policyPath := fs.String("policy", "", "optional JSON policy override file path")
	redaction := fs.Bool("redaction", true, "enforce telemetry span redaction gate (for guard span)")
	if err := fs.Parse(args[1:]); err != nil {
		return 2
	}

	inputBytes, err := readInputBytes(*inputPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "read input: %v\n", err)
		return 1
	}

	var policyBytes []byte
	if strings.TrimSpace(*policyPath) != "" {
		policyBytes, err = os.ReadFile(*policyPath)
		if err != nil {
			fmt.Fprintf(os.Stderr, "read policy %s: %v\n", *policyPath, err)
			return 1
		}
	}

	g, err := guard.LoadBasicWorkflowContracts(agyadmin.ContractFS)
	if err != nil {
		fmt.Fprintf(os.Stderr, "load embedded contracts: %v\n", err)
		return 1
	}

	switch sub {
	case "tree":
		verdict, err := g.ValidateTree(inputBytes, policyBytes)
		if err != nil {
			fmt.Fprintf(os.Stderr, "tree gate error: %v\n", err)
			return 1
		}
		if code := writeJSON(os.Stdout, verdict); code != 0 {
			return code
		}
		if !verdict.OK {
			return 1
		}
		return 0

	case "seed":
		verdict, err := g.AdmitWorktreeSeed(inputBytes, policyBytes)
		if err != nil {
			fmt.Fprintf(os.Stderr, "seed gate error: %v\n", err)
			return 1
		}
		if code := writeJSON(os.Stdout, verdict); code != 0 {
			return code
		}
		if !verdict.Admitted {
			return 1
		}
		return 0

	case "topology":
		verdict, err := g.ValidateWorktreeTopology(inputBytes, policyBytes)
		if err != nil {
			fmt.Fprintf(os.Stderr, "topology gate error: %v\n", err)
			return 1
		}
		if code := writeJSON(os.Stdout, verdict); code != 0 {
			return code
		}
		if !verdict.OK {
			return 1
		}
		return 0

	case "workflow":
		verdict, err := g.ValidateBasicWorkflow(inputBytes)
		if err != nil {
			fmt.Fprintf(os.Stderr, "workflow gate error: %v\n", err)
			return 1
		}
		if code := writeJSON(os.Stdout, verdict); code != 0 {
			return code
		}
		if !verdict.OK {
			return 1
		}
		return 0

	case "merge":
		verdict, err := g.EvaluateMergeReadiness(inputBytes, policyBytes)
		if err != nil {
			fmt.Fprintf(os.Stderr, "merge gate error: %v\n", err)
			return 1
		}
		if code := writeJSON(os.Stdout, verdict); code != 0 {
			return code
		}
		if !verdict.Eligible || verdict.Decision != "ALLOW_MERGE" {
			return 1
		}
		return 0

	case "span":
		var attrs map[string]any
		if err := json.Unmarshal(inputBytes, &attrs); err != nil {
			fmt.Fprintf(os.Stderr, "parse span attributes JSON: %v\n", err)
			return 1
		}
		if err := g.ValidateSpanExport(attrs, *redaction); err != nil {
			_ = writeJSON(os.Stdout, map[string]any{"ok": false, "error": err.Error()})
			return 1
		}
		return writeJSON(os.Stdout, map[string]any{"ok": true})

	default:
		fmt.Fprintf(os.Stderr, "unknown guard subcommand %q (expected tree, seed, topology, workflow, merge, or span)\n", sub)
		return 2
	}
}

type stringListFlag []string

func (s *stringListFlag) String() string {
	return strings.Join(*s, ",")
}

func (s *stringListFlag) Set(val string) error {
	trimmed := strings.TrimSpace(val)
	if trimmed == "" {
		return fmt.Errorf("empty flag value")
	}
	*s = append(*s, trimmed)
	return nil
}

func runBootstrap(args []string) int {
	fs := flag.NewFlagSet("bootstrap", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	checkFirst := fs.Bool("check-first", false, "only write bootstrap.env if missing or invalid")
	write := fs.Bool("write", false, "write pinned bootstrap.env when needed")
	envFile := fs.String("env-file", "", "path to bootstrap.env (defaults to $AGY_BOOTSTRAP_ENV or ~/.config/agy-admin/bootstrap.env)")
	brainPush := fs.String("brain-push-bin", "", "override BRAIN_PUSH_BIN when writing bootstrap.env")
	contractsDir := fs.String("kernel-contracts-dir", "", "override KERNEL_CONTRACTS_DIR when writing bootstrap.env")
	stageRoot := fs.String("ledger-stage-root", "", "override LEDGER_STAGE_ROOT when writing bootstrap.env")
	if err := fs.Parse(args); err != nil {
		return 2
	}

	report, err := router.RunBootstrap(agyadmin.ContractFS, router.BootstrapOptions{
		EnvPath:            *envFile,
		CheckFirst:         *checkFirst,
		Write:              *write,
		BrainPushBin:       *brainPush,
		KernelContractsDir: *contractsDir,
		LedgerStageRoot:    *stageRoot,
	})
	if report != nil {
		_ = writeJSON(os.Stdout, report)
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "bootstrap error: %v\n", err)
		return 1
	}
	if !report.OK {
		return 1
	}
	return 0
}

func runDoctor(args []string) int {
	fs := flag.NewFlagSet("doctor", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	surface := fs.String("surface", "auto", "target surface: auto|cli|desktop")
	asJSON := fs.Bool("json", true, "emit structured JSON report")
	workspace := fs.String("workspace", "", "target workspace directory (defaults to current directory)")
	envFile := fs.String("env-file", "", "path to bootstrap.env")
	var justfiles stringListFlag
	fs.Var(&justfiles, "justfile", "router justfile to validate against #WorkflowRouterJustModule (repeatable)")
	if err := fs.Parse(args); err != nil {
		return 2
	}

	report, err := router.RunDoctor(agyadmin.ContractFS, router.DoctorOptions{
		Surface:   *surface,
		Workspace: *workspace,
		EnvPath:   *envFile,
		Justfiles: justfiles,
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "doctor error: %v\n", err)
		return 1
	}
	if *asJSON {
		if code := writeJSON(os.Stdout, report); code != 0 {
			return code
		}
	} else {
		fmt.Fprintf(os.Stdout, "ok=%v surface=%s envValid=%v pythonReadline=%s policyOK=%v justfiles=%d\n",
			report.OK, report.Surface, report.Bootstrap.EnvValid, report.Bootstrap.PythonReadline.Backend, report.Policy.OK, len(report.Justfiles))
	}
	if !report.OK {
		return 1
	}
	return 0
}

func runMCP(args []string) int {
	if len(args) == 0 || args[0] != "serve" {
		fmt.Fprintln(os.Stderr, "usage: agy-admin mcp serve --just-router --justfile <path> [--justfile <path>...] [--dotenv-path <path>] [--working-dir <dir>]")
		return 2
	}
	fs := flag.NewFlagSet("mcp serve", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	justRouter := fs.Bool("just-router", false, "enable validated #WorkflowRouterJustModule MCP router")
	dotenvPath := fs.String("dotenv-path", "", "explicit bootstrap.env path passed to just invocations")
	workingDir := fs.String("working-dir", "", "default working directory for recipe invocations")
	var rawJustfiles stringListFlag
	fs.Var(&rawJustfiles, "justfile", "router justfile path or <namespace>:<path> (repeatable)")
	if err := fs.Parse(args[1:]); err != nil {
		return 2
	}
	if !*justRouter {
		fmt.Fprintln(os.Stderr, "mcp serve requires --just-router")
		return 2
	}
	if len(rawJustfiles) == 0 {
		fmt.Fprintln(os.Stderr, "mcp serve --just-router requires at least one --justfile")
		return 2
	}

	specs := make([]router.JustfileSpec, 0, len(rawJustfiles))
	for _, raw := range rawJustfiles {
		spec, err := router.ParseJustfileSpec(raw)
		if err != nil {
			fmt.Fprintf(os.Stderr, "invalid --justfile %q: %v\n", raw, err)
			return 2
		}
		specs = append(specs, spec)
	}

	r, err := router.NewRouter(agyadmin.ContractFS, router.RouterOptions{DotenvPath: *dotenvPath})
	if err != nil {
		fmt.Fprintf(os.Stderr, "init router: %v\n", err)
		return 1
	}
	srv := router.NewServer(r, router.ServerOptions{
		Justfiles:         specs,
		DefaultWorkingDir: *workingDir,
		DotenvPath:        *dotenvPath,
	})

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := srv.ServeStdio(ctx, os.Stdin, os.Stdout); err != nil && err != context.Canceled {
		fmt.Fprintf(os.Stderr, "mcp serve error: %v\n", err)
		return 1
	}
	return 0
}

func runVersion() int {
	var manifest struct {
		Name    string `json:"name"`
		Version string `json:"version"`
	}
	if raw, err := agyadmin.ContractFS.ReadFile("plugin.json"); err == nil {
		_ = json.Unmarshal(raw, &manifest)
	}
	cueModVer := "unknown"
	if info, ok := debug.ReadBuildInfo(); ok {
		for _, dep := range info.Deps {
			if dep.Path == "cuelang.org/go" {
				cueModVer = dep.Version
				break
			}
		}
	}
	return writeJSON(os.Stdout, map[string]any{
		"plugin":           manifest.Name,
		"version":          manifest.Version,
		"cueLanguage":      "v0.19.0",
		"cueModuleVersion": cueModVer,
		"module":           "github.com/agy-admin/agy-admin-go",
	})
}

func readInputBytes(path string) ([]byte, error) {
	if strings.TrimSpace(path) != "" {
		return os.ReadFile(path)
	}
	return io.ReadAll(os.Stdin)
}

func writeJSON(w io.Writer, v any) int {
	enc := json.NewEncoder(w)
	enc.SetIndent("", "  ")
	if err := enc.Encode(v); err != nil {
		fmt.Fprintf(os.Stderr, "encode json: %v\n", err)
		return 1
	}
	return 0
}
