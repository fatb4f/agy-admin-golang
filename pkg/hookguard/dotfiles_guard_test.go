package hookguard

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func setupTestDotfilesEnv(t *testing.T) (homeDir string, dotfilesDir string) {
	t.Helper()
	homeDir = t.TempDir()
	dotfilesDir = filepath.Join(homeDir, "src", "dotfiles")
	distDir := filepath.Join(dotfilesDir, "dist")
	if err := os.MkdirAll(distDir, 0o755); err != nil {
		t.Fatalf("mkdir dist: %v", err)
	}
	manifest := `{
  "artifacts": [
    {"id": "bash-profile", "owner": "shell", "relPath": ".bash_profile"},
    {"id": "env-ssh-agent", "owner": "shell", "relPath": ".config/environment.d/15_ssh_agent.conf"},
    {"id": "fish-conf-ssh-agent", "owner": "shell", "relPath": ".config/fish/conf.d/15-ssh-agent.fish"},
    {"id": "wezterm-main", "owner": "wezterm", "relPath": ".config/wezterm/wezterm.lua"}
  ]
}`
	if err := os.WriteFile(filepath.Join(distDir, "manifest.json"), []byte(manifest), 0o644); err != nil {
		t.Fatalf("write manifest: %v", err)
	}
	t.Setenv("AGY_DOTFILES_ROOT", dotfilesDir)
	return homeDir, dotfilesDir
}

func TestCheckDotfilesWrite(t *testing.T) {
	home, dotfilesDir := setupTestDotfilesEnv(t)

	tests := []struct {
		name        string
		target      string
		wantMatched bool
		wantContain string
	}{
		{
			name:        "blocks exact managed fish conf.d file",
			target:      filepath.Join(home, ".config/fish/conf.d/15-ssh-agent.fish"),
			wantMatched: true,
			wantContain: "owner: shell, artifact: fish-conf-ssh-agent",
		},
		{
			name:        "blocks exact managed environment.d file",
			target:      filepath.Join(home, ".config/environment.d/15_ssh_agent.conf"),
			wantMatched: true,
			wantContain: "owner: shell, artifact: env-ssh-agent",
		},
		{
			name:        "blocks new drop-in file inside managed fish conf.d",
			target:      filepath.Join(home, ".config/fish/conf.d/99-custom.fish"),
			wantMatched: true,
			wantContain: "managed drop-in directory ~/.config/fish/conf.d/",
		},
		{
			name:        "blocks new file inside managed wezterm dir",
			target:      filepath.Join(home, ".config/wezterm/custom.lua"),
			wantMatched: true,
			wantContain: "owner: wezterm",
		},
		{
			name:        "allows edits inside dotfiles repo itself",
			target:      filepath.Join(dotfilesDir, ".admin/contracts/shell/artifacts.cue"),
			wantMatched: false,
		},
		{
			name:        "allows edits to dotfiles dist files",
			target:      filepath.Join(dotfilesDir, "dist/files/.config/fish/conf.d/15-ssh-agent.fish"),
			wantMatched: false,
		},
		{
			name:        "allows unmanaged ~/.ssh/config",
			target:      filepath.Join(home, ".ssh/config"),
			wantMatched: false,
		},
		{
			name:        "allows unmanaged ~/.config/nvim/init.lua",
			target:      filepath.Join(home, ".config/nvim/init.lua"),
			wantMatched: false,
		},
		{
			name:        "allows unmanaged ~/.config/fish/fish_variables",
			target:      filepath.Join(home, ".config/fish/fish_variables"),
			wantMatched: false,
		},
		{
			name:        "allows unmanaged ~/.config/rclone/rclone.conf",
			target:      filepath.Join(home, ".config/rclone/rclone.conf"),
			wantMatched: false,
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			dec, reason, matched := checkDotfilesWriteWithHome(tc.target, home, home)
			if matched != tc.wantMatched {
				t.Fatalf("matched=%v want %v (decision=%q reason=%q)", matched, tc.wantMatched, dec, reason)
			}
			if tc.wantMatched {
				if dec != "deny" {
					t.Fatalf("decision=%q want deny", dec)
				}
				if tc.wantContain != "" && !strings.Contains(reason, tc.wantContain) {
					t.Fatalf("reason %q does not contain %q", reason, tc.wantContain)
				}
			}
		})
	}
}

func TestCheckDotfilesCommand(t *testing.T) {
	home, dotfilesDir := setupTestDotfilesEnv(t)

	tests := []struct {
		name        string
		cmd         string
		wantMatched bool
	}{
		{
			name:        "blocks shell redirect to managed environment.d file",
			cmd:         "echo FOO=1 > ~/.config/environment.d/15_ssh_agent.conf",
			wantMatched: true,
		},
		{
			name:        "blocks cp into managed fish conf.d",
			cmd:         "cp /tmp/a.fish " + filepath.Join(home, ".config/fish/conf.d/15-ssh-agent.fish"),
			wantMatched: true,
		},
		{
			name:        "blocks sed -i on managed .bash_profile",
			cmd:         "sed -i 's/a/b/' $HOME/.bash_profile",
			wantMatched: true,
		},
		{
			name:        "blocks tee into managed wezterm dir",
			cmd:         "echo hi | tee ~/.config/wezterm/extra.lua",
			wantMatched: true,
		},
		{
			name:        "allows read-only cat on managed file",
			cmd:         "cat ~/.config/environment.d/15_ssh_agent.conf",
			wantMatched: false,
		},
		{
			name:        "allows just deploy inside dotfiles",
			cmd:         "cd " + dotfilesDir + " && just deploy",
			wantMatched: false,
		},
		{
			name:        "allows deploy.py --apply",
			cmd:         "python3 -I .admin/contracts/projector/deploy.py --apply",
			wantMatched: false,
		},
		{
			name:        "allows writing to unmanaged ~/.ssh/config",
			cmd:         "echo 'AddKeysToAgent yes' >> ~/.ssh/config",
			wantMatched: false,
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			dec, reason, matched := checkDotfilesCommandWithHome(tc.cmd, home, home)
			if matched != tc.wantMatched {
				t.Fatalf("matched=%v want %v (decision=%q reason=%q)", matched, tc.wantMatched, dec, reason)
			}
			if tc.wantMatched && dec != "deny" {
				t.Fatalf("decision=%q want deny", dec)
			}
		})
	}
}
