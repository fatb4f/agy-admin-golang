package hookguard

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

type dotfilesManifest struct {
	Artifacts []dotfilesArtifact `json:"artifacts"`
}

type dotfilesArtifact struct {
	ID      string `json:"id"`
	Owner   string `json:"owner"`
	RelPath string `json:"relPath"`
}

// managedDropinOwner maps dotfiles-managed drop-in directory prefixes (relative
// to $HOME) to their owning CUE domain so even newly created files inside those
// directories are redirected through dotfiles contracts.
var managedDropinOwners = []struct {
	prefix string
	owner  string
}{
	{".config/environment.d/", "shell"},
	{".config/fish/conf.d/", "shell"},
	{".config/fish/functions/", "shell"},
	{".config/wezterm/", "wezterm"},
	{".config/fuzzel/", "session"},
}

// unmanagedHomePrefixes are explicitly out of scope for dotfiles management and
// remain directly writable.
var unmanagedHomePrefixes = []string{
	".ssh/",
	".passage/",
	".config/rclone/",
	".config/nvim/",
	".config/helix/",
	".config/hypr/",
	".config/pinnacle-desktop/",
	".config/zsh/",
	".mullvad-browser/native-messaging-hosts/",
}

var unmanagedHomeExact = map[string]bool{
	".config/fish/fish_variables": true,
	".zshenv":                     true,
	".zprofile":                   true,
	".zshrc":                      true,
}

var shellMutateCommandSet = map[string]bool{
	"cp":       true,
	"mv":       true,
	"install":  true,
	"rm":       true,
	"ln":       true,
	"touch":    true,
	"tee":      true,
	"truncate": true,
	"chmod":    true,
	"dd":       true,
}

var redirectTargetRe = regexp.MustCompile(`(?:^|[^0-9])(?:>>?|[0-9]+>>?)\s*("[^"]+"|'[^']+'|\S+)`)

func resolveDotfilesRoot(home string) string {
	if env := strings.TrimSpace(os.Getenv("AGY_DOTFILES_ROOT")); env != "" {
		return filepath.Clean(env)
	}
	if home == "" {
		return ""
	}
	return filepath.Join(home, "src", "dotfiles")
}

func loadDotfilesManifest(dotfilesRoot string) (map[string]dotfilesArtifact, bool) {
	if dotfilesRoot == "" {
		return nil, false
	}
	manifestPath := filepath.Join(dotfilesRoot, "dist", "manifest.json")
	raw, err := os.ReadFile(manifestPath)
	if err != nil {
		return nil, false
	}
	var m dotfilesManifest
	if err := json.Unmarshal(raw, &m); err != nil {
		return nil, false
	}
	out := make(map[string]dotfilesArtifact, len(m.Artifacts))
	for _, a := range m.Artifacts {
		rel := filepath.ToSlash(filepath.Clean(strings.TrimSpace(a.RelPath)))
		rel = strings.TrimPrefix(rel, "./")
		if rel != "" {
			out[rel] = a
		}
	}
	return out, true
}

func expandUserPath(rawPath, cwd, home string) string {
	p := strings.TrimSpace(rawPath)
	p = strings.Trim(p, `"'`)
	if p == "" {
		return ""
	}
	if home != "" {
		switch {
		case p == "~":
			p = home
		case strings.HasPrefix(p, "~/"):
			p = filepath.Join(home, p[2:])
		}
		p = strings.ReplaceAll(p, "${HOME}", home)
		p = strings.ReplaceAll(p, "$HOME", home)
		if xdgCfg := strings.TrimSpace(os.Getenv("XDG_CONFIG_HOME")); xdgCfg != "" {
			p = strings.ReplaceAll(p, "${XDG_CONFIG_HOME}", xdgCfg)
			p = strings.ReplaceAll(p, "$XDG_CONFIG_HOME", xdgCfg)
		} else {
			defaultCfg := filepath.Join(home, ".config")
			p = strings.ReplaceAll(p, "${XDG_CONFIG_HOME}", defaultCfg)
			p = strings.ReplaceAll(p, "$XDG_CONFIG_HOME", defaultCfg)
		}
	}
	if !filepath.IsAbs(p) {
		if strings.TrimSpace(cwd) != "" {
			p = filepath.Join(cwd, p)
		}
	}
	return filepath.Clean(p)
}

