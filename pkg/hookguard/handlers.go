package hookguard

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

var tokenSplitRe = regexp.MustCompile(`[\s_\-/:.]+`)

var nonTextExtensions = map[string]bool{
	".png": true, ".jpg": true, ".jpeg": true, ".gif": true, ".webp": true,
	".svg": true, ".ico": true, ".bmp": true, ".tiff": true, ".avif": true,
	".pdf": true, ".mp3": true, ".wav": true, ".ogg": true, ".flac": true,
	".m4a": true, ".aac": true, ".mp4": true, ".webm": true, ".mov": true,
	".avi": true, ".mkv": true, ".zip": true, ".tar": true, ".gz": true,
	".bz2": true, ".xz": true, ".zst": true, ".7z": true, ".whl": true,
	".so": true, ".dylib": true, ".dll": true, ".exe": true, ".bin": true,
	".wasm": true, ".pyc": true, ".parquet": true, ".db": true,
	".sqlite": true, ".sqlite3": true,
}

// ToolCall models the nested toolCall object in PreToolUse / PostToolUse payloads.
type ToolCall struct {
	ID   string         `json:"id,omitempty"`
	Name string         `json:"name,omitempty"`
	Args map[string]any `json:"args,omitempty"`
}

// HookInput models the camelCase Antigravity hook stdin JSON payload.
type HookInput struct {
	ConversationID        string    `json:"conversationId,omitempty"`
	RootConversationID    string    `json:"rootConversationId,omitempty"`
	WorkspacePaths        []string  `json:"workspacePaths,omitempty"`
	TranscriptPath        string    `json:"transcriptPath,omitempty"`
	ArtifactDirectoryPath string    `json:"artifactDirectoryPath,omitempty"`
	ModelName             string    `json:"modelName,omitempty"`
	LastUserInput         string    `json:"lastUserInput,omitempty"`
	HookEventName         string    `json:"hookEventName,omitempty"`
	Cwd                   string    `json:"cwd,omitempty"`
	InvocationNum         int       `json:"invocationNum,omitempty"`
	InitialNumSteps       int       `json:"initialNumSteps,omitempty"`
	StepIdx               int       `json:"stepIdx,omitempty"`
	ExecutionNum          int       `json:"executionNum,omitempty"`
	TerminationReason     string    `json:"terminationReason,omitempty"`
	Error                 string    `json:"error,omitempty"`
	FullyIdle             bool      `json:"fullyIdle,omitempty"`
	ContinuationActive    bool      `json:"continuationActive,omitempty"`
	ToolCall              *ToolCall `json:"toolCall,omitempty"`
}

// PreToolUseOutput matches agy.#PreToolUseOutput (strict camelCase protojson).
type PreToolUseOutput struct {
	Decision            string         `json:"decision,omitempty"`
	Reason              string         `json:"reason,omitempty"`
	PermissionOverrides []string       `json:"permissionOverrides,omitempty"`
	Overwrite           map[string]any `json:"overwrite,omitempty"`
}

// ErrorMessageStep matches the nested errorMessage step shape for PreInvocation.
type ErrorMessageStep struct {
	UserMessage string `json:"userMessage"`
}

// InjectStep matches agy.#InjectStep.
type InjectStep struct {
	ErrorMessage *ErrorMessageStep `json:"errorMessage,omitempty"`
}

// PreInvocationOutput matches agy.#PreInvocationOutput (strict camelCase protojson).
type PreInvocationOutput struct {
	InjectSteps         []InjectStep `json:"injectSteps,omitempty"`
	TerminationBehavior string       `json:"terminationBehavior,omitempty"`
}

// StopOutput matches agy.#StopOutput (strict camelCase protojson).
type StopOutput struct {
	Decision string `json:"decision"`
	Reason   string `json:"reason,omitempty"`
}

func normalizeTokens(value string) []string {
	raw := tokenSplitRe.Split(strings.ToLower(strings.TrimSpace(value)), -1)
	out := make([]string, 0, len(raw))
	for _, tok := range raw {
		if tok != "" {
			out = append(out, tok)
		}
	}
	return out
}

