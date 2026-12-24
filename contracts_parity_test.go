// contracts_parity_test.go
//
// Runtime parity harness verifying that `cuelang.org/go v0.18.1` loads and
// evaluates the embedded CUE module directly via native `load.Config.FS`
// (`pkg/guard/loader.go`) identically to `cue vet -c ./...`.
package contracts_test

import (
	"embed"
	"testing"

	"cuelang.org/go/cue"
	"github.com/agy-admin/agy-admin-go/pkg/guard"
)

//go:embed cue.mod/module.cue cue.mod/gen/otel_semconv/*.cue integrity.cue semconv/model/manifest.yaml semconv/templates/registry/cue/weaver.yaml contracts/*.cue contracts/common/*.cue contracts/agy/*.cue
var contractFS embed.FS

func TestLoadConfigFSParity(t *testing.T) {
	g, err := guard.LoadEmbeddedContracts(contractFS, ".", "./contracts", "./contracts/common", "./contracts/agy")
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts: %v", err)
	}
	for _, name := range []string{"integrity", "contracts", "common", "agy"} {
		t.Run(name, func(t *testing.T) {
			val, ok := g.Package(name)
			if !ok {
				t.Fatalf("missing loaded package %q", name)
			}
			if err := val.Validate(cue.Concrete(true)); err != nil {
				t.Fatalf("validate %s failed: %v", name, err)
			}
		})
	}
}

func TestExecuteToolSpanParity(t *testing.T) {
	g, err := guard.LoadEmbeddedContracts(contractFS, "./contracts/agy")
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts: %v", err)
	}
	val, ok := g.Package("agy")
	if !ok {
		t.Fatalf("missing package agy")
	}

	spanDef := val.LookupPath(cue.ParsePath("#ExecuteToolSpan"))
	if err := spanDef.Err(); err != nil {
		t.Fatalf("lookup #ExecuteToolSpan: %v", err)
	}

	ctx := g.Context()

	t.Run("valid_fixture", func(t *testing.T) {
		fixture := ctx.CompileString(`{
			attributes: {
				"gen_ai.tool.name": "git_status"
			}
		}`)
		res := spanDef.Unify(fixture)
		if err := res.Validate(cue.Concrete(true)); err != nil {
			t.Fatalf("expected valid fixture to pass, got: %v", err)
		}
	})

	t.Run("redaction_leak_fixture", func(t *testing.T) {
		fixture := ctx.CompileString(`{
			attributes: {
				"gen_ai.tool.name": "git_status"
				"gen_ai.prompt":    "secret"
			}
		}`)
		res := spanDef.Unify(fixture)
		if err := res.Validate(cue.Concrete(true)); err == nil {
			t.Fatalf("expected redaction-leak fixture to fail validation, got nil error")
		}
	})
}

func TestWeaverBridgeContracts(t *testing.T) {
	g, err := guard.LoadEmbeddedContracts(contractFS, "./contracts/common")
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts: %v", err)
	}

	t.Run("valid_request", func(t *testing.T) {
		inc := true
		req := guard.WeaverBridgeRequest{
			RegistryDir:         "./semconv/model",
			PackageOutDir:       "./semconv/dist",
			ResolvedRegistryURI: "resolved.yaml",
			IncludeUnreferenced: &inc,
			Templates: []guard.TemplateTarget{
				{
					Name:        "cue",
					TemplateDir: "./semconv/templates",
					OutputDir:   "./cue.mod/gen/otel_semconv",
					Target:      "cue",
				},
			},
		}
		if err := g.ValidateWeaverRequest(req); err != nil {
			t.Fatalf("expected valid request to pass, got: %v", err)
		}
	})

	t.Run("invalid_request_empty_registry_dir", func(t *testing.T) {
		req := guard.WeaverBridgeRequest{
			RegistryDir:   "",
			PackageOutDir: "./semconv/dist",
		}
		if err := g.ValidateWeaverRequest(req); err == nil {
			t.Fatalf("expected empty registry_dir to fail validation, got nil error")
		}
	})

	t.Run("valid_response", func(t *testing.T) {
		zero := 0
		resp := guard.WeaverBridgeResponse{
			OK:            true,
			PackageOutDir: "./semconv/dist",
			Steps: []guard.StepResult{
				{
					Step:     "check",
					OK:       true,
					ExitCode: &zero,
					Stdout:   "",
					Stderr:   "",
				},
			},
		}
		if err := g.ValidateWeaverResponse(resp); err != nil {
			t.Fatalf("expected valid response to pass, got: %v", err)
		}
	})
}
