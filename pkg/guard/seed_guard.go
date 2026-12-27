package guard

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io/fs"

	"cuelang.org/go/cue"
)

// SeedAdmissionVerdict matches worktree.#SeedAdmissionVerdict.
type SeedAdmissionVerdict struct {
	Admitted   bool     `json:"admitted"`
	Violations []string `json:"violations"`
}

// WorktreeHygieneVerdict matches worktree.#WorktreeHygieneVerdict.
type WorktreeHygieneVerdict struct {
	OK         bool     `json:"ok"`
	Violations []string `json:"violations"`
}

// ImplementationVerdict matches implementation.#ImplementationVerdict.
type ImplementationVerdict struct {
	OK         bool     `json:"ok"`
	Violations []string `json:"violations"`
}

// MergeReadinessVerdict matches ci.#MergeReadinessVerdict.
type MergeReadinessVerdict struct {
	Eligible                  bool     `json:"eligible"`
	Decision                  string   `json:"decision"`
	HoldReasons               []string `json:"holdReasons"`
	RejectReasons             []string `json:"rejectReasons"`
	Reasons                   []string `json:"reasons"`
	MissingRequiredContexts   []string `json:"missingRequiredContexts"`
	DuplicateRequiredContexts []string `json:"duplicateRequiredContexts"`
}

// LoadSeedFlowContracts loads the full GitHub conversation -> HEAD:main seed
// contract stack (agy, tree, worktree, implementation, ci) from an fs.FS via
// load.Config.FS.
func LoadSeedFlowContracts(efs fs.FS) (*Guard, error) {
	return LoadEmbeddedContracts(
		efs,
		"./contracts/agy",
		"./contracts/tree",
		"./contracts/worktree",
		"./contracts/implementation",
		"./contracts/ci",
	)
}

func (g *Guard) requirePackage(name string) (cue.Value, error) {
	if g == nil || g.ctx == nil {
		return cue.Value{}, fmt.Errorf("guard is not initialized")
	}
	pkg, ok := g.pkgs[name]
	if !ok {
		return cue.Value{}, fmt.Errorf("%s contract package not loaded", name)
	}
	if err := pkg.Err(); err != nil {
		return cue.Value{}, fmt.Errorf("%s contract package invalid: %w", name, err)
	}
	return pkg, nil
}

func (g *Guard) compileStrictJSONObject(raw []byte, label string) (cue.Value, error) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 {
		return cue.Value{}, fmt.Errorf("%s JSON is empty", label)
	}
	if !json.Valid(trimmed) {
		return cue.Value{}, fmt.Errorf("%s is not valid JSON", label)
	}
	if trimmed[0] != '{' {
		return cue.Value{}, fmt.Errorf("%s must be a JSON object", label)
	}
	val := g.ctx.CompileBytes(trimmed)
	if err := val.Err(); err != nil {
		return cue.Value{}, fmt.Errorf("compile %s JSON: %w", label, err)
	}
	return val, nil
}

func decodeStrictVerdict(val cue.Value, dst any, label string) error {
	if err := val.Err(); err != nil {
		return fmt.Errorf("%s evaluation error: %w", label, err)
	}
	if err := val.Validate(cue.Concrete(true)); err != nil {
		return fmt.Errorf("%s verdict is not concrete: %w", label, err)
	}
	raw, err := val.MarshalJSON()
	if err != nil {
		return fmt.Errorf("marshal %s verdict: %w", label, err)
	}
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		return fmt.Errorf("decode %s verdict: %w", label, err)
	}
	return nil
}

