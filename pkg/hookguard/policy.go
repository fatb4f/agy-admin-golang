package hookguard

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"

	"cuelang.org/go/cue"
	"github.com/agy-admin/agy-admin-go/pkg/guard"
)

// CommandRule matches agy.#CommandRule in contracts/agy/swarm_guard.cue.
type CommandRule struct {
	ID            string `json:"id"`
	Pattern       string `json:"pattern"`
	Decision      string `json:"decision"`
	Reason        string `json:"reason"`
	CaseSensitive bool   `json:"caseSensitive"`
}

// Policy matches agy.#SwarmGuardPolicy in contracts/agy/swarm_guard.cue.
type Policy struct {
	BlockedModels      []string      `json:"blockedModels"`
	BlockedRoles       []string      `json:"blockedRoles"`
	MaxTurnInvocations int           `json:"maxTurnInvocations"`
	MaxSwarmSteps      int           `json:"maxSwarmSteps"`
	MaxSubagents       int           `json:"maxSubagents"`
	MaxReadLines       int           `json:"maxReadLines"`
	LargeFileBytes     int           `json:"largeFileBytes"`
	Timeout            int           `json:"timeout"`
	DisableSubagentMcp    bool          `json:"disableSubagentMcp"`
	DotfilesGuard         bool          `json:"dotfilesGuard"`
	EnableWorkflowGate    bool          `json:"enableWorkflowGate"`
	EnableRouterInterlock bool          `json:"enableRouterInterlock"`
	GdriveMode            string        `json:"gdriveMode"`
	BlockedCommands       []CommandRule `json:"blockedCommands"`
}

// ResolvedPolicy captures the effective merged policy alongside provenance metadata.
type ResolvedPolicy struct {
	Policy        Policy `json:"policy"`
	WorkspaceRoot string `json:"workspaceRoot,omitempty"`
	SourcePath    string `json:"sourcePath,omitempty"`
	SourceKind    string `json:"sourceKind"`
	CacheHit      bool   `json:"cacheHit"`
}

// ResolveOptions configures workspace discovery and cache location.
type ResolveOptions struct {
	Cwd            string
	WorkspacePaths []string
	ArtifactDir    string
	CacheDir       string
	DisableCache   bool
	DisableEnv     bool
}

const (
	SourceKindDefault           = "default"
	SourceKindWorkspaceCUE      = "workspace-cue"
	SourceKindWorkspaceJSON     = "workspace-json"
	SourceKindAdminSwarmProfile = "admin-swarm-profile"
)

// FindWorkspaceRoot walks upward from cwd (or workspacePaths) to locate the target
// project root containing a policy overlay or .git marker.
func FindWorkspaceRoot(cwd string, workspacePaths []string) string {
	candidates := make([]string, 0, 1+len(workspacePaths))
	if strings.TrimSpace(cwd) != "" {
		candidates = append(candidates, cwd)
	}
	for _, p := range workspacePaths {
		if strings.TrimSpace(p) != "" {
			candidates = append(candidates, p)
		}
	}

	for _, start := range candidates {
		abs, err := filepath.Abs(start)
		if err != nil {
			continue
		}
		info, err := os.Stat(abs)
		if err != nil {
			continue
		}
		dir := abs
		if !info.IsDir() {
			dir = filepath.Dir(abs)
		}
		if root := walkUpForRoot(dir); root != "" {
			return root
		}
	}

	if len(candidates) > 0 {
		if abs, err := filepath.Abs(candidates[0]); err == nil {
			return abs
		}
	}
	return ""
}

func walkUpForRoot(dir string) string {
	cur := filepath.Clean(dir)
	for {
		if hasWorkspaceMarker(cur) {
			return cur
		}
		parent := filepath.Dir(cur)
		if parent == cur {
			return ""
		}
		cur = parent
	}
}

