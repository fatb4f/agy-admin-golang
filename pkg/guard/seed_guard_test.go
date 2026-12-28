package guard_test

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/agy-admin/agy-admin-go/pkg/guard"
)

const (
	testDigest     = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
	testBaseCommit = "1111111111111111111111111111111111111111"
	testHeadCommit = "2222222222222222222222222222222222222222"
)

func loadRepoGuard(t *testing.T) *guard.Guard {
	t.Helper()
	repoRoot := filepath.Join("..", "..")
	g, err := guard.LoadBasicWorkflowContracts(os.DirFS(repoRoot))
	if err != nil {
		t.Fatalf("LoadBasicWorkflowContracts: %v", err)
	}
	return g
}

func mustJSON(t *testing.T, v any) []byte {
	t.Helper()
	raw, err := json.Marshal(v)
	if err != nil {
		t.Fatalf("json.Marshal: %v", err)
	}
	return raw
}

func sampleSeed(role, branch string, locked bool) map[string]any {
	baseRef := "refs/heads/integration/main"
	if role == "integration" || role == "seed" {
		baseRef = "refs/heads/main"
	}
	return map[string]any{
		"seedId": "seed-unit-001",
		"conversation": map[string]any{
			"conversationId": "conv-unit-001",
			"surface":        "cli",
			"promptDigest":   testDigest,
		},
		"repository":   "https://github.com/example-org/example-repo.git",
		"baseRef":      baseRef,
		"baseCommit":   testBaseCommit,
		"targetRole":   role,
		"targetBranch": branch,
		"worktreePath": "/home/dev/src/worktrees/example-repo/unit",
		"locked":       locked,
		"storage":      "memory",
		"treeSnapshot": map[string]any{
			"repo":      "https://github.com/example-org/example-repo.git",
			"ref":       baseRef,
			"commitOID": testBaseCommit,
			"entries": []map[string]any{
				{"path": "contracts/basic_workflow/main.cue", "kind": "file", "mode": "0644"},
			},
		},
	}
}

func sampleMilestone() map[string]any {
	return map[string]any{
		"number": 1,
		"state":  "OPEN",
		"title":  "Basic Workflow Contracts",
	}
}