func (g *Guard) validateSpanExportValue(attrs cue.Value, redactionEnabled bool) error {
	agyPkg, err := g.requirePackage("agy")
	if err != nil {
		return err
	}
	if err := attrs.Err(); err != nil {
		return fmt.Errorf("span attributes invalid: %w", err)
	}
	harness := g.ctx.CompileString(`@experiment(functions)
attrs: _
redactionEnabled: bool
allowed: #ValidateSpanExport(attrs, redactionEnabled)
`, cue.Scope(agyPkg))
	if err := harness.Err(); err != nil {
		return fmt.Errorf("compile #ValidateSpanExport harness: %w", err)
	}
	res := harness.
		FillPath(cue.ParsePath("attrs"), attrs).
		FillPath(cue.ParsePath("redactionEnabled"), redactionEnabled).
		LookupPath(cue.ParsePath("allowed"))
	if err := res.Err(); err != nil {
		return fmt.Errorf("evaluate #ValidateSpanExport: %w", err)
	}
	allowed, err := res.Bool()
	if err != nil {
		return fmt.Errorf("#ValidateSpanExport returned non-boolean result: %w", err)
	}
	if !allowed {
		return fmt.Errorf("span export rejected by agy.#ValidateSpanExport redaction check")
	}
	return nil
}

// ValidateSpanExport evaluates agy.#ValidateSpanExport(attrs, redactionEnabled)
// and fails closed on nil input, invalid attribute types, evaluation errors, or
// redaction leaks.
func (g *Guard) ValidateSpanExport(attrs map[string]any, redactionEnabled bool) error {
	if _, err := g.requirePackage("agy"); err != nil {
		return err
	}
	if attrs == nil {
		return fmt.Errorf("span attributes must not be nil")
	}
	raw, err := json.Marshal(attrs)
	if err != nil {
		return fmt.Errorf("marshal span attributes: %w", err)
	}
	attrsVal, err := g.compileStrictJSONObject(raw, "span attributes")
	if err != nil {
		return err
	}
	return g.validateSpanExportValue(attrsVal, redactionEnabled)
}

func (g *Guard) checkOptionalSpanRedaction(root cue.Value, path cue.Path, label string) error {
	attrs := root.LookupPath(path)
	if !attrs.Exists() {
		return nil
	}
	if err := g.validateSpanExportValue(attrs, true); err != nil {
		return fmt.Errorf("%s: %w", label, err)
	}
	return nil
}

// AdmitWorktreeSeed validates seedJSON against worktree.#SyntheticHeadSeed and
// policyJSON (or tree.defaultAgyTreePolicy when empty) against tree.#TreePolicy,
// then evaluates worktree.admitSeed fail-closed.
func (g *Guard) AdmitWorktreeSeed(seedJSON, policyJSON []byte) (SeedAdmissionVerdict, error) {
	wtPkg, err := g.requirePackage("worktree")
	if err != nil {
		return SeedAdmissionVerdict{}, err
	}
	treePkg, err := g.requirePackage("tree")
	if err != nil {
		return SeedAdmissionVerdict{}, err
	}

	seedVal, err := g.compileStrictJSONObject(seedJSON, "worktree seed")
	if err != nil {
		return SeedAdmissionVerdict{}, err
	}
	seedSchema := wtPkg.LookupPath(cue.ParsePath("#SyntheticHeadSeed"))
	if err := seedSchema.Err(); err != nil {
		return SeedAdmissionVerdict{}, fmt.Errorf("lookup #SyntheticHeadSeed: %w", err)
	}
	if err := seedSchema.Unify(seedVal).Validate(cue.Concrete(true)); err != nil {
		return SeedAdmissionVerdict{}, fmt.Errorf("worktree seed failed contract validation: %w", err)
	}

	var policyVal cue.Value
	if len(bytes.TrimSpace(policyJSON)) == 0 {
		policyVal = treePkg.LookupPath(cue.ParsePath("defaultAgyTreePolicy"))
		if err := policyVal.Err(); err != nil {
			return SeedAdmissionVerdict{}, fmt.Errorf("lookup defaultAgyTreePolicy: %w", err)
		}
	} else {
		rawPolicy, err := g.compileStrictJSONObject(policyJSON, "tree policy")
		if err != nil {
			return SeedAdmissionVerdict{}, err
		}
		policySchema := treePkg.LookupPath(cue.ParsePath("#TreePolicy"))
		if err := policySchema.Err(); err != nil {
			return SeedAdmissionVerdict{}, fmt.Errorf("lookup #TreePolicy: %w", err)
		}
		if err := policySchema.Unify(rawPolicy).Validate(cue.Concrete(true)); err != nil {
			return SeedAdmissionVerdict{}, fmt.Errorf("tree policy failed contract validation: %w", err)
		}
		policyVal = rawPolicy
	}

	harness := g.ctx.CompileString(`@experiment(functions)
seed: _
policy: _
result: admitSeed(seed, policy)
`, cue.Scope(wtPkg))
	if err := harness.Err(); err != nil {
		return SeedAdmissionVerdict{}, fmt.Errorf("compile admitSeed harness: %w", err)
	}
	res := harness.
		FillPath(cue.ParsePath("seed"), seedVal).
		FillPath(cue.ParsePath("policy"), policyVal).
		LookupPath(cue.ParsePath("result"))

	var verdict SeedAdmissionVerdict
	if err := decodeStrictVerdict(res, &verdict, "admitSeed"); err != nil {
		return SeedAdmissionVerdict{}, err
	}
	return verdict, nil
}

