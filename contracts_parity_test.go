// contracts_parity_test.go
//
// Runtime parity harness verifying that `cuelang.org/go v0.18.1` loads and
// evaluates the embedded CUE module directly via native `load.Config.FS`
// (`pkg/guard/loader.go`) identically to `cue vet -c ./...`.
package contracts_test

import (
	"bytes"
	"embed"
	"encoding/json"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"cuelang.org/go/cue"
	"github.com/agy-admin/agy-admin-go/pkg/guard"
)

//go:embed cue.mod integrity.cue semconv/model/manifest.yaml semconv/templates/registry/cue/weaver.yaml contracts/*.cue contracts/common/*.cue contracts/agy/*.cue contracts/tree/*.cue contracts/worktree/*.cue
var contractFS embed.FS

func TestLoadConfigFSParity(t *testing.T) {
	g, err := guard.LoadEmbeddedContracts(contractFS, ".", "./contracts", "./contracts/common", "./contracts/agy", "./contracts/tree", "./contracts/worktree")
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts: %v", err)
	}
	for _, name := range []string{"integrity", "contracts", "common", "agy", "tree", "worktree"} {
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

	t.Run("default_bridge_request_wires_policy_dirs", func(t *testing.T) {
		commonPkg, ok := g.Package("common")
		if !ok {
			t.Fatalf("missing package common")
		}
		reqVal := commonPkg.LookupPath(cue.ParsePath("defaultBridgeRequest"))
		if err := reqVal.Validate(cue.Concrete(true)); err != nil {
			t.Fatalf("defaultBridgeRequest invalid: %v", err)
		}
		policyDirs := reqVal.LookupPath(cue.ParsePath("policy_dirs"))
		iter, err := policyDirs.List()
		if err != nil {
			t.Fatalf("policy_dirs list error: %v", err)
		}
		var found bool
		for iter.Next() {
			s, err := iter.Value().String()
			if err != nil {
				t.Fatalf("policy_dirs element not string: %v", err)
			}
			if s == "./upstream/opentelemetry-weaver-packages/policies/check" {
				found = true
			}
		}
		if !found {
			t.Fatalf("expected defaultBridgeRequest.policy_dirs to include ./upstream/opentelemetry-weaver-packages/policies/check")
		}
	})

	t.Run("policy_dirs_exist_with_rego_policies", func(t *testing.T) {
		commonPkg, ok := g.Package("common")
		if !ok {
			t.Fatalf("missing package common")
		}
		reqVal := commonPkg.LookupPath(cue.ParsePath("defaultBridgeRequest"))
		if err := reqVal.Validate(cue.Concrete(true)); err != nil {
			t.Fatalf("defaultBridgeRequest invalid: %v", err)
		}
		policyDirs := reqVal.LookupPath(cue.ParsePath("policy_dirs"))
		iter, err := policyDirs.List()
		if err != nil {
			t.Fatalf("policy_dirs list error: %v", err)
		}
		var dirCount, regoCount int
		for iter.Next() {
			dir, err := iter.Value().String()
			if err != nil {
				t.Fatalf("policy_dirs element not string: %v", err)
			}
			dirCount++
			info, err := os.Stat(dir)
			if err != nil {
				t.Fatalf("policy_dir %q missing or unreadable: %v", dir, err)
			}
			if !info.IsDir() {
				t.Fatalf("policy_dir %q is not a directory", dir)
			}
			if err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, walkErr error) error {
				if walkErr != nil {
					return walkErr
				}
				if !d.IsDir() && strings.HasSuffix(d.Name(), ".rego") {
					regoCount++
				}
				return nil
			}); err != nil {
				t.Fatalf("walk policy_dir %q: %v", dir, err)
			}
		}
		if dirCount == 0 {
			t.Fatalf("expected at least one policy_dir in defaultBridgeRequest")
		}
		if regoCount < 13 {
			t.Fatalf("expected at least 13 .rego files across policy_dirs, found %d", regoCount)
		}
	})
}