func sampleEnvelope() map[string]any {
	result := map[string]any{
		"conversation_id":  "conv-unit-001",
		"status":           "success",
		"response":         "ok",
		"duration_seconds": 1.5,
		"num_turns":        1,
		"usage": map[string]any{
			"input_tokens":      10,
			"output_tokens":     5,
			"thinking_tokens":   0,
			"cache_read_tokens": 0,
			"total_tokens":      15,
		},
	}
	return map[string]any{
		"conversation": map[string]any{
			"seedId": "seed-unit-001",
			"conversation": map[string]any{
				"conversationId": "conv-unit-001",
				"surface":        "cli",
				"promptDigest":   testDigest,
			},
			"execution": map[string]any{
				"conversationId": "conv-unit-001",
				"surface":        "cli",
				"promptDigest":   testDigest,
				"events": []map[string]any{
					{"event": "result", "result": result},
				},
				"result": result,
			},
			"headCommit": testHeadCommit,
		},
		"planning": map[string]any{
			"milestone": map[string]any{
				"graphqlMilestone": sampleMilestone(),
			},
			"parentIssue": map[string]any{
				"graphqlIssue": map[string]any{
					"id":     "I_unit_001",
					"number": 7,
					"state":  "OPEN",
					"title":  "Unit test issue",
				},
				"milestone": sampleMilestone(),
			},
			"subIssues": []map[string]any{
				{
					"parentIssueNumber": 7,
					"graphqlIssue": map[string]any{
						"id":     "I_unit_002",
						"number": 8,
						"state":  "OPEN",
						"title":  "Unit sub-issue",
					},
					"milestone": sampleMilestone(),
				},
			},
			"activeSubIssueNumber": 8,
		},
		"worktree": map[string]any{
			"seed": sampleSeed("feature", "feat/unit-guard", false),
		},
		"pullRequest": map[string]any{
			"repository": "example-org/example-repo",
			"number":     70,
			"headBranch": "feat/unit-guard",
			"baseBranch": "integration/main",
			"headCommit": testHeadCommit,
			"baseCommit": testBaseCommit,
			"draft":      false,
			"state":      "OPEN",
			"graphqlPR": map[string]any{
				"number":           70,
				"title":            "feat: unit guard",
				"state":            "OPEN",
				"headRefName":      "feat/unit-guard",
				"baseRefName":      "integration/main",
				"headRefOid":       testHeadCommit,
				"baseRefOid":       testBaseCommit,
				"isDraft":          false,
				"mergeable":        "MERGEABLE",
				"mergeStateStatus": "CLEAN",
			},
			"cliView": map[string]any{
				"number":      70,
				"title":       "feat: unit guard",
				"state":       "OPEN",
				"headRefName": "feat/unit-guard",
				"baseRefName": "integration/main",
				"headRefOid":  testHeadCommit,
				"baseRefOid":  testBaseCommit,
				"isDraft":     false,
			},
			"reviews": []map[string]any{
				{
					"review": map[string]any{
						"id":     "PRR_unit_001",
						"state":  "APPROVED",
						"commit": map[string]any{"oid": testHeadCommit},
					},
				},
			},
			"closingIssueNumbers": []int{8},
		},
		"status": "approved",
		"telemetrySpan": map[string]any{
			"spanName": "agy.contract.validate contracts/basic_workflow",
			"attributes": map[string]any{
				"agy.surface":           "cli",
				"agy.contract.package":  "contracts/basic_workflow",
				"agy.contract.admitted": true,
				"agy.conversation.id":   "conv-unit-001",
			},
		},
		"stageSpans": []map[string]any{
			{
				"stage": "conversation",
				"span": map[string]any{
					"spanName": "agy.workflow.conversation conv-unit-001",
					"attributes": map[string]any{
						"agy.surface":                    "cli",
						"agy.conversation.id":            "conv-unit-001",
						"agy.conversation.prompt_digest": testDigest,
						"agy.workflow.stage":             "conversation",
					},
				},
			},
		},
	}
}

