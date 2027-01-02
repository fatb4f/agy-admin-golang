package router

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"cuelang.org/go/cue"
	cueerrors "cuelang.org/go/cue/errors"
	cuejson "cuelang.org/go/encoding/json"
	"github.com/agy-admin/agy-admin-go/pkg/guard"
)

// JustDump models the subset of `just --dump --dump-format json` used by the router.
type JustDump struct {
	Source     string                `json:"source"`
	ModulePath string                `json:"module_path"`
	First      *string               `json:"first"`
	Doc        *string               `json:"doc"`
	Groups     []string              `json:"groups"`
	Unexports  []string              `json:"unexports"`
	Settings   JustSettings          `json:"settings"`
	Recipes    map[string]JustRecipe `json:"recipes"`
}

// JustSettings models the `settings` block emitted by `just --dump --dump-format json`.
type JustSettings struct {
	DotenvLoad     bool    `json:"dotenv_load"`
	DotenvRequired bool    `json:"dotenv_required"`
	DotenvPath     *string `json:"dotenv_path"`
	Shell          any     `json:"shell"`
}

// JustRecipe models a single recipe entry from `just --dump --dump-format json`.
type JustRecipe struct {
	Name       string            `json:"name"`
	Namepath   *string           `json:"namepath"`
	Private    bool              `json:"private"`
	Doc        *string           `json:"doc"`
	Attributes []json.RawMessage `json:"attributes"`
	Parameters []JustParameter   `json:"parameters"`
}

// JustParameter models a single recipe parameter entry from `just --dump --dump-format json`.
// Default may be JSON null, a literal string, or a call expression array such as ["call","invocation_directory"].
type JustParameter struct {
	Name    string          `json:"name"`
	Kind    string          `json:"kind"`
	Export  bool            `json:"export"`
	Default json.RawMessage `json:"default"`
}

// RecipeMeta holds validated routing metadata extracted from a JustRecipe.
type RecipeMeta struct {
	Name   string
	Group  string // "readonly" or "mutating"
	Doc    string
	Recipe JustRecipe
}

// ValidatedModule represents a justfile dump that passed #WorkflowRouterJustModule validation.
type ValidatedModule struct {
	Path      string
	SHA256    string
	Dump      JustDump
	Recipes   map[string]RecipeMeta
	Validated time.Time
}

// RouterOptions configures a Router instance.
type RouterOptions struct {
	JustBin    string
	DotenvPath string
}

// InvokeResult captures the structured result of invoking a routed just recipe.
type InvokeResult struct {
	OK             bool     `json:"ok"`
	Justfile       string   `json:"justfile"`
	Recipe         string   `json:"recipe"`
	Group          string   `json:"group"`
	Args           []string `json:"args"`
	DryRunDefault  bool     `json:"dryRunDefault,omitempty"`
	CacheHit       bool     `json:"cacheHit"`
	EvalDurationMs float64  `json:"evalDurationMs"`
	ExitCode       int      `json:"exitCode"`
	Stdout         string   `json:"stdout,omitempty"`
	Stderr         string   `json:"stderr,omitempty"`
	Error          string   `json:"error,omitempty"`
}

type cacheEntry struct {
	modTimeUnixNano int64
	size            int64
	sha256          string
	mod             *ValidatedModule
}

// Router pre-compiles embedded CUE v0.19.0 upstream and brain_workflow contracts once
// and caches validated `just --dump --dump-format json` outputs keyed by (path, mtime, size, sha256).
type Router struct {
	ctx                  *cue.Context
	workflowRouterSchema cue.Value
	bootstrapEnvSchema   cue.Value
	routerSafetyPolicy   cue.Value
	evalTimeout          time.Duration

	justBin    string
	dotenvPath string

	mu    sync.RWMutex
	cache map[string]cacheEntry
}