func hasWorkspaceMarker(dir string) bool {
	markers := []string{
		filepath.Join(dir, ".agents", "agy-admin.cue"),
		filepath.Join(dir, ".agents", "agy-admin.json"),
		filepath.Join(dir, ".admin", "contracts", "agy", "swarm", "profile.cue"),
		filepath.Join(dir, ".git"),
	}
	for _, m := range markers {
		if _, err := os.Stat(m); err == nil {
			return true
		}
	}
	return false
}

func discoverOverlay(workspaceRoot string) (path string, kind string) {
	if workspaceRoot == "" {
		return "", SourceKindDefault
	}
	checks := []struct {
		rel  string
		kind string
	}{
		{filepath.Join(".agents", "agy-admin.cue"), SourceKindWorkspaceCUE},
		{filepath.Join(".agents", "agy-admin.json"), SourceKindWorkspaceJSON},
		{filepath.Join(".admin", "contracts", "agy", "swarm", "profile.cue"), SourceKindAdminSwarmProfile},
	}
	for _, c := range checks {
		full := filepath.Join(workspaceRoot, c.rel)
		if info, err := os.Stat(full); err == nil && !info.IsDir() {
			return full, c.kind
		}
	}
	return "", SourceKindDefault
}

func resolveCacheDir(artifactDir, explicitCacheDir string) string {
	if strings.TrimSpace(explicitCacheDir) != "" {
		return explicitCacheDir
	}
	if env := strings.TrimSpace(os.Getenv("AGY_ADMIN_CACHE_DIR")); env != "" {
		return env
	}
	if pluginData := strings.TrimSpace(os.Getenv("PLUGIN_DATA")); pluginData != "" {
		return filepath.Join(pluginData, "policy-cache")
	}
	if strings.TrimSpace(artifactDir) != "" {
		return filepath.Join(artifactDir, "scratch", "agy-admin", "policy-cache")
	}
	if xdg := strings.TrimSpace(os.Getenv("XDG_CACHE_HOME")); xdg != "" {
		return filepath.Join(xdg, "agy-admin", "policy-cache")
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		return filepath.Join(home, ".cache", "agy-admin", "policy-cache")
	}
	return filepath.Join(os.TempDir(), "agy-admin-policy-cache")
}

func schemaFingerprint(efs fs.FS) (string, error) {
	h := sha256.New()
	for _, name := range []string{"contracts/agy/swarm_guard.cue", "contracts/agy/manual_schemas.cue"} {
		data, err := fs.ReadFile(efs, name)
		if err != nil {
			return "", fmt.Errorf("read embedded %s: %w", name, err)
		}
		h.Write([]byte(name))
		h.Write([]byte{0})
		h.Write(data)
		h.Write([]byte{0})
	}
	return hex.EncodeToString(h.Sum(nil))[:16], nil
}

func computeCacheKey(schemaHash, sourceKind, sourcePath string, overlayBytes []byte) string {
	h := sha256.New()
	h.Write([]byte("v1|"))
	h.Write([]byte(schemaHash))
	h.Write([]byte("|"))
	h.Write([]byte(sourceKind))
	h.Write([]byte("|"))
	h.Write([]byte(sourcePath))
	h.Write([]byte{0})
	h.Write(overlayBytes)
	return hex.EncodeToString(h.Sum(nil))[:24]
}