func sampleEvidence() map[string]any {
	return map[string]any{
		"targetCommit":    testHeadCommit,
		"baseCommit":      testBaseCommit,
		"expectedBaseRef": "integration/main",
		"workflow":        sampleEnvelope(),
		"graphqlCheckRuns": []map[string]any{
			{
				"headSha": testHeadCommit,
				"checkRun": map[string]any{
					"name":       "cue-vet",
					"status":     "COMPLETED",
					"conclusion": "SUCCESS",
					"isRequired": true,
					"checkSuite": map[string]any{"commit": map[string]any{"oid": testHeadCommit}},
				},
			},
			{
				"headSha": testHeadCommit,
				"checkRun": map[string]any{
					"name":       "go-test",
					"status":     "COMPLETED",
					"conclusion": "SUCCESS",
					"isRequired": true,
					"checkSuite": map[string]any{"commit": map[string]any{"oid": testHeadCommit}},
				},
			},
			{
				"headSha": testHeadCommit,
				"checkRun": map[string]any{
					"name":       "weaver-check",
					"status":     "COMPLETED",
					"conclusion": "SUCCESS",
					"isRequired": true,
					"checkSuite": map[string]any{"commit": map[string]any{"oid": testHeadCommit}},
				},
			},
		},
		"cliChecks": map[string]any{
			"headSha":  testHeadCommit,
			"exitCode": 0,
			"checks": []map[string]any{
				{"name": "cue-vet", "bucket": "pass", "state": "SUCCESS"},
				{"name": "go-test", "bucket": "pass", "state": "SUCCESS"},
				{"name": "weaver-check", "bucket": "pass", "state": "SUCCESS"},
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
			"commitOID":          testHeadCommit,
			"conversationId":     "conv-unit-001",
			"promptDigest":       testDigest,
			"surface":            "cli",
			"contractPackage":    "contracts/basic_workflow",
			"runId":              "run-unit-001",
			"fresh":              true,
			"assignedChecksOnce": true,
			"redactionClean":     true,
			"contractSpan": map[string]any{
				"spanName": "agy.contract.validate contracts/basic_workflow",
				"attributes": map[string]any{
					"agy.surface":           "cli",
					"agy.contract.package":  "contracts/basic_workflow",
					"agy.contract.admitted": true,
					"agy.conversation.id":   "conv-unit-001",
				},
			},
		},
		"requestedMergeMethod": "merge",
	}
}

func sampleTopology(mergedWorker bool) map[string]any {
	return map[string]any{
		"repository":        "https://github.com/example-org/example-repo.git",
		"integrationBranch": "integration/main",
		"worktrees": []map[string]any{
			{
				"path":                  "/srv/repos/example-repo",
				"role":                  "main",
				"branch":                "main",
				"headCommit":            testBaseCommit,
				"locked":                false,
				"prunable":              false,
				"clean":                 true,
				"mergedIntoIntegration": false,
				"mergedIntoMain":        false,
			},
			{
				"path":                  "/home/dev/src/worktrees/example-repo/integration-main",
				"role":                  "integration",
				"branch":                "integration/main",
				"headCommit":            testBaseCommit,
				"locked":                true,
				"prunable":              false,
				"clean":                 true,
				"mergedIntoIntegration": false,
				"mergedIntoMain":        false,
			},
			{
				"path":                  "/home/dev/src/worktrees/example-repo/feat-unit-guard",
				"role":                  "feature",
				"branch":                "feat/unit-guard",
				"headCommit":            testHeadCommit,
				"locked":                false,
				"prunable":              false,
				"clean":                 true,
				"mergedIntoIntegration": mergedWorker,
				"mergedIntoMain":        false,
			},
		},
	}
}

func TestGuardNilAndMissingPackagesFailClosed(t *testing.T) {
	cases := []struct {
		name string
		g    *guard.Guard
	}{
		{"nil_guard", nil},
		{"empty_guard", &guard.Guard{}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if err := tc.g.ValidateSpanExport(map[string]any{"gen_ai.tool.name": "git_status"}, true); err == nil {
				t.Fatalf("ValidateSpanExport expected error, got nil")
			}
			if _, err := tc.g.AdmitWorktreeSeed([]byte(`{}`), nil); err == nil {
				t.Fatalf("AdmitWorktreeSeed expected error, got nil")
			}
			if _, err := tc.g.ValidateWorktreeTopology([]byte(`{}`), nil); err == nil {
				t.Fatalf("ValidateWorktreeTopology expected error, got nil")
			}
			if _, err := tc.g.ValidateBasicWorkflow([]byte(`{}`)); err == nil {
				t.Fatalf("ValidateBasicWorkflow expected error, got nil")
			}
			if _, err := tc.g.EvaluateMergeReadiness([]byte(`{}`), nil); err == nil {
				t.Fatalf("EvaluateMergeReadiness expected error, got nil")
			}
			if err := tc.g.CheckMergeEligibleGate([]byte(`{}`), nil); err == nil {
				t.Fatalf("CheckMergeEligibleGate expected error, got nil")
			}
		})
	}
}

