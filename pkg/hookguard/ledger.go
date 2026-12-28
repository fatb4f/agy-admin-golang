package hookguard

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

const maxStopsKept = 50

// StopRecord captures stop lifecycle telemetry in the per-conversation ledger.
type StopRecord struct {
	ConversationID    string `json:"conversationId,omitempty"`
	ModelName         string `json:"modelName,omitempty"`
	TerminationReason string `json:"terminationReason,omitempty"`
	ExecutionNum      int    `json:"executionNum"`
	FullyIdle         bool   `json:"fullyIdle"`
}

// LedgerState persists invocation and subagent wave counters per conversation.
type LedgerState struct {
	SwarmActive      bool         `json:"swarmActive"`
	TotalInvocations int          `json:"totalInvocations"`
	SwarmInvocations int          `json:"swarmInvocations"`
	SubagentsSpawned int          `json:"subagentsSpawned"`
	LastUserInput    string       `json:"lastUserInput"`
	CommandBlocks    int          `json:"commandBlocks"`
	Stops            []StopRecord `json:"stops"`
}

// ResolveStateDir determines the writable directory for conversation ledger files.
func ResolveStateDir(artifactDir string) string {
	for _, envName := range []string{"AGY_ADMIN_STATE_DIR", "AGY_SWARM_STATE_DIR"} {
		if explicit := strings.TrimSpace(os.Getenv(envName)); explicit != "" {
			return explicit
		}
	}
	if trimmed := strings.TrimSpace(artifactDir); trimmed != "" {
		return filepath.Join(trimmed, "scratch", "agy-admin")
	}
	if pluginData := strings.TrimSpace(os.Getenv("PLUGIN_DATA")); pluginData != "" {
		return filepath.Join(pluginData, "state")
	}
	if xdgRuntime := strings.TrimSpace(os.Getenv("XDG_RUNTIME_DIR")); xdgRuntime != "" {
		return filepath.Join(xdgRuntime, "agy-admin")
	}
	if xdgState := strings.TrimSpace(os.Getenv("XDG_STATE_HOME")); xdgState != "" {
		return filepath.Join(xdgState, "agy-admin")
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		return filepath.Join(home, ".local", "state", "agy-admin")
	}
	return filepath.Join(os.TempDir(), "agy-admin-state")
}

// LedgerKey returns a filesystem-safe identifier for the root conversation.
func LedgerKey(rootConversationID, conversationID string) string {
	raw := strings.TrimSpace(rootConversationID)
	if raw == "" {
		raw = strings.TrimSpace(conversationID)
	}
	if raw == "" {
		return "default"
	}
	var b strings.Builder
	b.Grow(len(raw))
	for _, r := range raw {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_' {
			b.WriteRune(r)
		}
	}
	if b.Len() == 0 {
		return "default"
	}
	return b.String()
}

// UpdateLedger atomically loads, mutates, and persists the conversation ledger
// under an exclusive POSIX flock.
func UpdateLedger(artifactDir, rootConvID, convID string, mutator func(*LedgerState)) (LedgerState, error) {
	stateDir := ResolveStateDir(artifactDir)
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		return LedgerState{}, fmt.Errorf("create state dir %s: %w", stateDir, err)
	}
	_ = os.Chmod(stateDir, 0o700)

	path := filepath.Join(stateDir, LedgerKey(rootConvID, convID)+".json")
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return LedgerState{}, fmt.Errorf("open ledger %s: %w", path, err)
	}
	defer f.Close()

	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX); err != nil {
		return LedgerState{}, fmt.Errorf("lock ledger %s: %w", path, err)
	}
	defer func() {
		_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
	}()

	raw, err := io.ReadAll(f)
	if err != nil {
		return LedgerState{}, fmt.Errorf("read ledger %s: %w", path, err)
	}

	var state LedgerState
	if trimmed := strings.TrimSpace(string(raw)); trimmed != "" {
		if err := json.Unmarshal([]byte(trimmed), &state); err != nil {
			// Reset corrupt state cleanly rather than looping on unparseable scratch data.
			state = LedgerState{}
		}
	}
	if state.Stops == nil {
		state.Stops = []StopRecord{}
	}

	mutator(&state)

	if len(state.Stops) > maxStopsKept {
		state.Stops = state.Stops[len(state.Stops)-maxStopsKept:]
	}

	encoded, err := json.MarshalIndent(state, "", "  ")
	if err != nil {
		return LedgerState{}, fmt.Errorf("marshal ledger: %w", err)
	}
	encoded = append(encoded, '\n')

	if _, err := f.Seek(0, io.SeekStart); err != nil {
		return LedgerState{}, fmt.Errorf("seek ledger: %w", err)
	}
	if err := f.Truncate(0); err != nil {
		return LedgerState{}, fmt.Errorf("truncate ledger: %w", err)
	}
	if _, err := f.Write(encoded); err != nil {
		return LedgerState{}, fmt.Errorf("write ledger: %w", err)
	}
	_ = f.Sync()
	return state, nil
}
