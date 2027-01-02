package router

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"cuelang.org/go/cue"
	cueerrors "cuelang.org/go/cue/errors"
	cuejson "cuelang.org/go/encoding/json"
	"github.com/agy-admin/agy-admin-go/pkg/guard"
	"github.com/agy-admin/agy-admin-go/pkg/hookguard"
)

const (
	// PinnedCUEVersion matches brain_workflow.#BootstrapEnvContract.CUE_VERSION.
	PinnedCUEVersion = "v0.19.0-0.dev.0.20261225232148-95018159ac01"
	// PinnedWeaverVersion matches brain_workflow.#BootstrapEnvContract.WEAVER_VERSION.
	PinnedWeaverVersion = "v0.30.0"
)

var defaultBootstrapTools = []string{
	"cue",
	"weaver",
	"uv",
	"just",
	"xonsh",
	"python3",
	"brain-push",
	"rclone",
}

// ToolStatus reports PATH discovery status for a single required toolchain binary.
type ToolStatus struct {
	Name  string `json:"name"`
	Found bool   `json:"found"`
	Path  string `json:"path,omitempty"`
}

// PythonReadlineStatus verifies system Python links GNU readline (not libedit).
type PythonReadlineStatus struct {
	OK      bool   `json:"ok"`
	Backend string `json:"backend"`
	Detail  string `json:"detail,omitempty"`
}

// BootstrapOptions configures RunBootstrap.
type BootstrapOptions struct {
	EnvPath            string
	CheckFirst         bool
	Write              bool
	BrainPushBin       string
	KernelContractsDir string
	LedgerStageRoot    string
}

// BootstrapReport summarizes plain-Go toolchain and bootstrap.env checks.
type BootstrapReport struct {
	OK             bool                 `json:"ok"`
	EnvPath        string               `json:"envPath"`
	EnvExists      bool                 `json:"envExists"`
	EnvValid       bool                 `json:"envValid"`
	EnvError       string               `json:"envError,omitempty"`
	Written        bool                 `json:"written"`
	Tools          []ToolStatus         `json:"tools"`
	PythonReadline PythonReadlineStatus `json:"pythonReadline"`
}

// PolicyHealth summarizes workspace policy validation inside DoctorReport.
type PolicyHealth struct {
	OK            bool   `json:"ok"`
	WorkspaceRoot string `json:"workspaceRoot,omitempty"`
	SourceKind    string `json:"sourceKind,omitempty"`
	SourcePath    string `json:"sourcePath,omitempty"`
	Error         string `json:"error,omitempty"`
}

// JustfileHealth summarizes #WorkflowRouterJustModule validation for one justfile.
type JustfileHealth struct {
	Path        string `json:"path"`
	OK          bool   `json:"ok"`
	CacheHit    bool   `json:"cacheHit"`
	RecipeCount int    `json:"recipeCount"`
	Error       string `json:"error,omitempty"`
}

// DoctorOptions configures RunDoctor.
type DoctorOptions struct {
	Surface   string // auto | cli | desktop
	Workspace string
	EnvPath   string
	Justfiles []string
}

// DoctorReport aggregates bootstrap, policy, and router justfile health.
type DoctorReport struct {
	OK        bool             `json:"ok"`
	Surface   string           `json:"surface"`
	Bootstrap *BootstrapReport `json:"bootstrap"`
	Policy    PolicyHealth     `json:"policy"`
	Justfiles []JustfileHealth `json:"justfiles"`
}

// DefaultBootstrapEnvPath resolves the bootstrap.env file path from opts,
// AGY_BOOTSTRAP_ENV, or ~/.config/agy-admin/bootstrap.env.
func DefaultBootstrapEnvPath(override string) (string, error) {
	if p := strings.TrimSpace(override); p != "" {
		return filepath.Abs(p)
	}
	if p := strings.TrimSpace(os.Getenv("AGY_BOOTSTRAP_ENV")); p != "" {
		return filepath.Abs(p)
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", fmt.Errorf("resolve home directory for bootstrap.env: %w", err)
	}
	return filepath.Join(home, ".config", "agy-admin", "bootstrap.env"), nil
}

// ParseDotEnv reads simple KEY=VALUE lines, skipping blanks and '#' comments.
func ParseDotEnv(path string) (map[string]string, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	env := make(map[string]string)
	sc := bufio.NewScanner(f)
	lineNo := 0
	for sc.Scan() {
		lineNo++
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if strings.HasPrefix(line, "export ") {
			line = strings.TrimSpace(strings.TrimPrefix(line, "export "))
		}
		eq := strings.IndexByte(line, '=')
		if eq <= 0 {
			return nil, fmt.Errorf("%s:%d: expected KEY=VALUE", path, lineNo)
		}
		k := strings.TrimSpace(line[:eq])
		v := strings.TrimSpace(line[eq+1:])
		if len(v) >= 2 && ((v[0] == '"' && v[len(v)-1] == '"') || (v[0] == '\'' && v[len(v)-1] == '\'')) {
			v = v[1 : len(v)-1]
		}
		env[k] = v
	}
	if err := sc.Err(); err != nil {
		return nil, err
	}
	return env, nil
}