// NewRouter loads embedded contracts from efs once and pre-compiles the router schemas.
func NewRouter(efs fs.FS, opts RouterOptions) (*Router, error) {
	g, err := guard.LoadEmbeddedContracts(efs, "./contracts/upstream", "./contracts/brain_workflow")
	if err != nil {
		return nil, fmt.Errorf("load router contracts: %w", err)
	}
	upstreamPkg, ok := g.Package("upstream")
	if !ok {
		return nil, errors.New("embedded contract package 'upstream' not found")
	}
	brainPkg, ok := g.Package("brain_workflow")
	if !ok {
		return nil, errors.New("embedded contract package 'brain_workflow' not found")
	}

	routerSchema := upstreamPkg.LookupPath(cue.ParsePath("#WorkflowRouterJustModule"))
	if err := routerSchema.Err(); err != nil {
		return nil, fmt.Errorf("lookup upstream.#WorkflowRouterJustModule: %w", err)
	}
	envSchema := brainPkg.LookupPath(cue.ParsePath("#BootstrapEnvContract"))
	if err := envSchema.Err(); err != nil {
		return nil, fmt.Errorf("lookup brain_workflow.#BootstrapEnvContract: %w", err)
	}
	safetySchema := brainPkg.LookupPath(cue.ParsePath("#RouterSafetyPolicy"))
	if err := safetySchema.Err(); err != nil {
		return nil, fmt.Errorf("lookup brain_workflow.#RouterSafetyPolicy: %w", err)
	}

	justBin := strings.TrimSpace(opts.JustBin)
	if justBin == "" {
		justBin = "just"
	}

	return &Router{
		ctx:                  g.Context(),
		workflowRouterSchema: routerSchema,
		bootstrapEnvSchema:   envSchema,
		routerSafetyPolicy:   safetySchema,
		evalTimeout:          150 * time.Millisecond,
		justBin:              justBin,
		dotenvPath:           strings.TrimSpace(opts.DotenvPath),
		cache:                make(map[string]cacheEntry),
	}, nil
}

// ValidateDumpJSON strictly validates a `just --dump --dump-format json` payload
// against embedded upstream.#WorkflowRouterJustModule.
func (r *Router) ValidateDumpJSON(dumpJSON []byte) (*ValidatedModule, error) {
	expr, err := cuejson.Extract("just_dump.json", dumpJSON)
	if err != nil {
		return nil, fmt.Errorf("parse just dump JSON: %w", err)
	}
	val := r.ctx.BuildExpr(expr)
	if err := val.Err(); err != nil {
		return nil, fmt.Errorf("build just dump value: %w", err)
	}

	unified := r.workflowRouterSchema.Unify(val)
	if err := unified.Validate(cue.Concrete(true)); err != nil {
		return nil, fmt.Errorf("justfile violates #WorkflowRouterJustModule:\n%s", strings.TrimSpace(cueerrors.Details(err, nil)))
	}

	var dump JustDump
	if err := json.Unmarshal(dumpJSON, &dump); err != nil {
		return nil, fmt.Errorf("unmarshal validated just dump: %w", err)
	}

	recipes := make(map[string]RecipeMeta, len(dump.Recipes))
	for name, rec := range dump.Recipes {
		group, err := extractRecipeGroup(rec.Attributes)
		if err != nil {
			return nil, fmt.Errorf("recipe %q: %w", name, err)
		}
		doc := ""
		if rec.Doc != nil {
			doc = *rec.Doc
		}
		recipes[name] = RecipeMeta{
			Name:   name,
			Group:  group,
			Doc:    doc,
			Recipe: rec,
		}
	}

	return &ValidatedModule{
		Dump:      dump,
		Recipes:   recipes,
		Validated: time.Now().UTC(),
	}, nil
}

func extractRecipeGroup(attrs []json.RawMessage) (string, error) {
	found := ""
	for _, raw := range attrs {
		var obj map[string]json.RawMessage
		if err := json.Unmarshal(raw, &obj); err != nil {
			continue
		}
		grpRaw, ok := obj["group"]
		if !ok {
			continue
		}
		var grp string
		if err := json.Unmarshal(grpRaw, &grp); err != nil {
			return "", fmt.Errorf("decode group attribute: %w", err)
		}
		if found != "" {
			return "", fmt.Errorf("duplicate group attribute (%q and %q)", found, grp)
		}
		found = grp
	}
	if found != "readonly" && found != "mutating" {
		return "", fmt.Errorf("expected exactly one group of readonly|mutating, got %q", found)
	}
	return found, nil
}