// ValidateWorktreeTopology validates topoJSON against
// worktree.#WorktreeTopologySnapshot and policyJSON (or
// worktree.defaultWorktreeHygienePolicy when empty) against
// worktree.#WorktreeHygienePolicy, then evaluates
// worktree.validateWorktreeTopology fail-closed.
func (g *Guard) ValidateWorktreeTopology(topoJSON, policyJSON []byte) (WorktreeHygieneVerdict, error) {
	wtPkg, err := g.requirePackage("worktree")
	if err != nil {
		return WorktreeHygieneVerdict{}, err
	}

	topoVal, err := g.compileStrictJSONObject(topoJSON, "worktree topology snapshot")
	if err != nil {
		return WorktreeHygieneVerdict{}, err
	}
	topoSchema := wtPkg.LookupPath(cue.ParsePath("#WorktreeTopologySnapshot"))
	if err := topoSchema.Err(); err != nil {
		return WorktreeHygieneVerdict{}, fmt.Errorf("lookup #WorktreeTopologySnapshot: %w", err)
	}
	if err := topoSchema.Unify(topoVal).Validate(cue.Concrete(true)); err != nil {
		return WorktreeHygieneVerdict{}, fmt.Errorf("worktree topology snapshot failed contract validation: %w", err)
	}

	var policyVal cue.Value
	if len(bytes.TrimSpace(policyJSON)) == 0 {
		policyVal = wtPkg.LookupPath(cue.ParsePath("defaultWorktreeHygienePolicy"))
		if err := policyVal.Err(); err != nil {
			return WorktreeHygieneVerdict{}, fmt.Errorf("lookup defaultWorktreeHygienePolicy: %w", err)
		}
	} else {
		rawPolicy, err := g.compileStrictJSONObject(policyJSON, "worktree hygiene policy")
		if err != nil {
			return WorktreeHygieneVerdict{}, err
		}
		policySchema := wtPkg.LookupPath(cue.ParsePath("#WorktreeHygienePolicy"))
		if err := policySchema.Err(); err != nil {
			return WorktreeHygieneVerdict{}, fmt.Errorf("lookup #WorktreeHygienePolicy: %w", err)
		}
		if err := policySchema.Unify(rawPolicy).Validate(cue.Concrete(true)); err != nil {
			return WorktreeHygieneVerdict{}, fmt.Errorf("worktree hygiene policy failed contract validation: %w", err)
		}
		policyVal = rawPolicy
	}

	harness := g.ctx.CompileString(`@experiment(functions)
snap: _
policy: _
result: validateWorktreeTopology(snap, policy)
`, cue.Scope(wtPkg))
	if err := harness.Err(); err != nil {
		return WorktreeHygieneVerdict{}, fmt.Errorf("compile validateWorktreeTopology harness: %w", err)
	}
	res := harness.
		FillPath(cue.ParsePath("snap"), topoVal).
		FillPath(cue.ParsePath("policy"), policyVal).
		LookupPath(cue.ParsePath("result"))

	var verdict WorktreeHygieneVerdict
	if err := decodeStrictVerdict(res, &verdict, "validateWorktreeTopology"); err != nil {
		return WorktreeHygieneVerdict{}, err
	}
	return verdict, nil
}