func TestGuardValidateSpanExport(t *testing.T) {
	g := loadRepoGuard(t)

	t.Run("clean_attrs_pass", func(t *testing.T) {
		attrs := map[string]any{
			"gen_ai.operation.name": "execute_tool",
			"gen_ai.tool.name":      "git_status",
		}
		if err := g.ValidateSpanExport(attrs, true); err != nil {
			t.Fatalf("expected clean attrs to pass, got: %v", err)
		}
	})

	for _, key := range []string{"gen_ai.prompt", "gen_ai.completion", "gen_ai.tool.call.arguments"} {
		t.Run("redacted_key_fails_"+key, func(t *testing.T) {
			attrs := map[string]any{
				"gen_ai.operation.name": "execute_tool",
				key:                     "sensitive",
			}
			if err := g.ValidateSpanExport(attrs, true); err == nil {
				t.Fatalf("expected redacted key %q to fail when redactionEnabled=true", key)
			}
		})
	}

	t.Run("redaction_disabled_allows_key", func(t *testing.T) {
		attrs := map[string]any{
			"gen_ai.operation.name": "execute_tool",
			"gen_ai.prompt":         "debug",
		}
		if err := g.ValidateSpanExport(attrs, false); err != nil {
			t.Fatalf("expected redactionEnabled=false to allow key, got: %v", err)
		}
	})

	t.Run("nil_attrs_fails_closed", func(t *testing.T) {
		if err := g.ValidateSpanExport(nil, true); err == nil {
			t.Fatalf("expected nil attrs to fail closed")
		}
	})

	t.Run("wrong_attribute_type_fails_closed", func(t *testing.T) {
		attrs := map[string]any{
			"agy.contract.admitted": "not-a-bool",
		}
		if err := g.ValidateSpanExport(attrs, true); err == nil {
			t.Fatalf("expected wrong attribute type to fail closed")
		}
	})
}

func TestGuardStrictJSONAndClosednessFailClosed(t *testing.T) {
	g := loadRepoGuard(t)
	badInputs := [][]byte{
		nil,
		[]byte("   "),
		[]byte(`{bad json`),
		[]byte(`[]`),
		[]byte(`null`),
		[]byte(`{a: _}`),
	}
	for _, raw := range badInputs {
		if _, err := g.AdmitWorktreeSeed(raw, nil); err == nil {
			t.Fatalf("AdmitWorktreeSeed accepted invalid input %q", string(raw))
		}
		if _, err := g.ValidateWorktreeTopology(raw, nil); err == nil {
			t.Fatalf("ValidateWorktreeTopology accepted invalid input %q", string(raw))
		}
		if _, err := g.ValidateBasicWorkflow(raw); err == nil {
			t.Fatalf("ValidateBasicWorkflow accepted invalid input %q", string(raw))
		}
		if _, err := g.EvaluateMergeReadiness(raw, nil); err == nil {
			t.Fatalf("EvaluateMergeReadiness accepted invalid input %q", string(raw))
		}
		if err := g.CheckMergeEligibleGate(raw, nil); err == nil {
			t.Fatalf("CheckMergeEligibleGate accepted invalid input %q", string(raw))
		}
	}

	validSeed := mustJSON(t, sampleSeed("integration", "integration/main", true))
	if _, err := g.AdmitWorktreeSeed(validSeed, []byte(`{bad`)); err == nil {
		t.Fatalf("expected malformed policyJSON to fail closed")
	}
	if _, err := g.AdmitWorktreeSeed(validSeed, []byte(`{"unknownPolicy": true}`)); err == nil {
		t.Fatalf("expected unknown tree policy field to fail closed")
	}

	validTopo := mustJSON(t, sampleTopology(false))
	if _, err := g.ValidateWorktreeTopology(validTopo, []byte(`{bad`)); err == nil {
		t.Fatalf("expected malformed worktree hygiene policyJSON to fail closed")
	}
	if _, err := g.ValidateWorktreeTopology(validTopo, []byte(`{"unknownPolicy": true}`)); err == nil {
		t.Fatalf("expected unknown worktree hygiene policy field to fail closed")
	}
	unknownFieldTopo := sampleTopology(false)
	unknownFieldTopo["unexpectedField"] = true
	if _, err := g.ValidateWorktreeTopology(mustJSON(t, unknownFieldTopo), nil); err == nil {
		t.Fatalf("expected unknown field on worktree topology snapshot to fail closed")
	}

	validEv := mustJSON(t, sampleEvidence())
	if _, err := g.EvaluateMergeReadiness(validEv, []byte(`{bad`)); err == nil {
		t.Fatalf("expected malformed check gate policyJSON to fail closed")
	}
	if _, err := g.EvaluateMergeReadiness(validEv, []byte(`{"unknownPolicy": true}`)); err == nil {
		t.Fatalf("expected unknown check gate policy field to fail closed")
	}
}