// ResolvePolicy resolves and strictly validates the effective guard policy for a
// target workspace using embedded CUE v0.19.0 contracts, with disk caching for
// sub-5ms steady-state hook invocations.
func ResolvePolicy(efs fs.FS, opts ResolveOptions) (ResolvedPolicy, error) {
	workspaceRoot := FindWorkspaceRoot(opts.Cwd, opts.WorkspacePaths)
	sourcePath, sourceKind := discoverOverlay(workspaceRoot)

	var overlayBytes []byte
	if sourcePath != "" {
		var err error
		overlayBytes, err = os.ReadFile(sourcePath)
		if err != nil {
			return ResolvedPolicy{}, fmt.Errorf("read workspace policy %s: %w", sourcePath, err)
		}
	}

	var cacheFile string
	if !opts.DisableCache {
		if sHash, err := schemaFingerprint(efs); err == nil {
			key := computeCacheKey(sHash, sourceKind, sourcePath, overlayBytes)
			cacheFile = filepath.Join(resolveCacheDir(opts.ArtifactDir, opts.CacheDir), key+".json")
			if raw, err := os.ReadFile(cacheFile); err == nil {
				var cached Policy
				if err := decodeStrictPolicyJSON(raw, &cached); err == nil {
					if err := validateCompiledRules(cached); err == nil {
						res := ResolvedPolicy{
							Policy:        cached,
							WorkspaceRoot: workspaceRoot,
							SourcePath:    sourcePath,
							SourceKind:    sourceKind,
							CacheHit:      true,
						}
						if !opts.DisableEnv {
							applyEnvOverrides(&res.Policy)
						}
						return res, nil
					}
				}
			}
		}
	}

	policy, err := evaluatePolicyCUE(efs, sourceKind, sourcePath, overlayBytes)
	if err != nil {
		return ResolvedPolicy{}, err
	}
	if err := validateCompiledRules(policy); err != nil {
		return ResolvedPolicy{}, err
	}

	if cacheFile != "" {
		writeCacheAtomic(cacheFile, policy)
	}

	res := ResolvedPolicy{
		Policy:        policy,
		WorkspaceRoot: workspaceRoot,
		SourcePath:    sourcePath,
		SourceKind:    sourceKind,
		CacheHit:      false,
	}
	if !opts.DisableEnv {
		applyEnvOverrides(&res.Policy)
	}
	return res, nil
}

func evaluatePolicyCUE(efs fs.FS, sourceKind, sourcePath string, overlayBytes []byte) (Policy, error) {
	g, err := guard.LoadEmbeddedContracts(efs, "./contracts/agy")
	if err != nil {
		return Policy{}, fmt.Errorf("load embedded agy contracts: %w", err)
	}
	agyPkg, ok := g.Package("agy")
	if !ok {
		return Policy{}, fmt.Errorf("embedded agy contract package not loaded")
	}
	ctx := g.Context()

	defaultVal := agyPkg.LookupPath(cue.ParsePath("defaultSwarmGuardPolicy"))
	if err := defaultVal.Err(); err != nil {
		return Policy{}, fmt.Errorf("lookup defaultSwarmGuardPolicy: %w", err)
	}

	var resolvedVal cue.Value
	if sourceKind == SourceKindDefault {
		resolvedVal = defaultVal
	} else {
		overlayVal, err := compileOverlayValue(ctx, sourceKind, sourcePath, overlayBytes)
		if err != nil {
			return Policy{}, err
		}
		overlaySchema := agyPkg.LookupPath(cue.ParsePath("#WorkspacePolicyOverlay"))
		if err := overlaySchema.Err(); err != nil {
			return Policy{}, fmt.Errorf("lookup #WorkspacePolicyOverlay: %w", err)
		}
		unifiedOverlay := overlaySchema.Unify(overlayVal)
		if err := unifiedOverlay.Validate(cue.Concrete(true)); err != nil {
			return Policy{}, fmt.Errorf("workspace policy %s failed CUE validation: %w", sourcePath, err)
		}

		harness := ctx.CompileString(`@experiment(functions)
base: _
overlay: _
merged: mergeGuardPolicy(base, overlay)
`, cue.Scope(agyPkg))
		if err := harness.Err(); err != nil {
			return Policy{}, fmt.Errorf("compile mergeGuardPolicy harness: %w", err)
		}
		resolvedVal = harness.
			FillPath(cue.ParsePath("base"), defaultVal).
			FillPath(cue.ParsePath("overlay"), unifiedOverlay).
			LookupPath(cue.ParsePath("merged"))
	}

	if err := resolvedVal.Err(); err != nil {
		return Policy{}, fmt.Errorf("evaluate guard policy: %w", err)
	}
	if err := resolvedVal.Validate(cue.Concrete(true)); err != nil {
		return Policy{}, fmt.Errorf("resolved guard policy is not concrete: %w", err)
	}
	raw, err := resolvedVal.MarshalJSON()
	if err != nil {
		return Policy{}, fmt.Errorf("marshal resolved guard policy: %w", err)
	}
	var policy Policy
	if err := decodeStrictPolicyJSON(raw, &policy); err != nil {
		return Policy{}, err
	}
	return policy, nil
}