func TestLiveRepoTreeSnapshotParity(t *testing.T) {
	type treeEntryJSON struct {
		Path string `json:"path"`
		Kind string `json:"kind"`
	}
	type treeSnapshotJSON struct {
		Repo         string          `json:"repo"`
		Ref          string          `json:"ref"`
		CommitOID    string          `json:"commitOID"`
		Entries      []treeEntryJSON `json:"entries"`
		Untracked    []string        `json:"untracked"`
		IgnoredDirty []string        `json:"ignoredDirty"`
	}

	g, err := guard.LoadEmbeddedContracts(contractFS, "./contracts/tree")
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts: %v", err)
	}
	treePkg, ok := g.Package("tree")
	if !ok {
		t.Fatalf("missing package tree")
	}
	ctx := g.Context()

	defaultPolicy := treePkg.LookupPath(cue.ParsePath("defaultAgyTreePolicy"))
	if err := defaultPolicy.Err(); err != nil {
		t.Fatalf("lookup defaultAgyTreePolicy: %v", err)
	}
	harness := ctx.CompileString(`@experiment(functions)
snap: _
policy: _
result: validateTree(snap, policy)
`, cue.Scope(treePkg))
	if err := harness.Err(); err != nil {
		t.Fatalf("compile validateTree harness: %v", err)
	}

	evalSnap := func(t *testing.T, snap treeSnapshotJSON) (bool, []string) {
		t.Helper()
		raw, err := json.Marshal(snap)
		if err != nil {
			t.Fatalf("marshal snapshot: %v", err)
		}
		snapVal := ctx.CompileBytes(raw)
		if err := snapVal.Err(); err != nil {
			t.Fatalf("compile snapshot json: %v", err)
		}
		res := harness.
			FillPath(cue.ParsePath("snap"), snapVal).
			FillPath(cue.ParsePath("policy"), defaultPolicy).
			LookupPath(cue.ParsePath("result"))
		if err := res.Err(); err != nil {
			t.Fatalf("validateTree error: %v", err)
		}
		verdictOK, err := res.LookupPath(cue.ParsePath("ok")).Bool()
		if err != nil {
			t.Fatalf("read ok bool: %v", err)
		}
		iter, err := res.LookupPath(cue.ParsePath("violations")).List()
		if err != nil {
			t.Fatalf("read violations list: %v", err)
		}
		var violations []string
		for iter.Next() {
			s, err := iter.Value().String()
			if err != nil {
				t.Fatalf("violation element not string: %v", err)
			}
			violations = append(violations, s)
		}
		return verdictOK, violations
	}

	lsOut, err := exec.Command("git", "ls-files", "-z").Output()
	if err != nil {
		t.Fatalf("git ls-files -z: %v", err)
	}
	headOut, err := exec.Command("git", "rev-parse", "HEAD").Output()
	if err != nil {
		t.Fatalf("git rev-parse HEAD: %v", err)
	}
	commitOID := strings.TrimSpace(string(headOut))

	var entries []treeEntryJSON
	for _, rawPath := range bytes.Split(lsOut, []byte{0}) {
		if len(rawPath) == 0 {
			continue
		}
		entries = append(entries, treeEntryJSON{
			Path: string(rawPath),
			Kind: "file",
		})
	}
	if len(entries) == 0 {
		t.Fatalf("expected non-empty git ls-files output")
	}

	baseSnap := treeSnapshotJSON{
		Repo:         "https://github.com/fatb4f/agy-admin-golang.git",
		Ref:          "refs/heads/main",
		CommitOID:    commitOID,
		Entries:      entries,
		Untracked:    []string{},
		IgnoredDirty: []string{},
	}

	verdictOK, violations := evalSnap(t, baseSnap)
	if !verdictOK || len(violations) != 0 {
		t.Fatalf("live repo snapshot rejected: ok=%v violations=%v", verdictOK, violations)
	}

	withExtra := func(extra ...treeEntryJSON) treeSnapshotJSON {
		cp := baseSnap
		cp.Entries = append(append([]treeEntryJSON(nil), baseSnap.Entries...), extra...)
		return cp
	}

	t.Run("allows_envrc_and_lowercase_docs", func(t *testing.T) {
		snap := treeSnapshotJSON{
			Repo:      baseSnap.Repo,
			Ref:       baseSnap.Ref,
			CommitOID: baseSnap.CommitOID,
			Entries: []treeEntryJSON{
				{Path: ".envrc", Kind: "file"},
				{Path: ".gitattributes", Kind: "file"},
				{Path: "agents.md", Kind: "file"},
				{Path: "readme.md", Kind: "file"},
				{Path: "control-theory-blueprint.md", Kind: "file"},
				{Path: "tools.go", Kind: "file"},
				{Path: "semconv/model/agy.yaml", Kind: "file"},
			},
			Untracked:    []string{},
			IgnoredDirty: []string{},
		}
		ok, viols := evalSnap(t, snap)
		if !ok || len(viols) != 0 {
			t.Fatalf("expected allowed root docs and .envrc to pass, got ok=%v violations=%v", ok, viols)
		}
	})

	t.Run("rejects_dotenv_exact", func(t *testing.T) {
		ok, viols := evalSnap(t, withExtra(treeEntryJSON{Path: ".env", Kind: "file"}))
		if ok || len(viols) == 0 {
			t.Fatalf("expected .env to be rejected, got ok=%v violations=%v", ok, viols)
		}
	})

	t.Run("rejects_dotenv_suffix", func(t *testing.T) {
		for _, p := range []string{".env.local", "pkg/.env.prod"} {
			ok, viols := evalSnap(t, withExtra(treeEntryJSON{Path: p, Kind: "file"}))
			if ok || len(viols) == 0 {
				t.Fatalf("expected %q to be rejected, got ok=%v violations=%v", p, ok, viols)
			}
		}
	})

	t.Run("rejects_dotenv_dir", func(t *testing.T) {
		ok, viols := evalSnap(t, withExtra(treeEntryJSON{Path: ".env/creds", Kind: "file"}))
		if ok || len(viols) == 0 {
			t.Fatalf("expected .env/creds to be rejected, got ok=%v violations=%v", ok, viols)
		}
	})

	t.Run("rejects_uppercase_agents_md", func(t *testing.T) {
		ok, viols := evalSnap(t, withExtra(treeEntryJSON{Path: "AGENTS.md", Kind: "file"}))
		if ok || len(viols) == 0 {
			t.Fatalf("expected AGENTS.md to be rejected, got ok=%v violations=%v", ok, viols)
		}
	})

	t.Run("rejects_untracked_file", func(t *testing.T) {
		cp := baseSnap
		cp.Untracked = []string{"scratch.txt"}
		ok, viols := evalSnap(t, cp)
		if ok || len(viols) == 0 {
			t.Fatalf("expected untracked file to be rejected, got ok=%v violations=%v", ok, viols)
		}
	})

	t.Run("rejects_ignored_dirty_file", func(t *testing.T) {
		cp := baseSnap
		cp.IgnoredDirty = []string{"semconv/dist/resolved.yaml"}
		ok, viols := evalSnap(t, cp)
		if ok || len(viols) == 0 {
			t.Fatalf("expected ignored dirty file to be rejected, got ok=%v violations=%v", ok, viols)
		}
	})
}

