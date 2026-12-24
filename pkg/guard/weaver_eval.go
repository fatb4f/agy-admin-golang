package guard

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os/exec"
	"path/filepath"

	"cuelang.org/go/cue"
)

// TemplateTarget matches #TemplateTarget in contracts/common/weaver_bridge.cue
// and scripts/weaver_resolve_and_check.rs 1:1.
type TemplateTarget struct {
	Name        string `json:"name"`
	TemplateDir string `json:"template_dir"`
	OutputDir   string `json:"output_dir"`
	Target      string `json:"target"`
}

// WeaverBridgeRequest matches #WeaverBridgeRequest in contracts/common/weaver_bridge.cue.
type WeaverBridgeRequest struct {
	RegistryDir         string           `json:"registry_dir"`
	PackageOutDir       string           `json:"package_out_dir"`
	PolicyDirs          []string         `json:"policy_dirs,omitempty"`
	Templates           []TemplateTarget `json:"templates,omitempty"`
	WeaverBin           string           `json:"weaver_bin,omitempty"`
	ResolvedRegistryURI string           `json:"resolved_registry_uri,omitempty"`
	IncludeUnreferenced *bool            `json:"include_unreferenced,omitempty"`
	GenerateFromPackage *bool            `json:"generate_from_package,omitempty"`
	SkipPackage         *bool            `json:"skip_package,omitempty"`
}

// StepResult matches #StepResult in contracts/common/weaver_bridge.cue.
type StepResult struct {
	Step     string `json:"step"`
	OK       bool   `json:"ok"`
	ExitCode *int   `json:"exit_code"`
	Stdout   string `json:"stdout"`
	Stderr   string `json:"stderr"`
}

// WeaverBridgeResponse matches #WeaverBridgeResponse in contracts/common/weaver_bridge.cue.
type WeaverBridgeResponse struct {
	OK            bool         `json:"ok"`
	PackageOutDir string       `json:"package_out_dir"`
	Steps         []StepResult `json:"steps"`
	Error         string       `json:"error,omitempty"`
}

// ValidateWeaverRequest checks req against common.#WeaverBridgeRequest.
func (g *Guard) ValidateWeaverRequest(req WeaverBridgeRequest) error {
	commonPkg, ok := g.pkgs["common"]
	if !ok {
		return fmt.Errorf("common contract package not loaded")
	}
	schema := commonPkg.LookupPath(cue.ParsePath("#WeaverBridgeRequest"))
	if err := schema.Err(); err != nil {
		return fmt.Errorf("lookup #WeaverBridgeRequest: %w", err)
	}
	raw, err := json.Marshal(req)
	if err != nil {
		return fmt.Errorf("marshal WeaverBridgeRequest: %w", err)
	}
	unified := schema.Unify(g.ctx.CompileBytes(raw))
	if err := unified.Validate(cue.Concrete(true)); err != nil {
		return fmt.Errorf("invalid WeaverBridgeRequest: %w", err)
	}
	return nil
}

// ValidateWeaverResponse checks resp against common.#WeaverBridgeResponse.
func (g *Guard) ValidateWeaverResponse(resp WeaverBridgeResponse) error {
	commonPkg, ok := g.pkgs["common"]
	if !ok {
		return fmt.Errorf("common contract package not loaded")
	}
	schema := commonPkg.LookupPath(cue.ParsePath("#WeaverBridgeResponse"))
	if err := schema.Err(); err != nil {
		return fmt.Errorf("lookup #WeaverBridgeResponse: %w", err)
	}
	raw, err := json.Marshal(resp)
	if err != nil {
		return fmt.Errorf("marshal WeaverBridgeResponse: %w", err)
	}
	unified := schema.Unify(g.ctx.CompileBytes(raw))
	if err := unified.Validate(cue.Concrete(true)); err != nil {
		return fmt.Errorf("weaver response failed contract validation: %w", err)
	}
	return nil
}

// EvalWeaverBridge validates req against #WeaverBridgeRequest, executes the
// RFC 3502 `cargo +nightly -Zscript` bridge, and validates stdout JSON
// against #WeaverBridgeResponse.
func (g *Guard) EvalWeaverBridge(
	ctx context.Context,
	scriptsDir string,
	req WeaverBridgeRequest,
) (*WeaverBridgeResponse, error) {
	if err := g.ValidateWeaverRequest(req); err != nil {
		return nil, err
	}

	reqJSON, err := json.Marshal(req)
	if err != nil {
		return nil, fmt.Errorf("marshal request: %w", err)
	}

	scriptPath := filepath.Join(scriptsDir, "weaver_resolve_and_check.rs")
	cmd := exec.CommandContext(ctx, "cargo", "+nightly", "-Zscript", scriptPath)
	cmd.Stdin = bytes.NewReader(reqJSON)

	var outBuf, errBuf bytes.Buffer
	cmd.Stdout = &outBuf
	cmd.Stderr = &errBuf

	runErr := cmd.Run()

	var resp WeaverBridgeResponse
	if err := json.Unmarshal(outBuf.Bytes(), &resp); err != nil {
		if runErr != nil {
			return nil, fmt.Errorf("run cargo -Zscript %s: %w (stderr: %s)", scriptPath, runErr, errBuf.String())
		}
		return nil, fmt.Errorf("decode weaver bridge response: %w", err)
	}

	if err := g.ValidateWeaverResponse(resp); err != nil {
		return &resp, err
	}
	if runErr != nil || !resp.OK {
		return &resp, fmt.Errorf("weaver bridge failed: %s (runErr: %v)", resp.Error, runErr)
	}

	return &resp, nil
}