// ValidateImplementation validates envJSON against implementation.#ImplementationEnvelope
// (including closedness and span redaction via agy.#ValidateSpanExport) and
// evaluates implementation.validateImplementation fail-closed.
func (g *Guard) ValidateImplementation(envJSON []byte) (ImplementationVerdict, error) {
	implPkg, err := g.requirePackage("implementation")
	if err != nil {
		return ImplementationVerdict{}, err
	}
	if _, err := g.requirePackage("agy"); err != nil {
		return ImplementationVerdict{}, err
	}

	envVal, err := g.compileStrictJSONObject(envJSON, "implementation envelope")
	if err != nil {
		return ImplementationVerdict{}, err
	}
	schema := implPkg.LookupPath(cue.ParsePath("#ImplementationEnvelope"))
	if err := schema.Err(); err != nil {
		return ImplementationVerdict{}, fmt.Errorf("lookup #ImplementationEnvelope: %w", err)
	}
	unified := schema.Unify(envVal)
	if err := unified.Validate(cue.Concrete(true)); err != nil {
		return ImplementationVerdict{}, fmt.Errorf("implementation envelope failed contract validation: %w", err)
	}

	if err := g.checkOptionalSpanRedaction(
		envVal,
		cue.MakePath(cue.Str("telemetrySpan"), cue.Str("attributes")),
		"implementation telemetrySpan",
	); err != nil {
		return ImplementationVerdict{}, err
	}

	harness := g.ctx.CompileString(`@experiment(functions)
env: _
result: validateImplementation(env)
`, cue.Scope(implPkg))
	if err := harness.Err(); err != nil {
		return ImplementationVerdict{}, fmt.Errorf("compile validateImplementation harness: %w", err)
	}
	res := harness.
		FillPath(cue.ParsePath("env"), envVal).
		LookupPath(cue.ParsePath("result"))

	var verdict ImplementationVerdict
	if err := decodeStrictVerdict(res, &verdict, "validateImplementation"); err != nil {
		return ImplementationVerdict{}, err
	}
	return verdict, nil
}

func (g *Guard) prepareCIEvidenceAndPolicy(evJSON, policyJSON []byte) (cue.Value, cue.Value, cue.Value, error) {
	ciPkg, err := g.requirePackage("ci")
	if err != nil {
		return cue.Value{}, cue.Value{}, cue.Value{}, err
	}
	if _, err := g.requirePackage("agy"); err != nil {
		return cue.Value{}, cue.Value{}, cue.Value{}, err
	}

	evVal, err := g.compileStrictJSONObject(evJSON, "CI evidence")
	if err != nil {
		return cue.Value{}, cue.Value{}, cue.Value{}, err
	}
	evSchema := ciPkg.LookupPath(cue.ParsePath("#CIEvidence"))
	if err := evSchema.Err(); err != nil {
		return cue.Value{}, cue.Value{}, cue.Value{}, fmt.Errorf("lookup #CIEvidence: %w", err)
	}
	if err := evSchema.Unify(evVal).Validate(cue.Concrete(true)); err != nil {
		return cue.Value{}, cue.Value{}, cue.Value{}, fmt.Errorf("CI evidence failed contract validation: %w", err)
	}

	if err := g.checkOptionalSpanRedaction(
		evVal,
		cue.MakePath(cue.Str("impl"), cue.Str("telemetrySpan"), cue.Str("attributes")),
		"CI impl.telemetrySpan",
	); err != nil {
		return cue.Value{}, cue.Value{}, cue.Value{}, err
	}
	if err := g.checkOptionalSpanRedaction(
		evVal,
		cue.MakePath(cue.Str("telemetry"), cue.Str("contractSpan"), cue.Str("attributes")),
		"CI telemetry.contractSpan",
	); err != nil {
		return cue.Value{}, cue.Value{}, cue.Value{}, err
	}

	var policyVal cue.Value
	if len(bytes.TrimSpace(policyJSON)) == 0 {
		policyVal = ciPkg.LookupPath(cue.ParsePath("defaultCheckGatePolicy"))
		if err := policyVal.Err(); err != nil {
			return cue.Value{}, cue.Value{}, cue.Value{}, fmt.Errorf("lookup defaultCheckGatePolicy: %w", err)
		}
	} else {
		rawPolicy, err := g.compileStrictJSONObject(policyJSON, "check gate policy")
		if err != nil {
			return cue.Value{}, cue.Value{}, cue.Value{}, err
		}
		policySchema := ciPkg.LookupPath(cue.ParsePath("#CheckGatePolicy"))
		if err := policySchema.Err(); err != nil {
			return cue.Value{}, cue.Value{}, cue.Value{}, fmt.Errorf("lookup #CheckGatePolicy: %w", err)
		}
		if err := policySchema.Unify(rawPolicy).Validate(cue.Concrete(true)); err != nil {
			return cue.Value{}, cue.Value{}, cue.Value{}, fmt.Errorf("check gate policy failed contract validation: %w", err)
		}
		policyVal = rawPolicy
	}

	return ciPkg, evVal, policyVal, nil
}