func TestGuardLoadBasicWorkflowContractsFromFS(t *testing.T) {
	g := loadRepoGuard(t)

	verdict, err := g.AdmitWorktreeSeed(mustJSON(t, sampleSeed("integration", "integration/main", true)), nil)
	if err != nil {
		t.Fatalf("AdmitWorktreeSeed valid: %v", err)
	}
	if !verdict.Admitted || len(verdict.Violations) != 0 {
		t.Fatalf("expected admitted=true, got %+v", verdict)
	}

	unlocked, err := g.AdmitWorktreeSeed(mustJSON(t, sampleSeed("integration", "integration/main", false)), nil)
	if err != nil {
		t.Fatalf("AdmitWorktreeSeed unlocked: %v", err)
	}
	if unlocked.Admitted || len(unlocked.Violations) == 0 {
		t.Fatalf("expected unlocked integration seed rejected, got %+v", unlocked)
	}

	wfVerdict, err := g.ValidateBasicWorkflow(mustJSON(t, sampleEnvelope()))
	if err != nil {
		t.Fatalf("ValidateBasicWorkflow valid: %v", err)
	}
	if !wfVerdict.OK || len(wfVerdict.Violations) != 0 {
		t.Fatalf("expected ok=true, got %+v", wfVerdict)
	}

	t.Run("missing_parent_milestone_rejected", func(t *testing.T) {
		env := sampleEnvelope()
		parent := env["planning"].(map[string]any)["parentIssue"].(map[string]any)
		delete(parent, "milestone")
		v, err := g.ValidateBasicWorkflow(mustJSON(t, env))
		if err != nil {
			t.Fatalf("ValidateBasicWorkflow missing milestone error: %v", err)
		}
		if v.OK || len(v.Violations) == 0 {
			t.Fatalf("expected missing parent milestone rejected, got %+v", v)
		}
	})

	t.Run("sub_issue_milestone_mismatch_rejected", func(t *testing.T) {
		env := sampleEnvelope()
		sub := env["planning"].(map[string]any)["subIssues"].([]map[string]any)[0]
		sub["milestone"] = map[string]any{
			"number": 99,
			"state":  "OPEN",
			"title":  "Wrong Milestone",
		}
		v, err := g.ValidateBasicWorkflow(mustJSON(t, env))
		if err != nil {
			t.Fatalf("ValidateBasicWorkflow sub-issue milestone mismatch error: %v", err)
		}
		if v.OK || len(v.Violations) == 0 {
			t.Fatalf("expected sub-issue milestone mismatch rejected, got %+v", v)
		}
	})

	t.Run("worker_seeded_from_main_rejected", func(t *testing.T) {
		seed := sampleSeed("feature", "feat/unit-guard", false)
		seed["baseRef"] = "refs/heads/main"
		seed["treeSnapshot"].(map[string]any)["ref"] = "refs/heads/main"
		v, err := g.AdmitWorktreeSeed(mustJSON(t, seed), nil)
		if err != nil {
			t.Fatalf("AdmitWorktreeSeed worker from main error: %v", err)
		}
		if v.Admitted || len(v.Violations) == 0 {
			t.Fatalf("expected worker worktree seeded from main to be rejected, got %+v", v)
		}
	})

	t.Run("worker_closing_parent_issue_rejected", func(t *testing.T) {
		env := sampleEnvelope()
		env["pullRequest"].(map[string]any)["closingIssueNumbers"] = []int{7, 8}
		v, err := g.ValidateBasicWorkflow(mustJSON(t, env))
		if err != nil {
			t.Fatalf("ValidateBasicWorkflow worker closing parent error: %v", err)
		}
		if v.OK || len(v.Violations) == 0 {
			t.Fatalf("expected worker PR closing parent issue directly to be rejected, got %+v", v)
		}
	})

	t.Run("stage_span_redaction_leak_fails_closed", func(t *testing.T) {
		env := sampleEnvelope()
		stageSpans := env["stageSpans"].([]map[string]any)
		attrs := stageSpans[0]["span"].(map[string]any)["attributes"].(map[string]any)
		attrs["gen_ai.prompt"] = "raw prompt secret"
		if _, err := g.ValidateBasicWorkflow(mustJSON(t, env)); err == nil {
			t.Fatalf("expected unredacted stageSpan attribute to fail closed")
		}
	})

	ciVerdict, err := g.EvaluateMergeReadiness(mustJSON(t, sampleEvidence()), nil)
	if err != nil {
		t.Fatalf("EvaluateMergeReadiness valid: %v", err)
	}
	if !ciVerdict.Eligible || ciVerdict.Decision != "ALLOW_MERGE" {
		t.Fatalf("expected ALLOW_MERGE, got %+v", ciVerdict)
	}

	if err := g.CheckMergeEligibleGate(mustJSON(t, sampleEvidence()), nil); err != nil {
		t.Fatalf("CheckMergeEligibleGate valid: %v", err)
	}

	missingTelemetry := sampleEvidence()
	delete(missingTelemetry, "telemetry")
	if err := g.CheckMergeEligibleGate(mustJSON(t, missingTelemetry), nil); err == nil {
		t.Fatalf("expected CheckMergeEligibleGate to fail when telemetry is missing")
	}

	t.Run("missing_weaver_check_holds", func(t *testing.T) {
		ev := sampleEvidence()
		ev["graphqlCheckRuns"] = ev["graphqlCheckRuns"].([]map[string]any)[:2]
		ev["cliChecks"] = map[string]any{
			"headSha":  testHeadCommit,
			"exitCode": 0,
			"checks": []map[string]any{
				{"name": "cue-vet", "bucket": "pass", "state": "SUCCESS"},
				{"name": "go-test", "bucket": "pass", "state": "SUCCESS"},
			},
		}
		v, err := g.EvaluateMergeReadiness(mustJSON(t, ev), nil)
		if err != nil {
			t.Fatalf("EvaluateMergeReadiness missing weaver-check: %v", err)
		}
		if v.Eligible || v.Decision != "HOLD" || len(v.MissingRequiredContexts) != 1 || v.MissingRequiredContexts[0] != "weaver-check" {
			t.Fatalf("expected HOLD with missingRequiredContexts=[weaver-check], got %+v", v)
		}
	})
}

