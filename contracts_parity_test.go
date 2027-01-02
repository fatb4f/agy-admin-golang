// contracts_parity_test.go
//
// Runtime parity harness verifying that `cuelang.org/go` (pinned CUE-edge v0.19.0) loads and
// evaluates the embedded CUE module directly via native `load.Config.FS`
// (`pkg/guard/loader.go`) identically to `cue vet -c ./...`.
package agyadmin_test

import (
	"bytes"
	"encoding/json"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"cuelang.org/go/cue"
	agyadmin "github.com/agy-admin/agy-admin-go"
	"github.com/agy-admin/agy-admin-go/pkg/guard"
)

var contractFS = agyadmin.ContractFS

func TestLoadConfigFSParity(t *testing.T) {
	g, err := guard.LoadEmbeddedContracts(
		contractFS,
		".",
		"./contracts",
		"./contracts/common",
		"./contracts/agy",
		"./contracts/upstream",
		"./contracts/brain_workflow",
		"./contracts/basic_workflow",
		"./contracts/basic_workflow/conversation",
		"./contracts/basic_workflow/planning",
		"./contracts/basic_workflow/git_worktree",
		"./contracts/basic_workflow/pull_request",
		"./contracts/basic_workflow/ci_checks",
		"./contracts/basic_workflow/telemetry",
	)
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts: %v", err)
	}
	for _, name := range []string{
		"integrity",
		"contracts",
		"common",
		"agy",
		"upstream",
		"brain_workflow",
		"basic_workflow",
		"conversation",
		"planning",
		"git_worktree",
		"pull_request",
		"ci_checks",
		"telemetry",
	} {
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

	g, err := guard.LoadEmbeddedContracts(contractFS, "./contracts/basic_workflow/git_worktree")
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts: %v", err)
	}
	treePkg, ok := g.Package("git_worktree")
	if !ok {
		t.Fatalf("missing package git_worktree")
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

	t.Run("allows_plugin_roots_and_lowercase_docs", func(t *testing.T) {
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
				{Path: "embed.go", Kind: "file"},
				{Path: "plugin.json", Kind: "file"},
				{Path: "hooks.json", Kind: "file"},
				{Path: "agents/agy-admin.md", Kind: "file"},
				{Path: "assets/logo.svg", Kind: "file"},
				{Path: "cmd/agy-admin/main.go", Kind: "file"},
				{Path: "rules/AGENTS.md", Kind: "file"},
				{Path: "skills/agy-admin-policy/SKILL.md", Kind: "file"},
				{Path: "tools.go", Kind: "file"},
				{Path: "semconv/model/agy.yaml", Kind: "file"},
			},
			Untracked:    []string{},
			IgnoredDirty: []string{},
		}
		ok, viols := evalSnap(t, snap)
		if !ok || len(viols) != 0 {
			t.Fatalf("expected allowed plugin roots, root docs, and .envrc to pass, got ok=%v violations=%v", ok, viols)
		}
	})

	t.Run("rejects_compiled_bin_artifact", func(t *testing.T) {
		ok, viols := evalSnap(t, withExtra(treeEntryJSON{Path: "bin/agy-admin", Kind: "file"}))
		if ok || len(viols) == 0 {
			t.Fatalf("expected bin/agy-admin to be rejected, got ok=%v violations=%v", ok, viols)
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
	g, err := guard.LoadEmbeddedContracts(contractFS, "./contracts/basic_workflow")
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts: %v", err)
	}
	wtPkg, ok := g.Package("basic_workflow")
	if !ok {
		t.Fatalf("missing package basic_workflow")
	}
	ctx := g.Context()

	defaultPolicy := wtPkg.LookupPath(cue.ParsePath("defaultAgyTreePolicy"))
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
			worktreePath: "/home/dev/src/worktrees/agy-admin-golang/integration-main"
			locked: true
			storage: "filesystem"
			treeSnapshot: {
				repo: "https://github.com/fatb4f/agy-admin-golang.git"
				ref: "refs/heads/main"
				commitOID: "`+sampleCommit+`"
				entries: [{path: "contracts/basic_workflow/git_worktree/fragment.cue", kind: "file"}]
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
			worktreePath: "/home/dev/src/worktrees/agy-admin-golang/integration-main"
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
			baseRef: "refs/heads/integration/main"
			baseCommit: "1111111111111111111111111111111111111111"
			targetRole: "feature"
			targetBranch: "feat/seed-pipeline-contracts"
			worktreePath: "/home/dev/src/worktrees/agy-admin-golang/feat-seed"
			locked: false
			storage: "memory"
			treeSnapshot: {
				repo: "https://github.com/fatb4f/agy-admin-golang.git"
				ref: "refs/heads/integration/main"
				commitOID: "`+sampleCommit+`"
				entries: [{path: "go.mod", kind: "file"}]
			}
		}`, false)
	})

	t.Run("worker_seeded_from_main_rejected", func(t *testing.T) {
		checkAdmit(t, `{
			seedId: "seed-worker-main"
			conversation: {conversationId: "c3b", surface: "cli", promptDigest: "`+sampleDigest+`"}
			repository: "https://github.com/fatb4f/agy-admin-golang.git"
			baseRef: "refs/heads/main"
			baseCommit: "`+sampleCommit+`"
			targetRole: "feature"
			targetBranch: "feat/seed-pipeline-contracts"
			worktreePath: "/home/dev/src/worktrees/agy-admin-golang/feat-seed"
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

	t.Run("disallowed_root_rejected", func(t *testing.T) {
		checkAdmit(t, `{
			seedId: "seed-bad-root"
			conversation: {conversationId: "c4", surface: "desktop", promptDigest: "`+sampleDigest+`"}
			repository: "https://github.com/fatb4f/agy-admin-golang.git"
			baseRef: "refs/heads/integration/main"
			baseCommit: "`+sampleCommit+`"
			targetRole: "feature"
			targetBranch: "feat/seed-pipeline-contracts"
			worktreePath: "/home/dev/src/worktrees/agy-admin-golang/feat-seed"
			locked: false
			storage: "filesystem"
			treeSnapshot: {
				repo: "https://github.com/fatb4f/agy-admin-golang.git"
				ref: "refs/heads/integration/main"
				commitOID: "`+sampleCommit+`"
				entries: [{path: "tmp/leak.txt", kind: "file"}]
			}
		}`, false)
	})

	t.Run("tilde_worktree_path_admitted", func(t *testing.T) {
		seedSrc := `{
			seedId: "seed-tilde-path"
			conversation: {conversationId: "c5", surface: "cli", promptDigest: "` + sampleDigest + `"}
			repository: "https://github.com/fatb4f/agy-admin-golang.git"
			baseRef: "refs/heads/integration/main"
			baseCommit: "` + sampleCommit + `"
			targetRole: "feature"
			targetBranch: "feat/seed-pipeline-contracts"
			worktreePath: "~/src/worktrees/agy-admin-golang/feat-seed"
			locked: false
			storage: "filesystem"
			treeSnapshot: {
				repo: "https://github.com/fatb4f/agy-admin-golang.git"
				ref: "refs/heads/integration/main"
				commitOID: "` + sampleCommit + `"
				entries: [{path: "go.mod", kind: "file"}]
			}
		}`
		seedDef := wtPkg.LookupPath(cue.ParsePath("#SyntheticHeadSeed"))
		if err := seedDef.Unify(ctx.CompileString(seedSrc)).Validate(cue.Concrete(true)); err != nil {
			t.Fatalf("expected ~/src/worktrees/agy-admin-golang/feat-seed to pass schema validation, got: %v", err)
		}
		checkAdmit(t, seedSrc, true)
	})

	t.Run("worktree_path_outside_root_fails_schema", func(t *testing.T) {
		seedDef := wtPkg.LookupPath(cue.ParsePath("#SyntheticHeadSeed"))
		badPaths := []string{
			"/srv/worktrees/agy-admin-golang/feat-seed",
			"/home/dev/src/agy-admin-golang-worktrees/feat-seed",
			"/home/dev/src/worktrees/../escape",
			"/home/dev/src/worktrees/",
		}
		for _, badPath := range badPaths {
			seedVal := ctx.CompileString(`{
				seedId: "seed-bad-path"
				conversation: {conversationId: "c6", surface: "cli", promptDigest: "` + sampleDigest + `"}
				repository: "https://github.com/fatb4f/agy-admin-golang.git"
				baseRef: "refs/heads/integration/main"
				baseCommit: "` + sampleCommit + `"
				targetRole: "feature"
				targetBranch: "feat/seed-pipeline-contracts"
				worktreePath: "` + badPath + `"
				locked: false
				storage: "filesystem"
				treeSnapshot: {
					repo: "https://github.com/fatb4f/agy-admin-golang.git"
					ref: "refs/heads/integration/main"
					commitOID: "` + sampleCommit + `"
					entries: [{path: "go.mod", kind: "file"}]
				}
			}`)
			if err := seedDef.Unify(seedVal).Validate(cue.Concrete(true)); err == nil {
				t.Fatalf("expected worktreePath %q outside ~/src/worktrees/* to fail #SyntheticHeadSeed validation", badPath)
			}
		}
	})

	t.Run("promotion_gate_enforces_integration_main_head", func(t *testing.T) {
		gateDef := wtPkg.LookupPath(cue.ParsePath("#IntegrationPromotionGate"))
		valid := ctx.CompileString(`{
			sourceBranch: "feat/seed-pipeline-contracts"
			integrationBranch: "integration/main"
			integrationWorktreeLocked: true
			sourceWorktreePruned: true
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
			sourceWorktreePruned: true
			targetBaseBranch: "main"
			prHeadBranch: "feat/seed-pipeline-contracts"
			prDraft: true
			mergeStrategy: "no-ff"
			checksPassed: true
		}`)
		if err := gateDef.Unify(badHead).Validate(cue.Concrete(true)); err == nil {
			t.Fatalf("expected feature branch as prHeadBranch to fail validation")
		}
		unpruned := ctx.CompileString(`{
			sourceBranch: "feat/seed-pipeline-contracts"
			integrationBranch: "integration/main"
			integrationWorktreeLocked: true
			sourceWorktreePruned: false
			targetBaseBranch: "main"
			prHeadBranch: "integration/main"
			prDraft: true
			mergeStrategy: "no-ff"
			checksPassed: true
		}`)
		if err := gateDef.Unify(unpruned).Validate(cue.Concrete(true)); err == nil {
			t.Fatalf("expected sourceWorktreePruned=false to fail validation")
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

const (
	synthDigest     = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
	synthBaseCommit = "1111111111111111111111111111111111111111"
	synthHeadCommit = "2222222222222222222222222222222222222222"
	synthAltCommit  = "3333333333333333333333333333333333333333"
)

func mustMarshalJSON(t *testing.T, v any) []byte {
	t.Helper()
	raw, err := json.Marshal(v)
	if err != nil {
		t.Fatalf("json.Marshal: %v", err)
	}
	return raw
}

func containsSubstring(items []string, needle string) bool {
	for _, item := range items {
		if strings.Contains(item, needle) {
			return true
		}
	}
	return false
}

func synthBasicWorkflowEnvelope() map[string]any {
	result := map[string]any{
		"conversation_id":  "conv-synth-001",
		"status":           "success",
		"response":         "verified parity",
		"duration_seconds": 12.5,
		"num_turns":        3,
		"usage": map[string]any{
			"input_tokens":      100,
			"output_tokens":     50,
			"thinking_tokens":   10,
			"cache_read_tokens": 0,
			"total_tokens":      160,
		},
	}
	milestone := map[string]any{
		"number": 1,
		"state":  "OPEN",
		"title":  "Basic Workflow Contracts",
	}
	return map[string]any{
		"conversation": map[string]any{
			"seedId": "seed-feature-042",
			"conversation": map[string]any{
				"conversationId": "conv-synth-001",
				"surface":        "desktop",
				"promptDigest":   synthDigest,
			},
			"execution": map[string]any{
				"conversationId": "conv-synth-001",
				"surface":        "desktop",
				"promptDigest":   synthDigest,
				"events": []map[string]any{
					{"event": "init", "init": map[string]any{"phase": "start"}},
					{"event": "result", "result": result},
				},
				"result": result,
			},
			"headCommit": synthHeadCommit,
		},
		"planning": map[string]any{
			"milestone": map[string]any{
				"graphqlMilestone": milestone,
			},
			"parentIssue": map[string]any{
				"graphqlIssue": map[string]any{
					"id":     "I_synth_001",
					"number": 42,
					"state":  "OPEN",
					"title":  "Define domain contracts",
					"subIssuesSummary": map[string]any{
						"total":            1,
						"completed":        0,
						"percentCompleted": 0,
					},
					"issueDependenciesSummary": map[string]any{
						"blockedBy":      0,
						"blocking":       0,
						"totalBlockedBy": 0,
						"totalBlocking":  0,
					},
				},
				"milestone": milestone,
			},
			"subIssues": []map[string]any{
				{
					"parentIssueNumber": 42,
					"graphqlIssue": map[string]any{
						"id":     "I_synth_002",
						"number": 43,
						"state":  "OPEN",
						"title":  "Sub-issue task",
					},
					"milestone": milestone,
				},
			},
			"activeSubIssueNumber": 43,
			"discussions": []map[string]any{
				{
					"discussion": map[string]any{
						"id":     "D_synth_001",
						"number": 7,
						"title":  "Design thread",
						"closed": false,
						"locked": false,
					},
				},
			},
		},
		"worktree": map[string]any{
			"seed": map[string]any{
				"seedId": "seed-feature-042",
				"conversation": map[string]any{
					"conversationId": "conv-synth-001",
					"surface":        "desktop",
					"promptDigest":   synthDigest,
				},
				"repository":   "https://github.com/example-org/example-repo.git",
				"baseRef":      "refs/heads/integration/main",
				"baseCommit":   synthBaseCommit,
				"targetRole":   "feature",
				"targetBranch": "feat/domain-contracts",
				"worktreePath": "/home/dev/src/worktrees/example-repo/feat-domain-contracts",
				"locked":       false,
				"storage":      "memory",
				"treeSnapshot": map[string]any{
					"repo":      "https://github.com/example-org/example-repo.git",
					"ref":       "refs/heads/integration/main",
					"commitOID": synthBaseCommit,
					"entries": []map[string]any{
						{"path": "contracts/basic_workflow/main.cue", "kind": "file", "mode": "0644"},
					},
				},
			},
		},
		"pullRequest": map[string]any{
			"repository": "example-org/example-repo",
			"number":     101,
			"headBranch": "feat/domain-contracts",
			"baseBranch": "integration/main",
			"headCommit": synthHeadCommit,
			"baseCommit": synthBaseCommit,
			"draft":      false,
			"state":      "OPEN",
			"graphqlPR": map[string]any{
				"number":           101,
				"title":            "feat: domain contracts",
				"state":            "OPEN",
				"headRefName":      "feat/domain-contracts",
				"baseRefName":      "integration/main",
				"headRefOid":       synthHeadCommit,
				"baseRefOid":       synthBaseCommit,
				"isDraft":          false,
				"mergeable":        "MERGEABLE",
				"mergeStateStatus": "CLEAN",
			},
			"cliView": map[string]any{
				"number":      101,
				"title":       "feat: domain contracts",
				"state":       "OPEN",
				"headRefName": "feat/domain-contracts",
				"baseRefName": "integration/main",
				"headRefOid":  synthHeadCommit,
				"baseRefOid":  synthBaseCommit,
				"isDraft":     false,
			},
			"createRequest": map[string]any{
				"base":  "integration/main",
				"head":  "feat/domain-contracts",
				"title": "feat: domain contracts",
				"draft": false,
			},
			"reviews": []map[string]any{
				{
					"review": map[string]any{
						"id":     "PRR_synth_001",
						"state":  "APPROVED",
						"commit": map[string]any{"oid": synthHeadCommit},
					},
					"cliReview": map[string]any{
						"id":     "PRR_synth_001",
						"state":  "APPROVED",
						"commit": map[string]any{"oid": synthHeadCommit},
					},
				},
			},
			"comments": []map[string]any{
				{
					"targetKind":   "pull_request",
					"targetNumber": 101,
					"graphqlComment": map[string]any{
						"id":        "IC_synth_001",
						"body":      "Ready for review",
						"createdAt": "2026-01-01T00:00:00Z",
					},
					"restCreateComment": map[string]any{"body": "Ready for review"},
				},
			},
			"closingIssueNumbers": []int{43},
		},
		"status": "approved",
		"telemetrySpan": map[string]any{
			"spanName": "agy.contract.validate contracts/basic_workflow",
			"attributes": map[string]any{
				"agy.surface":           "desktop",
				"agy.contract.package":  "contracts/basic_workflow",
				"agy.contract.admitted": true,
				"agy.conversation.id":   "conv-synth-001",
			},
		},
		"stageSpans": []map[string]any{
			{
				"stage": "conversation",
				"span": map[string]any{
					"spanName": "agy.workflow.conversation conv-synth-001",
					"attributes": map[string]any{
						"agy.surface":                    "desktop",
						"agy.conversation.id":            "conv-synth-001",
						"agy.conversation.prompt_digest": synthDigest,
						"agy.workflow.stage":             "conversation",
					},
				},
			},
		},
	}
}

func synthRestRepo() map[string]any {
	return map[string]any{
		"archive_url":       "https://api.github.com/repos/example-org/example-repo/{archive_format}{/ref}",
		"assignees_url":     "https://api.github.com/repos/example-org/example-repo/assignees{/user}",
		"blobs_url":         "https://api.github.com/repos/example-org/example-repo/git/blobs{/sha}",
		"branches_url":      "https://api.github.com/repos/example-org/example-repo/branches{/branch}",
		"collaborators_url": "https://api.github.com/repos/example-org/example-repo/collaborators{/collaborator}",
		"comments_url":      "https://api.github.com/repos/example-org/example-repo/comments{/number}",
		"commits_url":       "https://api.github.com/repos/example-org/example-repo/commits{/sha}",
		"compare_url":       "https://api.github.com/repos/example-org/example-repo/compare/{base}...{head}",
		"contents_url":      "https://api.github.com/repos/example-org/example-repo/contents/{+path}",
		"contributors_url":  "https://api.github.com/repos/example-org/example-repo/contributors",
		"deployments_url":   "https://api.github.com/repos/example-org/example-repo/deployments",
		"description":       nil,
		"downloads_url":     "https://api.github.com/repos/example-org/example-repo/downloads",
		"events_url":        "https://api.github.com/repos/example-org/example-repo/events",
		"fork":              false,
		"forks_url":         "https://api.github.com/repos/example-org/example-repo/forks",
		"full_name":         "example-org/example-repo",
		"git_commits_url":   "https://api.github.com/repos/example-org/example-repo/git/commits{/sha}",
		"git_refs_url":      "https://api.github.com/repos/example-org/example-repo/git/refs{/sha}",
		"git_tags_url":      "https://api.github.com/repos/example-org/example-repo/git/tags{/sha}",
		"hooks_url":         "https://api.github.com/repos/example-org/example-repo/hooks",
		"html_url":          "https://github.com/example-org/example-repo",
		"id":                1,
		"issue_comment_url": "https://api.github.com/repos/example-org/example-repo/issues/comments{/number}",
		"issue_events_url":  "https://api.github.com/repos/example-org/example-repo/issues/events{/number}",
		"issues_url":        "https://api.github.com/repos/example-org/example-repo/issues{/number}",
		"keys_url":          "https://api.github.com/repos/example-org/example-repo/keys{/key_id}",
		"labels_url":        "https://api.github.com/repos/example-org/example-repo/labels{/name}",
		"languages_url":     "https://api.github.com/repos/example-org/example-repo/languages",
		"merges_url":        "https://api.github.com/repos/example-org/example-repo/merges",
		"milestones_url":    "https://api.github.com/repos/example-org/example-repo/milestones{/number}",
		"name":              "example-repo",
		"node_id":           "R_synth_001",
		"notifications_url": "https://api.github.com/repos/example-org/example-repo/notifications{?since,all,participating}",
		"owner": map[string]any{
			"avatar_url":          "https://avatars.githubusercontent.com/u/1",
			"events_url":          "https://api.github.com/orgs/example-org/events{/privacy}",
			"followers_url":       "https://api.github.com/orgs/example-org/followers",
			"following_url":       "https://api.github.com/orgs/example-org/following{/other_user}",
			"gists_url":           "https://api.github.com/orgs/example-org/gists{/gist_id}",
			"gravatar_id":         nil,
			"html_url":            "https://github.com/example-org",
			"id":                  1,
			"login":               "example-org",
			"node_id":             "O_synth_001",
			"organizations_url":   "https://api.github.com/orgs/example-org/orgs",
			"received_events_url": "https://api.github.com/orgs/example-org/received_events",
			"repos_url":           "https://api.github.com/orgs/example-org/repos",
			"site_admin":          false,
			"starred_url":         "https://api.github.com/orgs/example-org/starred{/owner}{/repo}",
			"subscriptions_url":   "https://api.github.com/orgs/example-org/subscriptions",
			"type":                "Organization",
			"url":                 "https://api.github.com/orgs/example-org",
		},
		"private":          true,
		"pulls_url":        "https://api.github.com/repos/example-org/example-repo/pulls{/number}",
		"releases_url":     "https://api.github.com/repos/example-org/example-repo/releases{/id}",
		"stargazers_url":   "https://api.github.com/repos/example-org/example-repo/stargazers",
		"statuses_url":     "https://api.github.com/repos/example-org/example-repo/statuses/{sha}",
		"subscribers_url":  "https://api.github.com/repos/example-org/example-repo/subscribers",
		"subscription_url": "https://api.github.com/repos/example-org/example-repo/subscription",
		"tags_url":         "https://api.github.com/repos/example-org/example-repo/tags",
		"teams_url":        "https://api.github.com/repos/example-org/example-repo/teams",
		"trees_url":        "https://api.github.com/repos/example-org/example-repo/git/trees{/sha}",
		"url":              "https://api.github.com/repos/example-org/example-repo",
	}
}

func synthCIEvidence() map[string]any {
	return map[string]any{
		"targetCommit":    synthHeadCommit,
		"baseCommit":      synthBaseCommit,
		"expectedBaseRef": "integration/main",
		"workflow":        synthBasicWorkflowEnvelope(),
		"graphqlCheckRuns": []map[string]any{
			{
				"headSha": synthHeadCommit,
				"checkRun": map[string]any{
					"name":       "cue-vet",
					"status":     "COMPLETED",
					"conclusion": "SUCCESS",
					"isRequired": true,
					"checkSuite": map[string]any{"commit": map[string]any{"oid": synthHeadCommit}},
				},
			},
			{
				"headSha": synthHeadCommit,
				"checkRun": map[string]any{
					"name":       "go-test",
					"status":     "COMPLETED",
					"conclusion": "SUCCESS",
					"isRequired": true,
					"checkSuite": map[string]any{"commit": map[string]any{"oid": synthHeadCommit}},
				},
			},
			{
				"headSha": synthHeadCommit,
				"checkRun": map[string]any{
					"name":       "weaver-check",
					"status":     "COMPLETED",
					"conclusion": "SUCCESS",
					"isRequired": true,
					"checkSuite": map[string]any{"commit": map[string]any{"oid": synthHeadCommit}},
				},
			},
		},
		"graphqlStatusContexts": []map[string]any{
			{
				"headSha": synthHeadCommit,
				"statusContext": map[string]any{
					"context": "policy-gate",
					"state":   "SUCCESS",
					"commit":  map[string]any{"oid": synthHeadCommit},
				},
			},
		},
		"graphqlRollup": map[string]any{
			"state":  "SUCCESS",
			"commit": map[string]any{"oid": synthHeadCommit},
		},
		"cliChecks": map[string]any{
			"headSha":  synthHeadCommit,
			"exitCode": 0,
			"checks": []map[string]any{
				{"name": "cue-vet", "bucket": "pass", "state": "SUCCESS"},
				{"name": "go-test", "bucket": "pass", "state": "SUCCESS"},
				{"name": "weaver-check", "bucket": "pass", "state": "SUCCESS"},
				{"name": "policy-gate", "bucket": "pass", "state": "SUCCESS"},
			},
		},
		"branchProtection": map[string]any{
			"branch": "integration/main",
			"graphqlRule": map[string]any{
				"pattern":                        "integration/main",
				"requiresStatusChecks":           true,
				"requiresStrictStatusChecks":     true,
				"requiresApprovingReviews":       true,
				"requiredApprovingReviewCount":   1,
				"requiredStatusCheckContexts":    []string{"cue-vet", "go-test", "weaver-check"},
				"dismissesStaleReviews":          true,
				"requiresConversationResolution": true,
				"requiresLinearHistory":          false,
				"requiresCommitSignatures":       false,
				"isAdminEnforced":                true,
				"requireLastPushApproval":        true,
			},
		},
		"telemetry": map[string]any{
			"commitOID":          synthHeadCommit,
			"conversationId":     "conv-synth-001",
			"promptDigest":       synthDigest,
			"surface":            "desktop",
			"contractPackage":    "contracts/basic_workflow",
			"runId":              "run-synth-001",
			"fresh":              true,
			"assignedChecksOnce": true,
			"redactionClean":     true,
			"contractSpan": map[string]any{
				"spanName": "agy.contract.validate contracts/basic_workflow",
				"attributes": map[string]any{
					"agy.surface":           "desktop",
					"agy.contract.package":  "contracts/basic_workflow",
					"agy.contract.admitted": true,
					"agy.conversation.id":   "conv-synth-001",
				},
			},
		},
		"requestedMergeMethod":    "merge",
		"unresolvedReviewThreads": 0,
		"behindBase":              false,
	}
}

func TestBasicWorkflowParity(t *testing.T) {
	g, err := guard.LoadBasicWorkflowContracts(contractFS)
	if err != nil {
		t.Fatalf("LoadBasicWorkflowContracts: %v", err)
	}

	t.Run("valid_binding", func(t *testing.T) {
		v, err := g.ValidateBasicWorkflow(mustMarshalJSON(t, synthBasicWorkflowEnvelope()))
		if err != nil {
			t.Fatalf("ValidateBasicWorkflow unexpected error: %v", err)
		}
		if !v.OK || len(v.Violations) != 0 {
			t.Fatalf("expected valid binding ok=true, got %+v", v)
		}
	})

	t.Run("missing_parent_milestone_rejected", func(t *testing.T) {
		env := synthBasicWorkflowEnvelope()
		parent := env["planning"].(map[string]any)["parentIssue"].(map[string]any)
		delete(parent, "milestone")

		v, err := g.ValidateBasicWorkflow(mustMarshalJSON(t, env))
		if err != nil {
			t.Fatalf("ValidateBasicWorkflow unexpected error: %v", err)
		}
		if v.OK || len(v.Violations) == 0 {
			t.Fatalf("expected missing parent milestone violation, got %+v", v)
		}
	})

	t.Run("cleaned_up_without_topology_rejected", func(t *testing.T) {
		env := synthBasicWorkflowEnvelope()
		env["status"] = "cleaned_up"

		v, err := g.ValidateBasicWorkflow(mustMarshalJSON(t, env))
		if err != nil {
			t.Fatalf("ValidateBasicWorkflow unexpected error: %v", err)
		}
		if v.OK || !containsSubstring(v.Violations, "status 'cleaned_up' requires worktree.topology verification") {
			t.Fatalf("expected cleaned_up topology violation, got %+v", v)
		}
	})

	t.Run("worker_closing_parent_issue_rejected", func(t *testing.T) {
		env := synthBasicWorkflowEnvelope()
		env["pullRequest"].(map[string]any)["closingIssueNumbers"] = []int{42, 43}

		v, err := g.ValidateBasicWorkflow(mustMarshalJSON(t, env))
		if err != nil {
			t.Fatalf("ValidateBasicWorkflow unexpected error: %v", err)
		}
		if v.OK || !containsSubstring(v.Violations, "worker PR must not close parent issue #42 directly") {
			t.Fatalf("expected worker closing parent issue violation, got %+v", v)
		}
	})

	t.Run("merged_true_without_merge_request", func(t *testing.T) {
		env := synthBasicWorkflowEnvelope()
		pr := env["pullRequest"].(map[string]any)
		pr["state"] = "MERGED"
		pr["graphqlPR"].(map[string]any)["state"] = "MERGED"
		pr["cliView"].(map[string]any)["state"] = "MERGED"
		pr["mergeResult"] = map[string]any{
			"merged":  true,
			"message": "Pull request successfully merged",
			"sha":     synthHeadCommit,
		}
		env["status"] = "merged"

		v, err := g.ValidateBasicWorkflow(mustMarshalJSON(t, env))
		if err != nil {
			t.Fatalf("ValidateBasicWorkflow unexpected error: %v", err)
		}
		if v.OK || !containsSubstring(v.Violations, "merged=true requires matching mergeRequest") {
			t.Fatalf("expected missing mergeRequest violation, got %+v", v)
		}
	})

	t.Run("mismatched_sha", func(t *testing.T) {
		env := synthBasicWorkflowEnvelope()
		pr := env["pullRequest"].(map[string]any)
		pr["headCommit"] = synthAltCommit
		pr["graphqlPR"].(map[string]any)["headRefOid"] = synthAltCommit
		pr["cliView"].(map[string]any)["headRefOid"] = synthAltCommit

		v, err := g.ValidateBasicWorkflow(mustMarshalJSON(t, env))
		if err != nil {
			t.Fatalf("ValidateBasicWorkflow unexpected error: %v", err)
		}
		if v.OK || !containsSubstring(v.Violations, "pullRequest.headCommit does not match binding.headCommit") {
			t.Fatalf("expected SHA mismatch violation, got %+v", v)
		}
	})

	t.Run("invalid_tree_path", func(t *testing.T) {
		env := synthBasicWorkflowEnvelope()
		seed := env["worktree"].(map[string]any)["seed"].(map[string]any)
		seed["treeSnapshot"].(map[string]any)["entries"] = []map[string]any{
			{"path": ".env", "kind": "file", "mode": "0644"},
		}

		v, err := g.ValidateBasicWorkflow(mustMarshalJSON(t, env))
		if err != nil {
			t.Fatalf("ValidateBasicWorkflow unexpected error: %v", err)
		}
		if v.OK || len(v.Violations) == 0 {
			t.Fatalf("expected invalid tree path violation, got %+v", v)
		}
	})

	t.Run("invalid_seed_commit_pin", func(t *testing.T) {
		env := synthBasicWorkflowEnvelope()
		seed := env["worktree"].(map[string]any)["seed"].(map[string]any)
		seed["treeSnapshot"].(map[string]any)["commitOID"] = synthAltCommit

		v, err := g.ValidateBasicWorkflow(mustMarshalJSON(t, env))
		if err != nil {
			t.Fatalf("ValidateBasicWorkflow unexpected error: %v", err)
		}
		if v.OK || !containsSubstring(v.Violations, "treeSnapshot.commitOID does not match pinned baseCommit") {
			t.Fatalf("expected commit pin mismatch violation, got %+v", v)
		}
	})

	t.Run("closedness_rejects_unknown_field", func(t *testing.T) {
		env := synthBasicWorkflowEnvelope()
		env["unexpectedField"] = true
		if _, err := g.ValidateBasicWorkflow(mustMarshalJSON(t, env)); err == nil {
			t.Fatalf("expected unknown field to fail closedness validation")
		}
	})

	t.Run("span_redaction_leak_rejected", func(t *testing.T) {
		env := synthBasicWorkflowEnvelope()
		env["telemetrySpan"].(map[string]any)["attributes"].(map[string]any)["gen_ai.prompt"] = "raw prompt leak"
		if _, err := g.ValidateBasicWorkflow(mustMarshalJSON(t, env)); err == nil {
			t.Fatalf("expected unredacted span attribute to fail validation")
		}
	})

	t.Run("stage_span_redaction_leak_rejected", func(t *testing.T) {
		env := synthBasicWorkflowEnvelope()
		stageSpans := env["stageSpans"].([]map[string]any)
		stageSpans[0]["span"].(map[string]any)["attributes"].(map[string]any)["gen_ai.prompt"] = "raw stage prompt leak"
		if _, err := g.ValidateBasicWorkflow(mustMarshalJSON(t, env)); err == nil {
			t.Fatalf("expected unredacted stageSpan attribute to fail validation")
		}
	})
}

func TestCIParity(t *testing.T) {
	g, err := guard.LoadSeedFlowContracts(contractFS)
	if err != nil {
		t.Fatalf("LoadSeedFlowContracts: %v", err)
	}

	t.Run("valid_merge_eligible_gate", func(t *testing.T) {
		raw := mustMarshalJSON(t, synthCIEvidence())
		v, err := g.EvaluateMergeReadiness(raw, nil)
		if err != nil {
			t.Fatalf("EvaluateMergeReadiness unexpected error: %v", err)
		}
		if !v.Eligible || v.Decision != "ALLOW_MERGE" || len(v.HoldReasons) != 0 || len(v.RejectReasons) != 0 {
			t.Fatalf("expected ALLOW_MERGE, got %+v", v)
		}
		if err := g.CheckMergeEligibleGate(raw, nil); err != nil {
			t.Fatalf("CheckMergeEligibleGate unexpected error: %v", err)
		}
	})

	cliCases := []struct {
		name      string
		exitCode  int
		checkName string
		bucket    string
		state     string
		wantMsg   string
	}{
		{"cli_named_fail_rejects", 1, "cue-vet", "fail", "FAILURE", "gh pr checks item 'cue-vet' is non-passing"},
		{"cli_named_cancel_rejects", 0, "extra", "cancel", "CANCELLED", "gh pr checks item 'extra' is non-passing"},
		{"cli_named_skipping_rejects", 0, "extra", "skipping", "SKIPPED", "gh pr checks item 'extra' is non-passing"},
		{"cli_unnamed_fail_rejects", 1, "", "fail", "FAILURE", "gh pr checks item '<unnamed>' is non-passing"},
	}
	for _, tc := range cliCases {
		t.Run(tc.name, func(t *testing.T) {
			ev := synthCIEvidence()
			checks := []map[string]any{
				{"name": "cue-vet", "bucket": "pass", "state": "SUCCESS"},
				{"name": "go-test", "bucket": "pass", "state": "SUCCESS"},
				{"name": "weaver-check", "bucket": "pass", "state": "SUCCESS"},
			}
			item := map[string]any{"bucket": tc.bucket, "state": tc.state}
			if tc.checkName != "" {
				item["name"] = tc.checkName
			}
			if tc.checkName == "cue-vet" {
				checks[0] = item
			} else {
				checks = append(checks, item)
			}
			ev["cliChecks"] = map[string]any{
				"headSha":  synthHeadCommit,
				"exitCode": tc.exitCode,
				"checks":   checks,
			}

			raw := mustMarshalJSON(t, ev)
			v, err := g.EvaluateMergeReadiness(raw, nil)
			if err != nil {
				t.Fatalf("EvaluateMergeReadiness unexpected error: %v", err)
			}
			if v.Eligible || v.Decision != "REJECT" || !containsSubstring(v.RejectReasons, tc.wantMsg) {
				t.Fatalf("expected REJECT containing %q, got %+v", tc.wantMsg, v)
			}
			if err := g.CheckMergeEligibleGate(raw, nil); err == nil {
				t.Fatalf("expected CheckMergeEligibleGate to reject %s", tc.name)
			}
		})
	}

	t.Run("rest_check_run_completed_null_conclusion_holds", func(t *testing.T) {
		ev := synthCIEvidence()
		ev["restCheckRuns"] = []map[string]any{
			{
				"app":          nil,
				"check_suite":  nil,
				"completed_at": "2026-01-01T00:00:00Z",
				"conclusion":   nil,
				"details_url":  nil,
				"external_id":  nil,
				"head_sha":     synthHeadCommit,
				"html_url":     nil,
				"id":           101,
				"name":         "rest-null-check",
				"node_id":      "CR_synth_101",
				"output": map[string]any{
					"annotations_count": 0,
					"annotations_url":   "https://api.github.com/repos/example-org/example-repo/check-runs/101/annotations",
					"summary":           nil,
					"text":              nil,
					"title":             nil,
				},
				"pull_requests": []any{},
				"started_at":    "2026-01-01T00:00:00Z",
				"status":        "completed",
				"url":           "https://api.github.com/repos/example-org/example-repo/check-runs/101",
			},
		}

		v, err := g.EvaluateMergeReadiness(mustMarshalJSON(t, ev), nil)
		if err != nil {
			t.Fatalf("EvaluateMergeReadiness unexpected error: %v", err)
		}
		if v.Eligible || v.Decision != "HOLD" || len(v.RejectReasons) != 0 ||
			!containsSubstring(v.HoldReasons, "REST check-run 'rest-null-check' has missing or stale conclusion") {
			t.Fatalf("expected HOLD on null conclusion check-run, got %+v", v)
		}
	})

	t.Run("rest_check_suite_completed_null_conclusion_holds", func(t *testing.T) {
		ev := synthCIEvidence()
		ev["restCheckSuites"] = []map[string]any{
			{
				"after":          nil,
				"app":            nil,
				"before":         nil,
				"check_runs_url": "https://api.github.com/repos/example-org/example-repo/check-suites/201/check-runs",
				"conclusion":     nil,
				"created_at":     "2026-01-01T00:00:00Z",
				"head_branch":    "feat/domain-contracts",
				"head_commit": map[string]any{
					"author":    nil,
					"committer": nil,
					"id":        synthHeadCommit,
					"message":   "feat: ci contracts",
					"timestamp": "2026-01-01T00:00:00Z",
					"tree_id":   synthBaseCommit,
				},
				"head_sha":                synthHeadCommit,
				"id":                      201,
				"latest_check_runs_count": 1,
				"node_id":                 "CS_synth_201",
				"pull_requests":           []any{},
				"repository":              synthRestRepo(),
				"status":                  "completed",
				"updated_at":              "2026-01-01T00:00:00Z",
				"url":                     "https://api.github.com/repos/example-org/example-repo/check-suites/201",
			},
		}

		v, err := g.EvaluateMergeReadiness(mustMarshalJSON(t, ev), nil)
		if err != nil {
			t.Fatalf("EvaluateMergeReadiness unexpected error: %v", err)
		}
		if v.Eligible || v.Decision != "HOLD" || len(v.RejectReasons) != 0 ||
			!containsSubstring(v.HoldReasons, "REST check-suite 201 has missing or stale conclusion") {
			t.Fatalf("expected HOLD on null conclusion check-suite, got %+v", v)
		}
	})

	t.Run("contract_package_mismatch_rejects", func(t *testing.T) {
		ev := synthCIEvidence()
		ev["telemetry"].(map[string]any)["contractPackage"] = "contracts/other"

		v, err := g.EvaluateMergeReadiness(mustMarshalJSON(t, ev), nil)
		if err != nil {
			t.Fatalf("EvaluateMergeReadiness unexpected error: %v", err)
		}
		if v.Eligible || v.Decision != "REJECT" ||
			!containsSubstring(v.RejectReasons, "telemetry.contractSpan attributes conflict with sign-off or admitted=false") {
			t.Fatalf("expected REJECT on contractPackage mismatch, got %+v", v)
		}
	})

	t.Run("unredacted_telemetry_rejects", func(t *testing.T) {
		ev := synthCIEvidence()
		ev["telemetry"].(map[string]any)["redactionClean"] = false

		v, err := g.EvaluateMergeReadiness(mustMarshalJSON(t, ev), nil)
		if err != nil {
			t.Fatalf("EvaluateMergeReadiness unexpected error: %v", err)
		}
		if v.Eligible || v.Decision != "REJECT" ||
			!containsSubstring(v.RejectReasons, "telemetry redaction check failed") {
			t.Fatalf("expected REJECT on redactionClean=false, got %+v", v)
		}
	})

	t.Run("unredacted_telemetry_span_attribute_rejected", func(t *testing.T) {
		ev := synthCIEvidence()
		ev["telemetry"].(map[string]any)["contractSpan"].(map[string]any)["attributes"].(map[string]any)["gen_ai.prompt"] = "secret prompt"
		if _, err := g.EvaluateMergeReadiness(mustMarshalJSON(t, ev), nil); err == nil {
			t.Fatalf("expected unredacted span attribute in telemetry.contractSpan to fail")
		}
	})

	t.Run("missing_telemetry_holds", func(t *testing.T) {
		ev := synthCIEvidence()
		delete(ev, "telemetry")

		raw := mustMarshalJSON(t, ev)
		v, err := g.EvaluateMergeReadiness(raw, nil)
		if err != nil {
			t.Fatalf("EvaluateMergeReadiness unexpected error: %v", err)
		}
		if v.Eligible || v.Decision != "HOLD" || len(v.RejectReasons) != 0 ||
			!containsSubstring(v.HoldReasons, "missing telemetry/redaction sign-off") {
			t.Fatalf("expected HOLD on missing telemetry, got %+v", v)
		}
		if err := g.CheckMergeEligibleGate(raw, nil); err == nil {
			t.Fatalf("expected CheckMergeEligibleGate to fail on HOLD")
		}
	})

	t.Run("closedness_rejects_unknown_field", func(t *testing.T) {
		ev := synthCIEvidence()
		ev["unexpectedField"] = true
		if _, err := g.EvaluateMergeReadiness(mustMarshalJSON(t, ev), nil); err == nil {
			t.Fatalf("expected unknown field on CIEvidence to fail closedness validation")
		}
		if err := g.CheckMergeEligibleGate(mustMarshalJSON(t, ev), nil); err == nil {
			t.Fatalf("expected unknown field on CheckMergeEligibleGate to fail closedness validation")
		}
	})
}

func TestLiveRepoWorktreeTopologyParity(t *testing.T) {
	type worktreeEntryJSON struct {
		Path                  string `json:"path"`
		Role                  string `json:"role"`
		Branch                string `json:"branch"`
		HeadCommit            string `json:"headCommit"`
		Locked                bool   `json:"locked"`
		Prunable              bool   `json:"prunable"`
		Clean                 bool   `json:"clean"`
		MergedIntoIntegration bool   `json:"mergedIntoIntegration"`
		MergedIntoMain        bool   `json:"mergedIntoMain"`
	}
	type worktreeTopologyJSON struct {
		Repository        string              `json:"repository"`
		IntegrationBranch string              `json:"integrationBranch"`
		Worktrees         []worktreeEntryJSON `json:"worktrees"`
	}

	g, err := guard.LoadSeedFlowContracts(contractFS)
	if err != nil {
		t.Fatalf("LoadSeedFlowContracts: %v", err)
	}

	samePath := func(a, b string) bool {
		ca, cb := filepath.Clean(a), filepath.Clean(b)
		if ca == cb {
			return true
		}
		ra, errA := filepath.EvalSymlinks(ca)
		rb, errB := filepath.EvalSymlinks(cb)
		return errA == nil && errB == nil && ra == rb
	}

	resolveRef := func(ref string) (string, bool) {
		out, err := exec.Command("git", "rev-parse", "--verify", "--quiet", ref).Output()
		if err != nil {
			return "", false
		}
		return strings.TrimSpace(string(out)), true
	}

	isAncestor := func(commit, ref string) bool {
		return exec.Command("git", "merge-base", "--is-ancestor", commit, ref).Run() == nil
	}

	topOut, err := exec.Command("git", "rev-parse", "--show-toplevel").Output()
	if err != nil {
		t.Fatalf("git rev-parse --show-toplevel: %v", err)
	}
	currentTopLevel := strings.TrimSpace(string(topOut))

	mainRef := "refs/heads/main"
	mainOID, hasMainRef := resolveRef(mainRef)
	if !hasMainRef {
		mainRef = "refs/remotes/origin/main"
		mainOID, hasMainRef = resolveRef(mainRef)
	}
	integrationRef := "refs/heads/integration/main"
	integrationMainOID, hasIntegrationRef := resolveRef(integrationRef)

	porcelainOut, err := exec.Command("git", "worktree", "list", "--porcelain").Output()
	if err != nil {
		t.Fatalf("git worktree list --porcelain: %v", err)
	}

	type rawWorktree struct {
		path       string
		headCommit string
		branch     string
		locked     bool
		prunable   bool
		bare       bool
	}
	var rawWorktrees []rawWorktree
	var cur *rawWorktree
	flush := func() {
		if cur != nil && cur.path != "" {
			rawWorktrees = append(rawWorktrees, *cur)
		}
		cur = nil
	}
	for _, rawLine := range strings.Split(string(porcelainOut), "\n") {
		line := strings.TrimRight(rawLine, "\r")
		if line == "" {
			flush()
			continue
		}
		switch {
		case strings.HasPrefix(line, "worktree "):
			flush()
			cur = &rawWorktree{path: strings.TrimPrefix(line, "worktree ")}
		case cur == nil:
			continue
		case strings.HasPrefix(line, "HEAD "):
			cur.headCommit = strings.TrimSpace(strings.TrimPrefix(line, "HEAD "))
		case strings.HasPrefix(line, "branch "):
			b := strings.TrimSpace(strings.TrimPrefix(line, "branch "))
			cur.branch = strings.TrimPrefix(b, "refs/heads/")
		case line == "locked" || strings.HasPrefix(line, "locked "):
			cur.locked = true
		case line == "prunable" || strings.HasPrefix(line, "prunable "):
			cur.prunable = true
		case line == "bare":
			cur.bare = true
		}
	}
	flush()

	if len(rawWorktrees) == 0 {
		t.Fatalf("expected non-empty git worktree list --porcelain output")
	}

	var hasIntegrationWorktree bool
	for _, wt := range rawWorktrees {
		if wt.branch == "integration/main" {
			hasIntegrationWorktree = true
		}
	}

	var entries []worktreeEntryJSON
	for _, wt := range rawWorktrees {
		if wt.bare {
			continue
		}
		branch := wt.branch
		if branch == "" {
			if len(rawWorktrees) == 1 {
				if envBranch := strings.TrimSpace(os.Getenv("GITHUB_HEAD_REF")); envBranch != "" {
					branch = envBranch
				} else if refName := strings.TrimSpace(os.Getenv("GITHUB_REF_NAME")); refName != "" && !strings.HasSuffix(refName, "/merge") {
					branch = refName
				} else if hasMainRef && wt.headCommit == mainOID {
					branch = "main"
				}
			}
			if branch == "" {
				branch = "HEAD"
			}
		}

		var role string
		switch {
		case branch == "main":
			role = "main"
		case branch == "integration/main":
			role = "integration"
		case strings.HasPrefix(branch, "test/"):
			role = "test"
		default:
			role = "feature"
		}

		var mergedIntoIntegration, mergedIntoMain bool
		freshlySeeded := (hasMainRef && wt.headCommit == mainOID) || (hasIntegrationRef && wt.headCommit == integrationMainOID)
		if role != "main" && role != "integration" && wt.headCommit != "" && !freshlySeeded {
			if hasIntegrationRef {
				mergedIntoIntegration = isAncestor(wt.headCommit, integrationRef)
			}
			if hasMainRef {
				mergedIntoMain = isAncestor(wt.headCommit, mainRef)
			}
		}

		var clean bool
		if wt.prunable {
			clean = false
		} else if samePath(wt.path, currentTopLevel) {
			_, statErr := os.Stat(filepath.Join(wt.path, "semconv", "dist"))
			clean = os.IsNotExist(statErr)
		} else {
			stOut, err := exec.Command("git", "-C", wt.path, "status", "--porcelain=v1").Output()
			if err != nil {
				t.Fatalf("git -C %s status --porcelain=v1: %v", wt.path, err)
			}
			clean = len(bytes.TrimSpace(stOut)) == 0
		}

		entries = append(entries, worktreeEntryJSON{
			Path:                  wt.path,
			Role:                  role,
			Branch:                branch,
			HeadCommit:            wt.headCommit,
			Locked:                wt.locked,
			Prunable:              wt.prunable,
			Clean:                 clean,
			MergedIntoIntegration: mergedIntoIntegration,
			MergedIntoMain:        mergedIntoMain,
		})
	}

	liveSnap := worktreeTopologyJSON{
		Repository:        "https://github.com/fatb4f/agy-admin-golang.git",
		IntegrationBranch: "integration/main",
		Worktrees:         entries,
	}

	var livePolicyJSON []byte
	if !hasIntegrationWorktree {
		livePolicyJSON = mustMarshalJSON(t, map[string]any{
			"requireLockedIntegrationWorktree": false,
			"pruneMergedWorkerWorktrees":       true,
			"forbidLockedWorkerWorktrees":      true,
			"forbidPrunableWorktrees":          true,
			"requireCleanWorktrees":            true,
			"requireValidBranchNames":          true,
			"requireCreatedWorktreeRoot":       len(rawWorktrees) > 1,
		})
	}

	t.Run("live_repo_topology_passes", func(t *testing.T) {
		if len(rawWorktrees) == 1 && len(entries) == 1 {
			if entries[0].Branch == "HEAD" {
				t.Skipf("skipping live topology check in detached single-checkout clone (HEAD=%s)", entries[0].HeadCommit)
			}
			if entries[0].Role == "integration" && !entries[0].Locked {
				t.Skipf("skipping live topology check in single-checkout integration/main clone (primary worktree cannot be locked)")
			}
		}
		v, err := g.ValidateWorktreeTopology(mustMarshalJSON(t, liveSnap), livePolicyJSON)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology live repo error: %v", err)
		}
		if !v.OK || len(v.Violations) != 0 {
			t.Fatalf("live repo worktree topology rejected: ok=%v violations=%v snapshot=%+v", v.OK, v.Violations, liveSnap)
		}
	})

	baseSynth := func() worktreeTopologyJSON {
		return worktreeTopologyJSON{
			Repository:        "https://github.com/fatb4f/agy-admin-golang.git",
			IntegrationBranch: "integration/main",
			Worktrees: []worktreeEntryJSON{
				{
					Path:       "/srv/repos/agy-admin-golang",
					Role:       "main",
					Branch:     "main",
					HeadCommit: synthBaseCommit,
					Clean:      true,
				},
				{
					Path:       "/home/dev/src/worktrees/agy-admin-golang/integration-main",
					Role:       "integration",
					Branch:     "integration/main",
					HeadCommit: synthBaseCommit,
					Locked:     true,
					Clean:      true,
				},
				{
					Path:       "/home/dev/src/worktrees/agy-admin-golang/feat-worktree-prune-contract",
					Role:       "feature",
					Branch:     "feat/worktree-prune-contract",
					HeadCommit: synthHeadCommit,
					Clean:      true,
				},
			},
		}
	}

	t.Run("synthetic_valid_topology_passes", func(t *testing.T) {
		v, err := g.ValidateWorktreeTopology(mustMarshalJSON(t, baseSynth()), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology synthetic valid error: %v", err)
		}
		if !v.OK || len(v.Violations) != 0 {
			t.Fatalf("expected synthetic valid topology to pass, got %+v", v)
		}
	})

	t.Run("rejects_unpruned_worker_merged_into_integration", func(t *testing.T) {
		snap := baseSynth()
		snap.Worktrees[2].MergedIntoIntegration = true
		v, err := g.ValidateWorktreeTopology(mustMarshalJSON(t, snap), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology error: %v", err)
		}
		if v.OK || !containsSubstring(v.Violations, "must be pruned immediately") {
			t.Fatalf("expected unpruned worker merged into integration/main to be rejected, got %+v", v)
		}
	})

	t.Run("rejects_unpruned_worker_merged_into_main", func(t *testing.T) {
		snap := baseSynth()
		snap.Worktrees[2].MergedIntoMain = true
		v, err := g.ValidateWorktreeTopology(mustMarshalJSON(t, snap), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology error: %v", err)
		}
		if v.OK || !containsSubstring(v.Violations, "must be pruned immediately") {
			t.Fatalf("expected unpruned worker merged into main to be rejected, got %+v", v)
		}
	})

	t.Run("rejects_nonconforming_worker_branch_name", func(t *testing.T) {
		snap := baseSynth()
		snap.Worktrees[2].Branch = "compositor_display_bindings"
		v, err := g.ValidateWorktreeTopology(mustMarshalJSON(t, snap), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology error: %v", err)
		}
		if v.OK || len(v.Violations) == 0 {
			t.Fatalf("expected non-conforming worker branch name to be rejected, got %+v", v)
		}
	})

	t.Run("rejects_unlocked_integration_worktree", func(t *testing.T) {
		snap := baseSynth()
		snap.Worktrees[1].Locked = false
		v, err := g.ValidateWorktreeTopology(mustMarshalJSON(t, snap), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology error: %v", err)
		}
		if v.OK || !containsSubstring(v.Violations, "integration/main worktree must be locked") {
			t.Fatalf("expected unlocked integration worktree to be rejected, got %+v", v)
		}
	})

	t.Run("rejects_dirty_worktree", func(t *testing.T) {
		snap := baseSynth()
		snap.Worktrees[1].Clean = false
		v, err := g.ValidateWorktreeTopology(mustMarshalJSON(t, snap), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology error: %v", err)
		}
		if v.OK || len(v.Violations) == 0 {
			t.Fatalf("expected dirty worktree to be rejected, got %+v", v)
		}
	})

	t.Run("rejects_locked_worker_worktree", func(t *testing.T) {
		snap := baseSynth()
		snap.Worktrees[2].Locked = true
		v, err := g.ValidateWorktreeTopology(mustMarshalJSON(t, snap), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology error: %v", err)
		}
		if v.OK || len(v.Violations) == 0 {
			t.Fatalf("expected locked worker worktree to be rejected, got %+v", v)
		}
	})

	t.Run("rejects_prunable_worktree", func(t *testing.T) {
		snap := baseSynth()
		snap.Worktrees[2].Prunable = true
		v, err := g.ValidateWorktreeTopology(mustMarshalJSON(t, snap), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology error: %v", err)
		}
		if v.OK || len(v.Violations) == 0 {
			t.Fatalf("expected prunable worktree to be rejected, got %+v", v)
		}
	})

	t.Run("rejects_integration_worktree_outside_worktrees_root", func(t *testing.T) {
		snap := baseSynth()
		snap.Worktrees[1].Path = "/home/dev/src/agy-admin-golang-worktrees/integration-main"
		v, err := g.ValidateWorktreeTopology(mustMarshalJSON(t, snap), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology error: %v", err)
		}
		if v.OK || !containsSubstring(v.Violations, "must be located under '~/src/worktrees/*'") {
			t.Fatalf("expected integration worktree outside ~/src/worktrees/* to be rejected, got %+v", v)
		}
	})

	t.Run("rejects_worker_worktree_outside_worktrees_root", func(t *testing.T) {
		snap := baseSynth()
		snap.Worktrees[2].Path = "/srv/worktrees/agy-admin-golang/feat-outside"
		v, err := g.ValidateWorktreeTopology(mustMarshalJSON(t, snap), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology error: %v", err)
		}
		if v.OK || !containsSubstring(v.Violations, "must be located under '~/src/worktrees/*'") {
			t.Fatalf("expected worker worktree outside ~/src/worktrees/* to be rejected, got %+v", v)
		}
	})
}

func TestUpstreamWorkflowRouterContract(t *testing.T) {
	g, err := guard.LoadEmbeddedContracts(contractFS, "./contracts/upstream")
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts(upstream): %v", err)
	}
	val, ok := g.Package("upstream")
	if !ok {
		t.Fatalf("missing package upstream")
	}
	ctx := g.Context()

	modSchema := val.LookupPath(cue.ParsePath("#WorkflowRouterJustModule"))
	if err := modSchema.Err(); err != nil {
		t.Fatalf("lookup #WorkflowRouterJustModule: %v", err)
	}
	recipeSchema := val.LookupPath(cue.ParsePath("#WorkflowRouterRecipe"))
	if err := recipeSchema.Err(); err != nil {
		t.Fatalf("lookup #WorkflowRouterRecipe: %v", err)
	}

	t.Run("valid_router_module", func(t *testing.T) {
		valid := ctx.CompileString(`{
			source:      "workflow/justfile"
			module_path: ""
			first:       "brain-ls"
			doc:         null
			groups:      ["readonly"]
			unexports:   []
			settings: {
				dotenv_load:     true
				dotenv_required: true
				dotenv_path:     "bootstrap.env"
				shell:           null
			}
			recipes: "brain-ls": {
				name:     "brain-ls"
				namepath: "brain-ls"
				private:  false
				doc:      "List staged brain entries"
				attributes: [
					"private",
					{group: "readonly"},
					{script: {command: "uv", arguments: ["run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc"]}},
				]
			}
			modules: {}
		}`)
		if err := modSchema.Unify(valid).Validate(cue.Concrete(true)); err != nil {
			t.Fatalf("expected valid router module to pass, got: %v", err)
		}
	})

	negCases := []struct {
		name  string
		attrs string
	}{
		{"empty_attrs", `[]`},
		{"one_attr", `[{group: "readonly"}]`},
		{"missing_script", `["private", {group: "readonly"}]`},
		{"missing_group", `["private", {script: {command: "uv", arguments: ["run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc"]}}]`},
		{"dup_group", `[{group: "readonly"}, {group: "mutating"}, {script: {command: "uv", arguments: ["run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc"]}}]`},
		{"dup_script", `[{group: "readonly"}, {script: {command: "uv", arguments: ["run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc"]}}, {script: {command: "uv", arguments: ["run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc"]}}]`},
		{"bad_script", `[{group: "readonly"}, {script: {command: "python3.15", arguments: ["-c", "crash"]}}]`},
		{"bare_script", `[{group: "readonly"}, "script"]`},
		{"bad_group", `[{group: "evil"}, {script: {command: "uv", arguments: ["run", "--python-preference", "only-system", "--with", "xonsh>=0.25", "xonsh", "--no-rc"]}}]`},
	}
	for _, tc := range negCases {
		t.Run("rejects_"+tc.name, func(t *testing.T) {
			fx := ctx.CompileString(`{
				name: "bad", namepath: "bad", private: false, doc: null
				attributes: ` + tc.attrs + `
			}`)
			if err := recipeSchema.Unify(fx).Validate(cue.Concrete(true)); err == nil {
				t.Fatalf("expected %s to be rejected, but validation succeeded", tc.name)
			}
		})
	}
}

func TestBrainWorkflowContracts(t *testing.T) {
	g, err := guard.LoadEmbeddedContracts(contractFS, "./contracts/brain_workflow")
	if err != nil {
		t.Fatalf("LoadEmbeddedContracts(brain_workflow): %v", err)
	}
	val, ok := g.Package("brain_workflow")
	if !ok {
		t.Fatalf("missing package brain_workflow")
	}
	ctx := g.Context()

	t.Run("brain_push_invocation", func(t *testing.T) {
		def := val.LookupPath(cue.ParsePath("#BrainPushInvocation"))
		good := ctx.CompileString(`{
			file: "/tmp/artifact.json"
			brain: "kernel"
			kind: "cross_brain_turn"
			stage_dir: "/tmp/stage"
			rclone_tpslimit: 4
			rclone_tpslimit_burst: 8
		}`)
		if err := def.Unify(good).Validate(cue.Concrete(true)); err != nil {
			t.Fatalf("expected valid #BrainPushInvocation, got: %v", err)
		}
		badBrain := ctx.CompileString(`{
			file: "/tmp/artifact.json"
			brain: "gemini"
			kind: "cross_brain_turn"
			stage_dir: "/tmp/stage"
			rclone_tpslimit: 4
			rclone_tpslimit_burst: 8
		}`)
		if err := def.Unify(badBrain).Validate(cue.Concrete(true)); err == nil {
			t.Fatalf("expected brain=gemini to be rejected")
		}
	})

	t.Run("bootstrap_env_contract", func(t *testing.T) {
		def := val.LookupPath(cue.ParsePath("#BootstrapEnvContract"))
		good := ctx.CompileString(`{
			CUE_VERSION: "v0.19.0-0.dev.0.20261225232148-95018159ac01"
			WEAVER_VERSION: "v0.30.0"
			UV_PYTHON_PREFERENCE: "only-system"
			XONSH_NO_FG_TAKEOVER: "1"
			BRAIN_PUSH_BIN: "brain-push"
			KERNEL_CONTRACTS_DIR: "src/kernel"
			LEDGER_STAGE_ROOT: ".local/share/external-observer/ledger"
		}`)
		if err := def.Unify(good).Validate(cue.Concrete(true)); err != nil {
			t.Fatalf("expected valid #BootstrapEnvContract, got: %v", err)
		}
		badPref := ctx.CompileString(`{
			CUE_VERSION: "v0.19.0-0.dev.0.20261225232148-95018159ac01"
			WEAVER_VERSION: "v0.30.0"
			UV_PYTHON_PREFERENCE: "managed"
			XONSH_NO_FG_TAKEOVER: "1"
			BRAIN_PUSH_BIN: "brain-push"
			KERNEL_CONTRACTS_DIR: "src/kernel"
			LEDGER_STAGE_ROOT: ".local/share/external-observer/ledger"
		}`)
		if err := def.Unify(badPref).Validate(cue.Concrete(true)); err == nil {
			t.Fatalf("expected managed Python preference to be rejected")
		}
	})

	t.Run("router_safety_policy", func(t *testing.T) {
		def := val.LookupPath(cue.ParsePath("#RouterSafetyPolicy"))
		good := ctx.CompileString(`{
			eval_timeout_ms: 150
			dry_run_default: true
			fail_closed: true
			block_subagent_direct_just: true
			block_subagent_brain_push_apply: true
		}`)
		if err := def.Unify(good).Validate(cue.Concrete(true)); err != nil {
			t.Fatalf("expected valid #RouterSafetyPolicy, got: %v", err)
		}
		badTimeout := ctx.CompileString(`{
			eval_timeout_ms: 151
			dry_run_default: true
			fail_closed: true
			block_subagent_direct_just: true
			block_subagent_brain_push_apply: true
		}`)
		if err := def.Unify(badTimeout).Validate(cue.Concrete(true)); err == nil {
			t.Fatalf("expected eval_timeout_ms=151 to be rejected")
		}
	})
}
