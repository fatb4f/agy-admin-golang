// contracts_parity_test.go
//
// Runtime parity harness verifying that `cuelang.org/go v0.18.1` evaluates
// the embedded CUE module (`cue.mod/module.cue`, `cue.mod/gen/otel_semconv/...`,
// and `contracts/...`) identically to `cue vet -c ./contracts/...`.
package contracts_test

import (
	"embed"
	"io/fs"
	"path/filepath"
	"testing"

	"cuelang.org/go/cue"
	"cuelang.org/go/cue/cuecontext"
	"cuelang.org/go/cue/load"
)

//go:embed cue.mod/module.cue cue.mod/gen/otel_semconv/*.cue contracts/*.cue contracts/common/*.cue contracts/agy/*.cue
var contractFS embed.FS

func buildOverlay(t *testing.T, root string) map[string]load.Source {
	t.Helper()
	overlay := make(map[string]load.Source)
	err := fs.WalkDir(contractFS, ".", func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		b, err := contractFS.ReadFile(p)
		if err != nil {
			return err
		}
		overlay[filepath.Join(root, filepath.FromSlash(p))] = load.FromBytes(b)
		return nil
	})
	if err != nil {
		t.Fatalf("walk embed.FS: %v", err)
	}
	return overlay
}

func loadPkg(t *testing.T, ctx *cue.Context, pkg string) cue.Value {
	t.Helper()
	root := t.TempDir()
	cfg := &load.Config{
		Dir:        root,
		ModuleRoot: root,
		Overlay:    buildOverlay(t, root),
	}
	insts := load.Instances([]string{pkg}, cfg)
	if len(insts) != 1 || insts[0].Err != nil {
		t.Fatalf("load instances for %s failed: %+v", pkg, insts[0].Err)
	}
	val := ctx.BuildInstance(insts[0])
	if err := val.Err(); err != nil {
		t.Fatalf("build instance for %s failed: %v", pkg, err)
	}
	return val
}

func TestContractsPackagesParity(t *testing.T) {
	ctx := cuecontext.New()
	for _, pkg := range []string{"./contracts", "./contracts/common", "./contracts/agy"} {
		t.Run(pkg, func(t *testing.T) {
			val := loadPkg(t, ctx, pkg)
			if err := val.Validate(cue.Concrete(true)); err != nil {
				t.Fatalf("validate %s failed: %v", pkg, err)
			}
		})
	}
}

func TestExecuteToolSpanParity(t *testing.T) {
	ctx := cuecontext.New()
	val := loadPkg(t, ctx, "./contracts/agy")

	spanDef := val.LookupPath(cue.ParsePath("#ExecuteToolSpan"))
	if err := spanDef.Err(); err != nil {
		t.Fatalf("lookup #ExecuteToolSpan: %v", err)
	}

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