// IsBlockedModel checks whether model matches any blocked model pattern.
func IsBlockedModel(model string, blockedModels []string) bool {
	if strings.TrimSpace(model) == "" {
		return false
	}
	modelTokens := normalizeTokens(model)
	modelNorm := strings.Join(modelTokens, "-")
	modelSet := make(map[string]bool, len(modelTokens))
	for _, t := range modelTokens {
		modelSet[t] = true
	}
	for _, pattern := range blockedModels {
		patTokens := normalizeTokens(pattern)
		if len(patTokens) == 0 {
			continue
		}
		patNorm := strings.Join(patTokens, "-")
		if strings.Contains(modelNorm, patNorm) {
			return true
		}
		allMatch := true
		for _, pt := range patTokens {
			if !modelSet[pt] {
				allMatch = false
				break
			}
		}
		if allMatch {
			return true
		}
	}
	return false
}

// IsBlockedRole checks whether any normalized token of label matches blockedRoles.
func IsBlockedRole(label string, blockedRoles []string) bool {
	if strings.TrimSpace(label) == "" {
		return false
	}
	tokens := normalizeTokens(label)
	tokSet := make(map[string]bool, len(tokens))
	for _, t := range tokens {
		tokSet[t] = true
	}
	for _, role := range blockedRoles {
		if r := strings.ToLower(strings.TrimSpace(role)); r != "" && tokSet[r] {
			return true
		}
	}
	return false
}

// HandlePreInvocation enforces blocked models, per-turn invocation ceiling, and
// active swarm step ceiling.
func HandlePreInvocation(input HookInput, resolved ResolvedPolicy) (PreInvocationOutput, error) {
	p := resolved.Policy
	if IsBlockedModel(input.ModelName, p.BlockedModels) {
		return terminateOutput(fmt.Sprintf(
			"Blocked model %q by agy-admin policy (%s). Use a Gemini worker model to preserve quota.",
			input.ModelName, policyLabel(resolved),
		)), nil
	}
	if input.InvocationNum >= p.MaxTurnInvocations {
		return terminateOutput(fmt.Sprintf(
			"Turn invocation ceiling (%d) reached. Post state and stop.",
			p.MaxTurnInvocations,
		)), nil
	}

	swarmExceeded := false
	_, err := UpdateLedger(input.ArtifactDirectoryPath, input.RootConversationID, input.ConversationID, func(state *LedgerState) {
		// Reset wave counters when the human starts a new user prompt (invocationNum == 0
		// with a distinct non-empty lastUserInput). Autonomous swarm/subagent wakeups
		// preserve wave accounting across turns.
		if input.InvocationNum == 0 && input.LastUserInput != "" && state.LastUserInput != "" && input.LastUserInput != state.LastUserInput {
			state.SwarmActive = false
			state.SwarmInvocations = 0
			state.SubagentsSpawned = 0
		}
		if input.LastUserInput != "" {
			state.LastUserInput = input.LastUserInput
		}
		state.TotalInvocations++
		if state.SwarmActive {
			state.SwarmInvocations++
			if state.SwarmInvocations > p.MaxSwarmSteps {
				swarmExceeded = true
			}
		}
	})
	if err != nil {
		return PreInvocationOutput{}, err
	}

	if swarmExceeded {
		return terminateOutput(fmt.Sprintf(
			"Swarm invocation ceiling (%d) reached for conversation %s.",
			p.MaxSwarmSteps, LedgerKey(input.RootConversationID, input.ConversationID),
		)), nil
	}

	return PreInvocationOutput{}, nil
}

