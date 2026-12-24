package guard

import (
	"fmt"
	"io/fs"

	"cuelang.org/go/cue"
	"cuelang.org/go/cue/cuecontext"
	"cuelang.org/go/cue/load"
)

type Guard struct {
	ctx  *cue.Context
	pkgs map[string]cue.Value
}

// LoadEmbeddedContracts loads embedded CUE packages directly via load.Config.FS
// (cuelang.org/go v0.18.1). FS and Overlay are mutually exclusive.
func LoadEmbeddedContracts(efs fs.FS, pkgPaths ...string) (*Guard, error) {
	cfg := &load.Config{
		Dir:        ".",
		ModuleRoot: ".",
		FS:         efs,
	}

	insts := load.Instances(pkgPaths, cfg)
	ctx := cuecontext.New()
	pkgs := make(map[string]cue.Value, len(insts))

	for _, inst := range insts {
		if inst.Err != nil {
			return nil, fmt.Errorf("load instance %s: %w", inst.ImportPath, inst.Err)
		}
		val := ctx.BuildInstance(inst)
		if err := val.Err(); err != nil {
			return nil, fmt.Errorf("build instance %s: %w", inst.ImportPath, err)
		}
		pkgs[inst.PkgName] = val
	}

	return &Guard{ctx: ctx, pkgs: pkgs}, nil
}

// Context returns the underlying CUE evaluation context.
func (g *Guard) Context() *cue.Context {
	return g.ctx
}

// Package returns the pre-compiled cue.Value for a loaded package name.
func (g *Guard) Package(name string) (cue.Value, bool) {
	v, ok := g.pkgs[name]
	return v, ok
}