func compileOverlayValue(ctx *cue.Context, sourceKind, sourcePath string, raw []byte) (cue.Value, error) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 {
		return cue.Value{}, fmt.Errorf("workspace policy %s is empty", sourcePath)
	}
	switch sourceKind {
	case SourceKindWorkspaceJSON:
		if !json.Valid(trimmed) || trimmed[0] != '{' {
			return cue.Value{}, fmt.Errorf("workspace policy %s must be a valid JSON object", sourcePath)
		}
		v := ctx.CompileBytes(trimmed, cue.Filename(sourcePath))
		if err := v.Err(); err != nil {
			return cue.Value{}, fmt.Errorf("compile %s: %w", sourcePath, err)
		}
		return unwrapOptionalPolicyContainer(v), nil

	case SourceKindWorkspaceCUE:
		v := ctx.CompileBytes(raw, cue.Filename(sourcePath))
		if err := v.Err(); err != nil {
			return cue.Value{}, fmt.Errorf("compile %s: %w", sourcePath, err)
		}
		sub := unwrapOptionalPolicyContainer(v)
		if err := sub.Validate(cue.Concrete(true)); err != nil {
			return cue.Value{}, fmt.Errorf("workspace policy %s is not concrete: %w", sourcePath, err)
		}
		subJSON, err := sub.MarshalJSON()
		if err != nil {
			return cue.Value{}, fmt.Errorf("marshal %s: %w", sourcePath, err)
		}
		return ctx.CompileBytes(subJSON, cue.Filename(sourcePath)), nil

	case SourceKindAdminSwarmProfile:
		v := ctx.CompileBytes(raw, cue.Filename(sourcePath))
		if err := v.Err(); err != nil {
			return cue.Value{}, fmt.Errorf("compile %s: %w", sourcePath, err)
		}
		gp := v.LookupPath(cue.ParsePath("profile.guardPolicy"))
		if !gp.Exists() {
			// Some repositories (e.g. dotfiles, pinnacle-desktop) define toolchain/role
			// metadata in profile.cue without a guardPolicy block; merge an empty overlay
			// so they inherit defaultSwarmGuardPolicy cleanly.
			return ctx.CompileString("{}"), nil
		}
		if err := gp.Err(); err != nil {
			return cue.Value{}, fmt.Errorf("read profile.guardPolicy from %s: %w", sourcePath, err)
		}
		// Materialize concrete JSON so closed-list / package definitions in external
		// profile.cue files project cleanly onto #WorkspacePolicyOverlay.
		if err := gp.Validate(cue.Concrete(true)); err != nil {
			return cue.Value{}, fmt.Errorf("profile.guardPolicy in %s is not concrete: %w", sourcePath, err)
		}
		gpJSON, err := gp.MarshalJSON()
		if err != nil {
			return cue.Value{}, fmt.Errorf("marshal profile.guardPolicy from %s: %w", sourcePath, err)
		}
		return ctx.CompileBytes(gpJSON, cue.Filename(sourcePath+":profile.guardPolicy")), nil

	default:
		return cue.Value{}, fmt.Errorf("unsupported policy source kind %q", sourceKind)
	}
}

func unwrapOptionalPolicyContainer(v cue.Value) cue.Value {
	for _, key := range []string{"guardPolicy", "policy"} {
		if sub := v.LookupPath(cue.ParsePath(key)); sub.Exists() {
			return sub
		}
	}
	return v
}