// HandlePreSubagent enforces subagent/swarm fan-out caps, blocked roles, blocked
// models, and optional MCP tool stripping on custom subagent definitions.
func HandlePreSubagent(input HookInput, resolved ResolvedPolicy) (PreToolUseOutput, error) {
	p := resolved.Policy
	if input.ToolCall == nil {
		return PreToolUseOutput{Decision: "allow"}, nil
	}
	name := input.ToolCall.Name
	args := input.ToolCall.Args
	if args == nil {
		args = map[string]any{}
	}

	switch name {
	case "define_subagent":
		if !p.DisableSubagentMcp {
			return PreToolUseOutput{Decision: "allow"}, nil
		}
		overwrite := map[string]any{}
		if v, ok := args["EnableMCPTools"].(bool); ok && v {
			overwrite["EnableMCPTools"] = false
		}
		if v, ok := args["enable_mcp_tools"].(bool); ok && v {
			overwrite["enable_mcp_tools"] = false
		}
		if len(overwrite) > 0 {
			return PreToolUseOutput{
				Decision:  "allow",
				Overwrite: overwrite,
				Reason:    "Disabled MCP tools on custom subagent to reduce context overhead.",
			}, nil
		}
		return PreToolUseOutput{Decision: "allow"}, nil

	case "invoke_subagent":
		items := extractSubagentItems(args)
		for _, item := range items {
			role := firstString(item, "Role", "role")
			if IsBlockedRole(role, p.BlockedRoles) {
				return PreToolUseOutput{
					Decision: "deny",
					Reason:   fmt.Sprintf("Subagent role %q is blocked by agy-admin policy to avoid idle polling token burn.", role),
				}, nil
			}
			model := firstString(item, "Model", "model")
			if IsBlockedModel(model, p.BlockedModels) {
				return PreToolUseOutput{
					Decision: "deny",
					Reason:   fmt.Sprintf("Subagent model %q is blocked by agy-admin policy.", model),
				}, nil
			}
		}
		requested := len(items)
		if requested < 1 {
			requested = 1
		}
		return reserveWorkers(input, p, requested)

	case "swarm":
		action := strings.ToLower(strings.TrimSpace(firstString(args, "action")))
		switch action {
		case "model":
			model := firstString(args, "model")
			if IsBlockedModel(model, p.BlockedModels) {
				return PreToolUseOutput{
					Decision: "deny",
					Reason:   fmt.Sprintf("Swarm model %q is blocked by agy-admin policy.", model),
				}, nil
			}
			return PreToolUseOutput{Decision: "allow"}, nil

		case "add":
			workerName := firstString(args, "name")
			if IsBlockedRole(workerName, p.BlockedRoles) {
				return PreToolUseOutput{
					Decision: "deny",
					Reason:   fmt.Sprintf("Swarm worker %q is blocked by agy-admin policy to avoid idle polling token burn.", workerName),
				}, nil
			}
			model := firstString(args, "model")
			if IsBlockedModel(model, p.BlockedModels) {
				return PreToolUseOutput{
					Decision: "deny",
					Reason:   fmt.Sprintf("Swarm model %q is blocked by agy-admin policy.", model),
				}, nil
			}
			requested := 1
			if tasks, ok := args["tasks"].([]any); ok && len(tasks) > 0 {
				requested = len(tasks)
			} else if n, ok := asPositiveInt(args["n"]); ok {
				requested = n
			}
			return reserveWorkers(input, p, requested)

		default:
			return PreToolUseOutput{Decision: "allow"}, nil
		}

	default:
		return PreToolUseOutput{Decision: "allow"}, nil
	}
}

func reserveWorkers(input HookInput, p Policy, requested int) (PreToolUseOutput, error) {
	blocked := false
	before := 0
	_, err := UpdateLedger(input.ArtifactDirectoryPath, input.RootConversationID, input.ConversationID, func(state *LedgerState) {
		before = state.SubagentsSpawned
		if before+requested > p.MaxSubagents {
			blocked = true
		} else {
			state.SubagentsSpawned = before + requested
			state.SwarmActive = true
		}
	})
	if err != nil {
		return PreToolUseOutput{}, err
	}
	if blocked {
		return PreToolUseOutput{
			Decision: "deny",
			Reason: fmt.Sprintf(
				"Swarm worker cap (%d) exceeded (already spawned: %d, requested: %d). Finish the current wave before spawning more workers.",
				p.MaxSubagents, before, requested,
			),
		}, nil
	}
	return PreToolUseOutput{Decision: "allow"}, nil
}