func TestGuardValidateTree(t *testing.T) {
	g := loadRepoGuard(t)

	makeSnap := func(entries []map[string]any) map[string]any {
		return map[string]any{
			"repo":         "https://github.com/example-org/example-repo.git",
			"ref":          "refs/heads/integration/main",
			"commitOID":    testHeadCommit,
			"entries":      entries,
			"untracked":    []string{},
			"ignoredDirty": []string{},
		}
	}

	t.Run("valid_tree_passes", func(t *testing.T) {
		snap := makeSnap([]map[string]any{
			{"path": "go.mod", "kind": "file", "mode": "100644"},
			{"path": "contracts/basic_workflow/main.cue", "kind": "file", "mode": "100644"},
		})
		v, err := g.ValidateTree(mustJSON(t, snap), nil)
		if err != nil {
			t.Fatalf("ValidateTree valid: %v", err)
		}
		if !v.OK || len(v.Violations) != 0 {
			t.Fatalf("expected OK=true with no violations, got %+v", v)
		}
	})

	t.Run("disallowed_root_and_dotenv_rejected", func(t *testing.T) {
		snap := makeSnap([]map[string]any{
			{"path": "scratch/temp.txt", "kind": "file", "mode": "100644"},
			{"path": "pkg/.env.local", "kind": "file", "mode": "100644"},
		})
		v, err := g.ValidateTree(mustJSON(t, snap), nil)
		if err != nil {
			t.Fatalf("ValidateTree invalid entries: %v", err)
		}
		if v.OK || len(v.Violations) < 2 {
			t.Fatalf("expected OK=false with >=2 violations, got %+v", v)
		}
	})
}