// EvaluateMergeReadiness validates evJSON against ci.#CIEvidence and
// policyJSON (or ci.defaultCheckGatePolicy when empty) against
// ci.#CheckGatePolicy, enforces span redaction via agy.#ValidateSpanExport,
// and evaluates ci.evaluateMergeReadiness fail-closed.
func (g *Guard) EvaluateMergeReadiness(evJSON, policyJSON []byte) (MergeReadinessVerdict, error) {
	ciPkg, evVal, policyVal, err := g.prepareCIEvidenceAndPolicy(evJSON, policyJSON)
	if err != nil {
		return MergeReadinessVerdict{}, err
	}

	harness := g.ctx.CompileString(`@experiment(functions)
ev: _
policy: _
result: evaluateMergeReadiness(ev, policy)
`, cue.Scope(ciPkg))
	if err := harness.Err(); err != nil {
		return MergeReadinessVerdict{}, fmt.Errorf("compile evaluateMergeReadiness harness: %w", err)
	}
	res := harness.
		FillPath(cue.ParsePath("ev"), evVal).
		FillPath(cue.ParsePath("policy"), policyVal).
		LookupPath(cue.ParsePath("result"))

	var verdict MergeReadinessVerdict
	if err := decodeStrictVerdict(res, &verdict, "evaluateMergeReadiness"); err != nil {
		return MergeReadinessVerdict{}, err
	}
	switch verdict.Decision {
	case "ALLOW_MERGE":
		if !verdict.Eligible {
			return MergeReadinessVerdict{}, fmt.Errorf("inconsistent verdict: decision=ALLOW_MERGE with eligible=false")
		}
	case "HOLD", "REJECT":
		if verdict.Eligible {
			return MergeReadinessVerdict{}, fmt.Errorf("inconsistent verdict: decision=%s with eligible=true", verdict.Decision)
		}
	default:
		return MergeReadinessVerdict{}, fmt.Errorf("unexpected gate decision %q", verdict.Decision)
	}
	return verdict, nil
}

// CheckMergeEligibleGate validates evJSON and policyJSON (or
// ci.defaultCheckGatePolicy when empty) directly against ci.#MergeEligibleGate,
// returning a non-nil error unless decision is ALLOW_MERGE and eligible is true.
func (g *Guard) CheckMergeEligibleGate(evJSON, policyJSON []byte) error {
	ciPkg, evVal, policyVal, err := g.prepareCIEvidenceAndPolicy(evJSON, policyJSON)
	if err != nil {
		return err
	}
	gateDef := ciPkg.LookupPath(cue.ParsePath("#MergeEligibleGate"))
	if err := gateDef.Err(); err != nil {
		return fmt.Errorf("lookup #MergeEligibleGate: %w", err)
	}
	gate := gateDef.
		FillPath(cue.ParsePath("evidence"), evVal).
		FillPath(cue.ParsePath("policy"), policyVal)
	if err := gate.Validate(cue.Concrete(true)); err != nil {
		return fmt.Errorf("merge gate rejected: %w", err)
	}
	return nil
}