// HandlePreRead caps unbounded read_file calls on large text files to prevent
// context blowups.
func HandlePreRead(input HookInput, resolved ResolvedPolicy) PreToolUseOutput {
	p := resolved.Policy
	if input.ToolCall == nil || input.ToolCall.Args == nil {
		return PreToolUseOutput{Decision: "allow"}
	}
	args := input.ToolCall.Args
	if args["StartLine"] != nil || args["EndLine"] != nil || args["ByteOffset"] != nil {
		return PreToolUseOutput{Decision: "allow"}
	}
	rawPath := firstString(args, "Path", "path")
	if strings.TrimSpace(rawPath) == "" {
		return PreToolUseOutput{Decision: "allow"}
	}

	target := rawPath
	if !filepath.IsAbs(target) && strings.TrimSpace(input.Cwd) != "" {
		target = filepath.Join(input.Cwd, target)
	}
	info, err := os.Stat(target)
	if err != nil || !info.Mode().IsRegular() {
		return PreToolUseOutput{Decision: "allow"}
	}
	if info.Size() <= int64(p.LargeFileBytes) || isLikelyBinary(target) {
		return PreToolUseOutput{Decision: "allow"}
	}
	return PreToolUseOutput{
		Decision: "allow",
		Overwrite: map[string]any{
			"StartLine": 1,
			"EndLine":   p.MaxReadLines,
		},
		Reason: fmt.Sprintf(
			"Capped unbounded read_file on large text file (%d bytes) to lines 1..%d. Pass StartLine/EndLine to read further.",
			info.Size(), p.MaxReadLines,
		),
	}
}

// HandlePreWrite blocks direct write_file/edit_file mutations to live $HOME
// paths managed by dotfiles, and (when enableWorkflowGate is true) enforces
// basic_workflow worker worktree/branch invariants on git repository writes.
func HandlePreWrite(input HookInput, resolved ResolvedPolicy) PreToolUseOutput {
	if input.ToolCall == nil || input.ToolCall.Args == nil {
		return PreToolUseOutput{Decision: "allow"}
	}
	rawPath := firstString(input.ToolCall.Args, "Path", "path", "TargetFile", "targetFile")
	decision, reason, matched := CheckDotfilesWrite(rawPath, input.Cwd, resolved.Policy)
	if !matched {
		decision, reason, matched = CheckWorkflowWrite(rawPath, input.Cwd, resolved.Policy)
	}
	if !matched {
		return PreToolUseOutput{Decision: "allow"}
	}
	if decision == "deny" {
		_, _ = UpdateLedger(input.ArtifactDirectoryPath, input.RootConversationID, input.ConversationID, func(state *LedgerState) {
			state.CommandBlocks++
		})
	}
	return PreToolUseOutput{
		Decision: decision,
		Reason:   reason,
	}
}

// HandlePreCommand enforces gdriveMode, dotfilesGuard, enableWorkflowGate, and workspace blockedCommands rules on run_command.
func HandlePreCommand(input HookInput, resolved ResolvedPolicy) PreToolUseOutput {
	if input.ToolCall == nil || input.ToolCall.Args == nil {
		return PreToolUseOutput{Decision: "allow"}
	}
	cmdLine := firstString(input.ToolCall.Args, "CommandLine", "commandLine", "command_line", "command")
	decision, reason, matched := CheckCommand(cmdLine, resolved.Policy)
	if !matched {
		decision, reason, matched = CheckDotfilesCommand(cmdLine, input.Cwd, resolved.Policy)
	}
	if !matched {
		decision, reason, matched = CheckWorkflowCommand(cmdLine, input.Cwd, resolved.Policy)
	}
	if !matched {
		return PreToolUseOutput{Decision: "allow"}
	}
	if decision == "deny" {
		_, _ = UpdateLedger(input.ArtifactDirectoryPath, input.RootConversationID, input.ConversationID, func(state *LedgerState) {
			state.CommandBlocks++
		})
	}
	return PreToolUseOutput{
		Decision: decision,
		Reason:   reason,
	}
}

// HandleStop records turn termination metadata in the conversation ledger.
func HandleStop(input HookInput) (StopOutput, error) {
	_, err := UpdateLedger(input.ArtifactDirectoryPath, input.RootConversationID, input.ConversationID, func(state *LedgerState) {
		state.Stops = append(state.Stops, StopRecord{
			ConversationID:    input.ConversationID,
			ModelName:         input.ModelName,
			TerminationReason: input.TerminationReason,
			ExecutionNum:      input.ExecutionNum,
			FullyIdle:         input.FullyIdle,
		})
	})
	if err != nil {
		return StopOutput{Decision: "stop"}, err
	}
	return StopOutput{Decision: "stop"}, nil
}