func decodeStrictPolicyJSON(raw []byte, dst *Policy) error {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		return fmt.Errorf("decode guard policy JSON: %w", err)
	}
	if dst.BlockedModels == nil {
		dst.BlockedModels = []string{}
	}
	if dst.BlockedRoles == nil {
		dst.BlockedRoles = []string{}
	}
	if dst.BlockedCommands == nil {
		dst.BlockedCommands = []CommandRule{}
	}
	return nil
}

func validateCompiledRules(p Policy) error {
	for _, rule := range p.BlockedCommands {
		pattern := rule.Pattern
		if !rule.CaseSensitive {
			pattern = "(?i)" + pattern
		}
		if _, err := regexp.Compile(pattern); err != nil {
			return fmt.Errorf("invalid regex in blockedCommands rule %q: %w", rule.ID, err)
		}
	}
	return nil
}

func writeCacheAtomic(cacheFile string, p Policy) {
	dir := filepath.Dir(cacheFile)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return
	}
	raw, err := json.Marshal(p)
	if err != nil {
		return
	}
	tmp, err := os.CreateTemp(dir, ".policy-*.tmp")
	if err != nil {
		return
	}
	tmpPath := tmp.Name()
	if _, err := tmp.Write(raw); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpPath)
		return
	}
	if err := tmp.Chmod(0o600); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpPath)
		return
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpPath)
		return
	}
	if err := os.Rename(tmpPath, cacheFile); err != nil {
		_ = os.Remove(tmpPath)
	}
}

func applyEnvOverrides(p *Policy) {
	if raw, ok := os.LookupEnv("AGY_BLOCKED_MODELS"); ok {
		p.BlockedModels = splitCSVTokens(raw)
	}
	if raw, ok := os.LookupEnv("AGY_BLOCKED_ROLES"); ok {
		p.BlockedRoles = splitCSVTokens(raw)
	}
	if v, ok := envInt("AGY_MAX_WORKER_STEPS", 1, 200); ok {
		p.MaxTurnInvocations = v
	}
	if v, ok := envInt("AGY_MAX_SWARM_STEPS", 1, 500); ok {
		p.MaxSwarmSteps = v
	}
	if v, ok := envInt("AGY_MAX_SUBAGENTS", 1, 32); ok {
		p.MaxSubagents = v
	}
	if v, ok := envInt("AGY_MAX_READ_LINES", 50, 800); ok {
		p.MaxReadLines = v
	}
	if v, ok := envInt("AGY_LARGE_FILE_BYTES", 4096, 1048576); ok {
		p.LargeFileBytes = v
	}
	if raw := strings.TrimSpace(strings.ToLower(os.Getenv("AGY_GDRIVE_MODE"))); raw == "readonly-only" || raw == "unrestricted" {
		p.GdriveMode = raw
	}
	if raw, ok := os.LookupEnv("AGY_DOTFILES_GUARD"); ok {
		switch strings.TrimSpace(strings.ToLower(raw)) {
		case "0", "false", "no", "off":
			p.DotfilesGuard = false
		case "1", "true", "yes", "on":
			p.DotfilesGuard = true
		}
	}
	if raw, ok := os.LookupEnv("AGY_WORKFLOW_GATE"); ok {
		switch strings.TrimSpace(strings.ToLower(raw)) {
		case "0", "false", "no", "off":
			p.EnableWorkflowGate = false
		case "1", "true", "yes", "on":
			p.EnableWorkflowGate = true
		}
	}
}

func splitCSVTokens(raw string) []string {
	parts := strings.Split(raw, ",")
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if tok := strings.TrimSpace(strings.ToLower(part)); tok != "" {
			out = append(out, tok)
		}
	}
	return out
}

func envInt(name string, minVal, maxVal int) (int, bool) {
	raw := strings.TrimSpace(os.Getenv(name))
	if raw == "" {
		return 0, false
	}
	v, err := strconv.Atoi(raw)
	if err != nil {
		return 0, false
	}
	if v < minVal {
		v = minVal
	}
	if v > maxVal {
		v = maxVal
	}
	return v, true
}