// ValidateBootstrapEnv validates envMap against embedded brain_workflow.#BootstrapEnvContract.
func ValidateBootstrapEnv(efs fs.FS, envMap map[string]string) error {
	g, err := guard.LoadEmbeddedContracts(efs, "./contracts/brain_workflow")
	if err != nil {
		return fmt.Errorf("load brain_workflow contract: %w", err)
	}
	pkg, ok := g.Package("brain_workflow")
	if !ok {
		return errors.New("embedded contract package 'brain_workflow' not found")
	}
	schema := pkg.LookupPath(cue.ParsePath("#BootstrapEnvContract"))
	if err := schema.Err(); err != nil {
		return fmt.Errorf("lookup #BootstrapEnvContract: %w", err)
	}

	raw, err := json.Marshal(envMap)
	if err != nil {
		return fmt.Errorf("marshal bootstrap env: %w", err)
	}
	expr, err := cuejson.Extract("bootstrap.env.json", raw)
	if err != nil {
		return fmt.Errorf("extract bootstrap env JSON: %w", err)
	}
	val := g.Context().BuildExpr(expr)
	if err := val.Err(); err != nil {
		return fmt.Errorf("build bootstrap env value: %w", err)
	}
	if err := schema.Unify(val).Validate(cue.Concrete(true)); err != nil {
		return fmt.Errorf("bootstrap.env violates #BootstrapEnvContract:\n%s", strings.TrimSpace(cueerrors.Details(err, nil)))
	}
	return nil
}

// RunBootstrap runs plain-Go checks for required tools, Python GNU readline,
// and bootstrap.env conformance (optionally writing bootstrap.env with mode 0600).
func RunBootstrap(efs fs.FS, opts BootstrapOptions) (*BootstrapReport, error) {
	envPath, err := DefaultBootstrapEnvPath(opts.EnvPath)
	if err != nil {
		return nil, err
	}

	tools := make([]ToolStatus, 0, len(defaultBootstrapTools))
	allToolsFound := true
	for _, name := range defaultBootstrapTools {
		p, err := exec.LookPath(name)
		if err != nil {
			tools = append(tools, ToolStatus{Name: name, Found: false})
			allToolsFound = false
			continue
		}
		tools = append(tools, ToolStatus{Name: name, Found: true, Path: p})
	}

	readlineStatus := checkPythonReadline()
	report := &BootstrapReport{
		EnvPath:        envPath,
		Tools:          tools,
		PythonReadline: readlineStatus,
	}

	checkEnv := func() {
		_, statErr := os.Stat(envPath)
		if statErr != nil {
			report.EnvExists = false
			report.EnvValid = false
			report.EnvError = statErr.Error()
			return
		}
		report.EnvExists = true
		envMap, parseErr := ParseDotEnv(envPath)
		if parseErr != nil {
			report.EnvValid = false
			report.EnvError = parseErr.Error()
			return
		}
		if vErr := ValidateBootstrapEnv(efs, envMap); vErr != nil {
			report.EnvValid = false
			report.EnvError = vErr.Error()
			return
		}
		report.EnvValid = true
		report.EnvError = ""
	}

	checkEnv()

	if opts.Write && (!opts.CheckFirst || !report.EnvExists || !report.EnvValid) {
		if err := writePinnedBootstrapEnv(envPath, opts); err != nil {
			report.EnvError = err.Error()
			report.OK = false
			return report, err
		}
		report.Written = true
		checkEnv()
	}

	report.OK = allToolsFound && readlineStatus.OK && report.EnvValid
	return report, nil
}

func writePinnedBootstrapEnv(envPath string, opts BootstrapOptions) error {
	brainPush := strings.TrimSpace(opts.BrainPushBin)
	if brainPush == "" {
		if p, err := exec.LookPath("brain-push"); err == nil {
			brainPush = p
		}
	}
	contractsDir := strings.TrimSpace(opts.KernelContractsDir)
	if contractsDir == "" {
		contractsDir = strings.TrimSpace(os.Getenv("KERNEL_CONTRACTS_DIR"))
	}
	stageRoot := strings.TrimSpace(opts.LedgerStageRoot)
	if stageRoot == "" {
		stageRoot = strings.TrimSpace(os.Getenv("LEDGER_STAGE_ROOT"))
	}
	if stageRoot == "" {
		if home, err := os.UserHomeDir(); err == nil {
			stageRoot = filepath.Join(home, ".local", "state", "agy-admin", "ledger_stage")
		}
	}
	if brainPush == "" || contractsDir == "" || stageRoot == "" {
		return errors.New("cannot write bootstrap.env: BRAIN_PUSH_BIN, KERNEL_CONTRACTS_DIR, and LEDGER_STAGE_ROOT must all be discoverable or supplied")
	}

	if err := os.MkdirAll(filepath.Dir(envPath), 0o700); err != nil {
		return fmt.Errorf("create bootstrap.env dir: %w", err)
	}
	content := fmt.Sprintf(
		"CUE_VERSION=%s\nWEAVER_VERSION=%s\nUV_PYTHON_PREFERENCE=only-system\nXONSH_NO_FG_TAKEOVER=1\nBRAIN_PUSH_BIN=%s\nKERNEL_CONTRACTS_DIR=%s\nLEDGER_STAGE_ROOT=%s\n",
		PinnedCUEVersion,
		PinnedWeaverVersion,
		brainPush,
		contractsDir,
		stageRoot,
	)
	if err := os.WriteFile(envPath, []byte(content), 0o600); err != nil {
		return fmt.Errorf("write bootstrap.env: %w", err)
	}
	return nil
}