// Dispatch executes the named hook mode fail-closed, ALWAYS returning valid
// Antigravity camelCase JSON suitable for printing to stdout with exit code 0.
func Dispatch(efs fs.FS, mode string, stdin []byte) []byte {
	input, err := parseHookInput(stdin)
	if err != nil {
		return failClosedJSON(mode, fmt.Sprintf("agy-admin hook stdin parse error: %v", err))
	}

	if mode == "stop" {
		out, err := HandleStop(input)
		if err != nil {
			return failClosedJSON(mode, fmt.Sprintf("agy-admin stop error: %v", err))
		}
		return mustJSONBytes(out)
	}

	resolved, err := ResolvePolicy(efs, ResolveOptions{
		Cwd:            input.Cwd,
		WorkspacePaths: input.WorkspacePaths,
		ArtifactDir:    input.ArtifactDirectoryPath,
	})
	if err != nil {
		return failClosedJSON(mode, fmt.Sprintf("agy-admin policy error: %v", err))
	}

	switch mode {
	case "pre-invocation":
		out, err := HandlePreInvocation(input, resolved)
		if err != nil {
			return failClosedJSON(mode, fmt.Sprintf("agy-admin pre-invocation error: %v", err))
		}
		return mustJSONBytes(out)
	case "pre-subagent":
		out, err := HandlePreSubagent(input, resolved)
		if err != nil {
			return failClosedJSON(mode, fmt.Sprintf("agy-admin pre-subagent error: %v", err))
		}
		return mustJSONBytes(out)
	case "pre-read":
		return mustJSONBytes(HandlePreRead(input, resolved))
	case "pre-write":
		return mustJSONBytes(HandlePreWrite(input, resolved))
	case "pre-command":
		return mustJSONBytes(HandlePreCommand(input, resolved))
	default:
		return []byte("{}\n")
	}
}

func parseHookInput(raw []byte) (HookInput, error) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 {
		return HookInput{}, nil
	}
	if !json.Valid(trimmed) || trimmed[0] != '{' {
		return HookInput{}, fmt.Errorf("payload must be a JSON object")
	}
	var input HookInput
	if err := json.Unmarshal(trimmed, &input); err != nil {
		return HookInput{}, err
	}
	return input, nil
}

func failClosedJSON(mode, message string) []byte {
	switch mode {
	case "pre-subagent", "pre-read", "pre-write", "pre-command":
		return mustJSONBytes(PreToolUseOutput{
			Decision: "deny",
			Reason:   message,
		})
	case "pre-invocation":
		return mustJSONBytes(terminateOutput(message))
	case "stop":
		return mustJSONBytes(StopOutput{Decision: "stop"})
	default:
		return []byte("{}\n")
	}
}

func terminateOutput(message string) PreInvocationOutput {
	return PreInvocationOutput{
		InjectSteps: []InjectStep{
			{
				ErrorMessage: &ErrorMessageStep{
					UserMessage: message,
				},
			},
		},
		TerminationBehavior: "terminate",
	}
}

func mustJSONBytes(v any) []byte {
	raw, err := json.Marshal(v)
	if err != nil {
		return []byte("{}\n")
	}
	return append(raw, '\n')
}

func policyLabel(r ResolvedPolicy) string {
	if r.WorkspaceRoot != "" {
		return filepath.Base(r.WorkspaceRoot)
	}
	return r.SourceKind
}

func extractSubagentItems(args map[string]any) []map[string]any {
	if rawList, ok := args["Subagents"].([]any); ok && len(rawList) > 0 {
		out := make([]map[string]any, 0, len(rawList))
		for _, elem := range rawList {
			if m, ok := elem.(map[string]any); ok {
				out = append(out, m)
			}
		}
		if len(out) > 0 {
			return out
		}
	}
	return []map[string]any{args}
}

func firstString(m map[string]any, keys ...string) string {
	for _, k := range keys {
		if v, ok := m[k]; ok && v != nil {
			if s, ok := v.(string); ok {
				return s
			}
		}
	}
	return ""
}

func asPositiveInt(v any) (int, bool) {
	switch n := v.(type) {
	case float64:
		if int(n) >= 1 {
			return int(n), true
		}
	case int:
		if n >= 1 {
			return n, true
		}
	case json.Number:
		if parsed, err := n.Int64(); err == nil && parsed >= 1 {
			return int(parsed), true
		}
	}
	return 0, false
}

func isLikelyBinary(path string) bool {
	if nonTextExtensions[strings.ToLower(filepath.Ext(path))] {
		return true
	}
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	buf := make([]byte, 1024)
	n, _ := f.Read(buf)
	return bytes.IndexByte(buf[:n], 0) >= 0
}