// LoadJustfile dumps and validates path against #WorkflowRouterJustModule, using an
// in-memory cache keyed by (absPath, modTime, size, sha256).
// Returns (module, cacheHit, err). Invalid justfiles are never cached.
func (r *Router) LoadJustfile(path string) (*ValidatedModule, bool, error) {
	absPath, err := filepath.Abs(strings.TrimSpace(path))
	if err != nil {
		return nil, false, fmt.Errorf("resolve justfile path %q: %w", path, err)
	}
	info, err := os.Stat(absPath)
	if err != nil {
		return nil, false, fmt.Errorf("stat justfile %q: %w", absPath, err)
	}
	if info.IsDir() {
		return nil, false, fmt.Errorf("justfile path %q is a directory", absPath)
	}
	raw, err := os.ReadFile(absPath)
	if err != nil {
		return nil, false, fmt.Errorf("read justfile %q: %w", absPath, err)
	}
	sum := sha256.Sum256(raw)
	sumHex := hex.EncodeToString(sum[:])
	mtime := info.ModTime().UnixNano()
	size := info.Size()

	r.mu.RLock()
	if entry, ok := r.cache[absPath]; ok &&
		entry.modTimeUnixNano == mtime &&
		entry.size == size &&
		entry.sha256 == sumHex {
		r.mu.RUnlock()
		return entry.mod, true, nil
	}
	r.mu.RUnlock()

	cmd := exec.Command(r.justBin, "--justfile", absPath, "--dump", "--dump-format", "json")
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		msg := strings.TrimSpace(stderr.String())
		if msg != "" {
			return nil, false, fmt.Errorf("just --dump %q failed: %w: %s", absPath, err, msg)
		}
		return nil, false, fmt.Errorf("just --dump %q failed: %w", absPath, err)
	}

	mod, err := r.ValidateDumpJSON(stdout.Bytes())
	if err != nil {
		return nil, false, fmt.Errorf("validate justfile %q: %w", absPath, err)
	}
	mod.Path = absPath
	mod.SHA256 = sumHex

	r.mu.Lock()
	r.cache[absPath] = cacheEntry{
		modTimeUnixNano: mtime,
		size:            size,
		sha256:          sumHex,
		mod:             mod,
	}
	r.mu.Unlock()
	return mod, false, nil
}

// Invoke validates the target justfile and recipe, enforces the dry_run="true" default
// on mutating recipes, rejects unknown parameters fail-closed, and executes the recipe.
func (r *Router) Invoke(ctx context.Context, justfilePath, recipeName string, args map[string]any, workingDir string) (*InvokeResult, error) {
	evalStart := time.Now()
	mod, cacheHit, err := r.LoadJustfile(justfilePath)
	evalMs := float64(time.Since(evalStart).Microseconds()) / 1000.0
	if err != nil {
		return nil, err
	}

	meta, ok := mod.Recipes[recipeName]
	if !ok {
		return nil, fmt.Errorf("unknown recipe %q in %s", recipeName, mod.Path)
	}

	wd := strings.TrimSpace(workingDir)
	if wd == "" {
		wd = filepath.Dir(mod.Path)
	}
	absWD, err := filepath.Abs(wd)
	if err != nil {
		return nil, fmt.Errorf("resolve working directory %q: %w", wd, err)
	}

	posArgs, dryRunDefault, err := buildPositionalArgs(meta, args, absWD)
	if err != nil {
		return nil, fmt.Errorf("recipe %q arguments: %w", recipeName, err)
	}

	cmdArgs := []string{"--justfile", mod.Path}
	if r.dotenvPath != "" {
		cmdArgs = append(cmdArgs, "--dotenv-path", r.dotenvPath)
	}
	cmdArgs = append(cmdArgs, "--working-directory", absWD, recipeName)
	cmdArgs = append(cmdArgs, posArgs...)

	cmd := exec.CommandContext(ctx, r.justBin, cmdArgs...)
	cmd.Env = append(os.Environ(),
		"UV_PYTHON_PREFERENCE=only-system",
		"XONSH_NO_FG_TAKEOVER=1",
	)

	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr

	res := &InvokeResult{
		Justfile:       mod.Path,
		Recipe:         recipeName,
		Group:          meta.Group,
		Args:           posArgs,
		DryRunDefault:  dryRunDefault,
		CacheHit:       cacheHit,
		EvalDurationMs: evalMs,
	}

	runErr := cmd.Run()
	res.Stdout = stdout.String()
	res.Stderr = stderr.String()
	if runErr != nil {
		var exitErr *exec.ExitError
		if errors.As(runErr, &exitErr) {
			res.ExitCode = exitErr.ExitCode()
		} else {
			res.ExitCode = -1
		}
		res.Error = runErr.Error()
		res.OK = false
		return res, nil
	}
	res.OK = true
	res.ExitCode = 0
	return res, nil
}