func checkPythonReadline() PythonReadlineStatus {
	py, err := exec.LookPath("python3")
	if err != nil {
		return PythonReadlineStatus{OK: false, Backend: "missing", Detail: "python3 not found on PATH"}
	}
	cmd := exec.Command(py, "-c", `import readline; print(getattr(readline, "__doc__", ""))`)
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return PythonReadlineStatus{
			OK:      false,
			Backend: "error",
			Detail:  strings.TrimSpace(err.Error() + " " + stderr.String()),
		}
	}
	doc := strings.TrimSpace(stdout.String())
	lower := strings.ToLower(doc)
	if strings.Contains(lower, "libedit") {
		return PythonReadlineStatus{
			OK:      false,
			Backend: "libedit",
			Detail:  "python3 links libedit (triggers xonsh 0.25.0 history_set_pos crash); use system GNU readline Python",
		}
	}
	if strings.Contains(lower, "gnu readline") {
		return PythonReadlineStatus{OK: true, Backend: "gnu-readline", Detail: doc}
	}
	return PythonReadlineStatus{OK: false, Backend: "unknown", Detail: doc}
}

// DetectSurface resolves auto|cli|desktop.
func DetectSurface(requested string) (string, error) {
	s := strings.ToLower(strings.TrimSpace(requested))
	if s == "" || s == "auto" {
		if os.Getenv("ANTIGRAVITY_DESKTOP") != "" || os.Getenv("AGY_SURFACE") == "desktop" {
			return "desktop", nil
		}
		return "cli", nil
	}
	if s == "cli" || s == "desktop" {
		return s, nil
	}
	return "", fmt.Errorf("invalid surface %q (expected auto, cli, or desktop)", requested)
}

// RunDoctor executes a plain-Go health check covering bootstrap, workspace policy,
// and router justfile #WorkflowRouterJustModule compliance.
func RunDoctor(efs fs.FS, opts DoctorOptions) (*DoctorReport, error) {
	surface, err := DetectSurface(opts.Surface)
	if err != nil {
		return nil, err
	}

	boot, err := RunBootstrap(efs, BootstrapOptions{
		EnvPath:    opts.EnvPath,
		CheckFirst: true,
		Write:      false,
	})
	if err != nil {
		return nil, err
	}

	ws := strings.TrimSpace(opts.Workspace)
	if ws == "" {
		ws, _ = os.Getwd()
	}
	polHealth := PolicyHealth{}
	resolved, polErr := hookguard.ResolvePolicy(efs, hookguard.ResolveOptions{
		Cwd:          ws,
		DisableCache: true,
		DisableEnv:   true,
	})
	if polErr != nil {
		polHealth.OK = false
		polHealth.Error = polErr.Error()
	} else {
		polHealth.OK = true
		polHealth.WorkspaceRoot = resolved.WorkspaceRoot
		polHealth.SourceKind = resolved.SourceKind
		polHealth.SourcePath = resolved.SourcePath
	}

	justHealths := make([]JustfileHealth, 0, len(opts.Justfiles))
	allJustOK := true
	if len(opts.Justfiles) > 0 {
		r, rErr := NewRouter(efs, RouterOptions{DotenvPath: boot.EnvPath})
		if rErr != nil {
			return nil, rErr
		}
		for _, raw := range opts.Justfiles {
			spec, specErr := ParseJustfileSpec(raw)
			if specErr != nil {
				justHealths = append(justHealths, JustfileHealth{Path: raw, OK: false, Error: specErr.Error()})
				allJustOK = false
				continue
			}
			mod, hit, lErr := r.LoadJustfile(spec.Path)
			if lErr != nil {
				justHealths = append(justHealths, JustfileHealth{Path: spec.Path, OK: false, Error: lErr.Error()})
				allJustOK = false
				continue
			}
			justHealths = append(justHealths, JustfileHealth{
				Path:        mod.Path,
				OK:          true,
				CacheHit:    hit,
				RecipeCount: len(mod.Recipes),
			})
		}
	}

	return &DoctorReport{
		OK:        boot.OK && polHealth.OK && allJustOK,
		Surface:   surface,
		Bootstrap: boot,
		Policy:    polHealth,
		Justfiles: justHealths,
	}, nil
}