func pathWithinDir(path, dir string) (string, bool) {
	if path == "" || dir == "" {
		return "", false
	}
	cleanPath := filepath.Clean(path)
	cleanDir := filepath.Clean(dir)
	if cleanPath == cleanDir {
		return "", true
	}
	rel, err := filepath.Rel(cleanDir, cleanPath)
	if err != nil {
		return "", false
	}
	rel = filepath.ToSlash(rel)
	if rel == ".." || strings.HasPrefix(rel, "../") {
		return "", false
	}
	return rel, true
}

func isUnmanagedHomeRel(rel string) bool {
	if unmanagedHomeExact[rel] {
		return true
	}
	for _, pref := range unmanagedHomePrefixes {
		if strings.HasPrefix(rel, pref) {
			return true
		}
	}
	return false
}

// CheckDotfilesWrite checks whether a write_file/edit_file target path resolves
// to a live $HOME file or drop-in directory managed by dotfiles.
func CheckDotfilesWrite(targetPath, cwd string, policy Policy) (decision string, reason string, matched bool) {
	if !policy.DotfilesGuard || strings.TrimSpace(targetPath) == "" {
		return "allow", "", false
	}
	home, err := os.UserHomeDir()
	if err != nil || strings.TrimSpace(home) == "" {
		return "allow", "", false
	}
	return checkDotfilesWriteWithHome(targetPath, cwd, home)
}

func checkDotfilesWriteWithHome(targetPath, cwd, home string) (string, string, bool) {
	dotfilesRoot := resolveDotfilesRoot(home)
	artifacts, ok := loadDotfilesManifest(dotfilesRoot)
	if !ok {
		return "allow", "", false
	}

	absTarget := expandUserPath(targetPath, cwd, home)
	if absTarget == "" {
		return "allow", "", false
	}
	// Never block edits inside the dotfiles repository itself.
	if _, insideRepo := pathWithinDir(absTarget, dotfilesRoot); insideRepo {
		return "allow", "", false
	}

	rel, insideHome := pathWithinDir(absTarget, home)
	if !insideHome || rel == "" || isUnmanagedHomeRel(rel) {
		return "allow", "", false
	}

	if art, exists := artifacts[rel]; exists {
		owner := art.Owner
		if owner == "" {
			owner = "shell"
		}
		return "deny", fmt.Sprintf(
			"[agy-admin:dotfiles-managed] %s is managed by %s (owner: %s, artifact: %s). Edit %s/.admin/contracts/%s/, run `just build && just ci`, and ask the user before running `just deploy`.",
			absTarget, dotfilesRoot, owner, art.ID, dotfilesRoot, owner,
		), true
	}

	for _, dropin := range managedDropinOwners {
		if strings.HasPrefix(rel, dropin.prefix) {
			return "deny", fmt.Sprintf(
				"[agy-admin:dotfiles-managed] %s is inside dotfiles-managed drop-in directory ~/%s (owner: %s). Add or edit the contract under %s/.admin/contracts/%s/, run `just build && just ci`, and ask the user before running `just deploy`.",
				absTarget, dropin.prefix, dropin.owner, dotfilesRoot, dropin.owner,
			), true
		}
	}

	return "allow", "", false
}

// CheckDotfilesCommand inspects run_command lines for direct shell mutations
// targeting dotfiles-managed $HOME paths, while allowing authorized dotfiles
// deployment (`just deploy` / `deploy.py`) and read-only inspection commands.
func CheckDotfilesCommand(cmdLine, cwd string, policy Policy) (decision string, reason string, matched bool) {
	if !policy.DotfilesGuard || strings.TrimSpace(cmdLine) == "" {
		return "allow", "", false
	}
	home, err := os.UserHomeDir()
	if err != nil || strings.TrimSpace(home) == "" {
		return "allow", "", false
	}
	return checkDotfilesCommandWithHome(cmdLine, cwd, home)
}