func TestTreeAndWorktreeSeedParity(t *testing.T) {
	g, err := guard.LoadEmbeddedContracts(contractFS, "./contracts/tree", "./contracts/worktree")
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts: %v", err)
	}
	treePkg, ok := g.Package("tree")
	if !ok {
		t.Fatalf("missing package tree")
	}
	wtPkg, ok := g.Package("worktree")
	if !ok {
		t.Fatalf("missing package worktree")
	}
	ctx := g.Context()

	defaultPolicy := treePkg.LookupPath(cue.ParsePath("defaultAgyTreePolicy"))
	if err := defaultPolicy.Err(); err != nil {
		t.Fatalf("lookup defaultAgyTreePolicy: %v", err)
	}
	harness := ctx.CompileString(`@experiment(functions)
seed: _
policy: _
result: admitSeed(seed, policy)
`, cue.Scope(wtPkg))
	if err := harness.Err(); err != nil {
		t.Fatalf("compile admitSeed harness: %v", err)
	}

	const sampleCommit = "596d7b37ce9a49181bf9079a7913a83f6ead2798"
	const sampleDigest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

	checkAdmit := func(t *testing.T, seedSrc string, wantAdmitted bool) {
		t.Helper()
		seedVal := ctx.CompileString(seedSrc)
		if err := seedVal.Err(); err != nil {
			t.Fatalf("compile seed fixture: %v", err)
		}
		res := harness.
			FillPath(cue.ParsePath("seed"), seedVal).
			FillPath(cue.ParsePath("policy"), defaultPolicy).
			LookupPath(cue.ParsePath("result"))
		if err := res.Err(); err != nil {
			t.Fatalf("admitSeed error: %v", err)
		}
		got, err := res.LookupPath(cue.ParsePath("admitted")).Bool()
		if err != nil {
			t.Fatalf("read admitted bool: %v", err)
		}
		if got != wantAdmitted {
			t.Fatalf("admitted=%v, want %v (result: %v)", got, wantAdmitted, res)
		}
	}

	t.Run("valid_locked_integration_seed", func(t *testing.T) {
		checkAdmit(t, `{
			seedId: "seed-int-main"
			conversation: {conversationId: "c1", surface: "desktop", promptDigest: "`+sampleDigest+`"}
			repository: "https://github.com/fatb4f/agy-admin-golang.git"
			baseRef: "refs/heads/main"
			baseCommit: "`+sampleCommit+`"
			targetRole: "integration"
			targetBranch: "integration/main"
			worktreePath: "/srv/worktrees/integration-main"
			locked: true
			storage: "filesystem"
			treeSnapshot: {
				repo: "https://github.com/fatb4f/agy-admin-golang.git"
				ref: "refs/heads/main"
				commitOID: "`+sampleCommit+`"
				entries: [{path: "contracts/worktree/worktree.cue", kind: "file"}]
			}
		}`, true)
	})

	t.Run("unlocked_integration_rejected", func(t *testing.T) {
		checkAdmit(t, `{
			seedId: "seed-int-unlocked"
			conversation: {conversationId: "c2", surface: "cli", promptDigest: "`+sampleDigest+`"}
			repository: "https://github.com/fatb4f/agy-admin-golang.git"
			baseRef: "refs/heads/main"
			baseCommit: "`+sampleCommit+`"
			targetRole: "integration"
			targetBranch: "integration/main"
			worktreePath: "/srv/worktrees/integration-main"
			locked: false
			storage: "filesystem"
			treeSnapshot: {
				repo: "https://github.com/fatb4f/agy-admin-golang.git"
				ref: "refs/heads/main"
				commitOID: "`+sampleCommit+`"
				entries: [{path: "go.mod", kind: "file"}]
			}
		}`, false)
	})

	t.Run("commit_pin_mismatch_rejected", func(t *testing.T) {
		checkAdmit(t, `{
			seedId: "seed-pin-bad"
			conversation: {conversationId: "c3", surface: "cli", promptDigest: "`+sampleDigest+`"}
			repository: "https://github.com/fatb4f/agy-admin-golang.git"
			baseRef: "refs/heads/main"
			baseCommit: "1111111111111111111111111111111111111111"
			targetRole: "feature"
			targetBranch: "feat/seed-pipeline-contracts"
			worktreePath: "/srv/worktrees/feat-seed"
			locked: false
			storage: "memory"
			treeSnapshot: {
				repo: "https://github.com/fatb4f/agy-admin-golang.git"
				ref: "refs/heads/main"
				commitOID: "`+sampleCommit+`"
				entries: [{path: "go.mod", kind: "file"}]
			}
		}`, false)
	})

	t.Run("disallowed_root_rejected", func(t *testing.T) {
		checkAdmit(t, `{
			seedId: "seed-bad-root"
			conversation: {conversationId: "c4", surface: "desktop", promptDigest: "`+sampleDigest+`"}
			repository: "https://github.com/fatb4f/agy-admin-golang.git"
			baseRef: "refs/heads/main"
			baseCommit: "`+sampleCommit+`"
			targetRole: "feature"
			targetBranch: "feat/seed-pipeline-contracts"
			worktreePath: "/srv/worktrees/feat-seed"
			locked: false
			storage: "filesystem"
			treeSnapshot: {
				repo: "https://github.com/fatb4f/agy-admin-golang.git"
				ref: "refs/heads/main"
				commitOID: "`+sampleCommit+`"
				entries: [{path: "tmp/leak.txt", kind: "file"}]
			}
		}`, false)
	})

	t.Run("promotion_gate_enforces_integration_main_head", func(t *testing.T) {
		gateDef := wtPkg.LookupPath(cue.ParsePath("#IntegrationPromotionGate"))
		valid := ctx.CompileString(`{
			sourceBranch: "feat/seed-pipeline-contracts"
			integrationBranch: "integration/main"
			integrationWorktreeLocked: true
			targetBaseBranch: "main"
			prHeadBranch: "integration/main"
			prDraft: true
			mergeStrategy: "no-ff"
			checksPassed: true
		}`)
		if err := gateDef.Unify(valid).Validate(cue.Concrete(true)); err != nil {
			t.Fatalf("expected valid promotion gate to pass, got: %v", err)
		}
		badHead := ctx.CompileString(`{
			sourceBranch: "feat/seed-pipeline-contracts"
			integrationBranch: "integration/main"
			integrationWorktreeLocked: true
			targetBaseBranch: "main"
			prHeadBranch: "feat/seed-pipeline-contracts"
			prDraft: true
			mergeStrategy: "no-ff"
			checksPassed: true
		}`)
		if err := gateDef.Unify(badHead).Validate(cue.Concrete(true)); err == nil {
			t.Fatalf("expected feature branch as prHeadBranch to fail validation")
		}
	})

	t.Run("worktree_seed_span_enforces_redaction", func(t *testing.T) {
		spanDef := wtPkg.LookupPath(cue.ParsePath("#WorktreeSeedSpan"))
		valid := ctx.CompileString(`{
			spanName: "agy.worktree.seed seed-int-main"
			attributes: {
				"agy.surface": "desktop"
				"agy.conversation.id": "c1"
				"agy.conversation.prompt_digest": "` + sampleDigest + `"
				"agy.worktree.seed_id": "seed-int-main"
				"agy.worktree.role": "integration"
				"agy.worktree.branch": "integration/main"
				"agy.worktree.base_commit": "` + sampleCommit + `"
				"agy.worktree.locked": true
			}
		}`)
		if err := spanDef.Unify(valid).Validate(cue.Concrete(true)); err != nil {
			t.Fatalf("expected valid worktree seed span to pass, got: %v", err)
		}
		leaky := ctx.CompileString(`{
			spanName: "agy.worktree.seed seed-int-main"
			attributes: {
				"agy.surface": "desktop"
				"agy.conversation.id": "c1"
				"agy.conversation.prompt_digest": "` + sampleDigest + `"
				"agy.worktree.seed_id": "seed-int-main"
				"agy.worktree.role": "integration"
				"agy.worktree.branch": "integration/main"
				"agy.worktree.base_commit": "` + sampleCommit + `"
				"agy.worktree.locked": true
				"gen_ai.prompt": "secret raw prompt"
			}
		}`)
		if err := spanDef.Unify(leaky).Validate(cue.Concrete(true)); err == nil {
			t.Fatalf("expected redaction-leak worktree seed span to fail validation")
		}
	})
}