func buildPositionalArgs(meta RecipeMeta, rawArgs map[string]any, workingDir string) ([]string, bool, error) {
	declared := make(map[string]int, len(meta.Recipe.Parameters))
	for i, p := range meta.Recipe.Parameters {
		declared[p.Name] = i
	}

	normalized := make(map[string]string, len(rawArgs)+1)
	for k, v := range rawArgs {
		if _, ok := declared[k]; !ok {
			return nil, false, fmt.Errorf("unknown parameter %q", k)
		}
		str, err := stringifyArgValue(v)
		if err != nil {
			return nil, false, fmt.Errorf("parameter %q: %w", k, err)
		}
		normalized[k] = str
	}

	dryRunDefault := false
	if meta.Group == "mutating" {
		if _, hasDryRun := declared["dry_run"]; hasDryRun {
			if _, provided := normalized["dry_run"]; !provided {
				normalized["dry_run"] = "true"
				dryRunDefault = true
			}
		}
	}

	lastIdx := -1
	for i, p := range meta.Recipe.Parameters {
		isRequired := isNullDefault(p.Default)
		_, provided := normalized[p.Name]
		if isRequired && !provided {
			return nil, dryRunDefault, fmt.Errorf("missing required parameter %q", p.Name)
		}
		if provided || isRequired {
			lastIdx = i
		}
	}
	if lastIdx < 0 {
		return nil, dryRunDefault, nil
	}

	out := make([]string, lastIdx+1)
	for i := 0; i <= lastIdx; i++ {
		p := meta.Recipe.Parameters[i]
		if v, provided := normalized[p.Name]; provided {
			out[i] = v
			continue
		}
		defVal, err := resolveParameterDefault(p.Default, workingDir)
		if err != nil {
			return nil, dryRunDefault, fmt.Errorf("omitted parameter %q before supplied argument: %w", p.Name, err)
		}
		out[i] = defVal
	}
	return out, dryRunDefault, nil
}

func isNullDefault(raw json.RawMessage) bool {
	trimmed := strings.TrimSpace(string(raw))
	return trimmed == "" || trimmed == "null"
}

func resolveParameterDefault(raw json.RawMessage, workingDir string) (string, error) {
	trimmed := strings.TrimSpace(string(raw))
	if trimmed == "" || trimmed == "null" {
		return "", errors.New("parameter has no default value")
	}
	var lit string
	if err := json.Unmarshal(raw, &lit); err == nil {
		return lit, nil
	}
	var expr []string
	if err := json.Unmarshal(raw, &expr); err == nil && len(expr) == 2 && expr[0] == "call" && expr[1] == "invocation_directory" {
		return workingDir, nil
	}
	return "", fmt.Errorf("unsupported expression default %s", trimmed)
}

func stringifyArgValue(v any) (string, error) {
	switch x := v.(type) {
	case nil:
		return "", errors.New("null argument value is not allowed")
	case string:
		return x, nil
	case bool:
		return strconv.FormatBool(x), nil
	case float64:
		if x == float64(int64(x)) {
			return strconv.FormatInt(int64(x), 10), nil
		}
		return strconv.FormatFloat(x, 'f', -1, 64), nil
	case json.Number:
		return x.String(), nil
	default:
		b, err := json.Marshal(x)
		if err != nil {
			return "", fmt.Errorf("marshal argument: %w", err)
		}
		return string(b), nil
	}
}