func TestGuardValidateWorktreeTopology(t *testing.T) {
	g := loadRepoGuard(t)

	t.Run("valid_topology_passes", func(t *testing.T) {
		v, err := g.ValidateWorktreeTopology(mustJSON(t, sampleTopology(false)), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology valid: %v", err)
		}
		if !v.OK || len(v.Violations) != 0 {
			t.Fatalf("expected OK=true with no violations, got %+v", v)
		}
	})

	t.Run("unpruned_merged_worker_rejected", func(t *testing.T) {
		v, err := g.ValidateWorktreeTopology(mustJSON(t, sampleTopology(true)), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology merged worker: %v", err)
		}
		if v.OK || len(v.Violations) == 0 {
			t.Fatalf("expected unpruned merged worker worktree to fail, got %+v", v)
		}
	})

	t.Run("non_main_worktree_outside_worktrees_root_rejected", func(t *testing.T) {
		topo := sampleTopology(false)
		worktrees := topo["worktrees"].([]map[string]any)
		worktrees[1]["path"] = "/home/dev/src/agy-admin-golang-worktrees/integration-main"

		v, err := g.ValidateWorktreeTopology(mustJSON(t, topo), nil)
		if err != nil {
			t.Fatalf("ValidateWorktreeTopology outside root: %v", err)
		}
		const wantSubstr = "must be located under '~/src/worktrees/*'"
		var matched bool
		for _, viol := range v.Violations {
			if strings.Contains(viol, wantSubstr) {
				matched = true
				break
			}
		}
		if v.OK || !matched {
			t.Fatalf("expected OK=false with violation containing %q, got %+v", wantSubstr, v)
		}
	})
}

func TestGuardAdmitWorktreeSeedWorktreePathRoot(t *testing.T) {
	g := loadRepoGuard(t)

	validPaths := []struct {
		name string
		path string
	}{
		{"absolute_home_path", "/home/dev/src/worktrees/example-repo/unit"},
		{"tilde_home_path", "~/src/worktrees/example-repo/unit"},
	}
	for _, tc := range validPaths {
		t.Run("accepts_"+tc.name, func(t *testing.T) {
			seed := sampleSeed("feature", "feat/unit-guard", false)
			seed["worktreePath"] = tc.path
			verdict, err := g.AdmitWorktreeSeed(mustJSON(t, seed), nil)
			if err != nil {
				t.Fatalf("AdmitWorktreeSeed(%q) unexpected error: %v", tc.path, err)
			}
			if !verdict.Admitted || len(verdict.Violations) != 0 {
				t.Fatalf("AdmitWorktreeSeed(%q) expected admitted=true, got %+v", tc.path, verdict)
			}
		})
	}

	invalidPaths := []struct {
		name string
		path string
	}{
		{"srv_worktrees", "/srv/worktrees/example-repo/unit"},
		{"sibling_worktrees_dir", "/home/dev/src/agy-admin-golang-worktrees/unit"},
		{"parent_traversal", "/home/dev/src/worktrees/../escape"},
		{"root_dir_trailing_slash", "/home/dev/src/worktrees/"},
		{"trailing_slash", "/home/dev/src/worktrees/example-repo/unit/"},
		{"double_slash", "/home/dev/src/worktrees/example-repo//unit"},
	}
	for _, tc := range invalidPaths {
		t.Run("rejects_"+tc.name, func(t *testing.T) {
			seed := sampleSeed("feature", "feat/unit-guard", false)
			seed["worktreePath"] = tc.path
			if verdict, err := g.AdmitWorktreeSeed(mustJSON(t, seed), nil); err == nil {
				t.Fatalf("AdmitWorktreeSeed(%q) expected fail-closed error, got verdict %+v", tc.path, verdict)
			}
		})
	}
}