func checkDotfilesCommandWithHome(cmdLine, cwd, home string) (string, string, bool) {
	dotfilesRoot := resolveDotfilesRoot(home)
	if _, ok := loadDotfilesManifest(dotfilesRoot); !ok {
		return "allow", "", false
	}

	segments, subshells := splitShellSegments(cmdLine)
	for _, sub := range subshells {
		if dec, rsn, m := checkDotfilesCommandWithHome(sub, cwd, home); m {
			return dec, rsn, true
		}
	}

	for _, seg := range segments {
		if isAuthorizedDotfilesDeploySegment(seg) {
			continue
		}

		// 1. Check shell output redirections (`> path`, `>> path`, `1> path`).
		for _, match := range redirectTargetRe.FindAllStringSubmatch(seg, -1) {
			if len(match) < 2 {
				continue
			}
			if dec, rsn, m := checkDotfilesWriteWithHome(match[1], cwd, home); m {
				return dec, rsn, true
			}
		}

		// 2. Check mutating commands (`cp`, `mv`, `install`, `rm`, `tee`, `sed -i`, etc.).
		tokens := tokenizeSegment(seg)
		if len(tokens) == 0 {
			continue
		}
		if dec, rsn, m := inspectDotfilesMutateTokens(tokens, cwd, home); m {
			return dec, rsn, true
		}
	}

	return "allow", "", false
}

func isAuthorizedDotfilesDeploySegment(seg string) bool {
	tokens := tokenizeSegment(seg)
	if len(tokens) == 0 {
		return false
	}
	for i := 0; i < len(tokens); i++ {
		base := commandBasename(tokens[i])
		if base == "just" {
			for _, arg := range tokens[i+1:] {
				if arg == "deploy" || arg == "check" || arg == "build" || arg == "ci" {
					return true
				}
			}
		}
		if strings.HasSuffix(tokens[i], "/deploy.py") || tokens[i] == "deploy.py" {
			return true
		}
	}
	return false
}

func inspectDotfilesMutateTokens(tokens []string, cwd, home string) (string, string, bool) {
	i := 0
	for i < len(tokens) {
		tok := tokens[i]
		if isEnvAssignment(tok) {
			i++
			continue
		}
		base := commandBasename(tok)
		if transparentWrappers[base] {
			i = advancePastWrapper(base, tokens, i)
			continue
		}
		if shellInterpreters[base] {
			for j := i + 1; j < len(tokens); j++ {
				arg := tokens[j]
				if arg == "-c" || arg == "-lc" || arg == "-ec" || arg == "-cl" {
					if j+1 < len(tokens) {
						return checkDotfilesCommandWithHome(tokens[j+1], cwd, home)
					}
					break
				}
			}
			return "allow", "", false
		}

		args := tokens[i+1:]
		if base == "sed" {
			inPlace := false
			for _, a := range args {
				if a == "-i" || strings.HasPrefix(a, "-i") || a == "--in-place" || strings.HasPrefix(a, "--in-place=") {
					inPlace = true
					break
				}
			}
			if !inPlace {
				return "allow", "", false
			}
			for _, a := range args {
				if strings.HasPrefix(a, "-") {
					continue
				}
				if dec, rsn, m := checkDotfilesWriteWithHome(a, cwd, home); m {
					return dec, rsn, true
				}
			}
			return "allow", "", false
		}

		if shellMutateCommandSet[base] {
			for _, a := range args {
				if strings.HasPrefix(a, "-") {
					continue
				}
				if dec, rsn, m := checkDotfilesWriteWithHome(a, cwd, home); m {
					return dec, rsn, true
				}
			}
		}
		return "allow", "", false
	}
	return "allow", "", false
}
