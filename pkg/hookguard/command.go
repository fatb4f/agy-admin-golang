package hookguard

import (
	"fmt"
	"path/filepath"
	"regexp"
	"strings"
)

var transparentWrappers = map[string]bool{
	"env":     true,
	"command": true,
	"builtin": true,
	"exec":    true,
	"nohup":   true,
	"time":    true,
	"sudo":    true,
	"nice":    true,
	"ionice":  true,
	"stdbuf":  true,
	"timeout": true,
}

var shellInterpreters = map[string]bool{
	"sh":    true,
	"bash":  true,
	"zsh":   true,
	"dash":  true,
	"ksh":   true,
	"fish":  true,
	"xonsh": true,
}

// CheckCommand evaluates built-in gdriveMode and workspace blockedCommands rules
// against a run_command CommandLine string.
func CheckCommand(cmdLine string, policy Policy) (decision string, reason string, matched bool) {
	if strings.TrimSpace(cmdLine) == "" {
		return "allow", "", false
	}

	if policy.GdriveMode == "readonly-only" && IsGdriveMutateCommand(cmdLine) {
		return "deny", "[agy-admin:gdrive-readonly] Blocked `gdrive mutate` command because workspace policy sets gdriveMode=\"readonly-only\". Use `gdrive readonly` commands only.", true
	}

	for _, rule := range policy.BlockedCommands {
		pat := rule.Pattern
		if !rule.CaseSensitive {
			pat = "(?i)" + pat
		}
		re, err := regexp.Compile(pat)
		if err != nil {
			return "deny", fmt.Sprintf("[agy-admin:%s] Failed to compile command rule pattern: %v", rule.ID, err), true
		}
		if re.MatchString(cmdLine) {
			dec := rule.Decision
			if dec == "" {
				dec = "deny"
			}
			return dec, fmt.Sprintf("[agy-admin:%s] %s", rule.ID, rule.Reason), true
		}
	}

	return "allow", "", false
}

// IsGdriveMutateCommand parses shell command segments (including pipelines,
// chains, subshells, and `sh -c`/`bash -c` wrappers) and returns true when
// `gdrive` is invoked in command position with the `mutate` subcommand.
// Mentions inside arguments to other commands (such as `git commit -m "gdrive mutate"`
// or `rg "gdrive mutate"`) do not trigger false positives.
func IsGdriveMutateCommand(cmdLine string) bool {
	return checkGdriveMutateRecursive(cmdLine, 0)
}

func checkGdriveMutateRecursive(cmdLine string, depth int) bool {
	if depth > 4 || strings.TrimSpace(cmdLine) == "" {
		return false
	}

	segments, subshells := splitShellSegments(cmdLine)
	for _, sub := range subshells {
		if checkGdriveMutateRecursive(sub, depth+1) {
			return true
		}
	}

	for _, seg := range segments {
		tokens := tokenizeSegment(seg)
		if len(tokens) == 0 {
			continue
		}
		if inspectCommandTokens(tokens, depth) {
			return true
		}
	}
	return false
}

func inspectCommandTokens(tokens []string, depth int) bool {
	i := 0
	for i < len(tokens) {
		tok := tokens[i]
		if isEnvAssignment(tok) {
			i++
			continue
		}
		base := commandBasename(tok)
		if base == "eval" {
			rest := strings.Join(tokens[i+1:], " ")
			return checkGdriveMutateRecursive(rest, depth+1)
		}
		if transparentWrappers[base] {
			i = advancePastWrapper(base, tokens, i)
			continue
		}
		if shellInterpreters[base] {
			for j := i + 1; j < len(tokens); j++ {
				arg := tokens[j]
				if arg == "-c" || arg == "-lc" || arg == "-ec" || arg == "-cl" {
					if j+1 < len(tokens) {
						return checkGdriveMutateRecursive(tokens[j+1], depth+1)
					}
					break
				}
			}
			return false
		}
		if base == "gdrive" {
			return argsInvokeMutate(tokens[i+1:])
		}
		return false
	}
	return false
}

func advancePastWrapper(wrapper string, tokens []string, idx int) int {
	i := idx + 1
	// Skip flags belonging to the wrapper itself.
	for i < len(tokens) {
		tok := tokens[i]
		if tok == "--" {
			return i + 1
		}
		if wrapper == "env" && isEnvAssignment(tok) {
			i++
			continue
		}
		if strings.HasPrefix(tok, "-") {
			i++
			// Wrappers like `sudo -u user`, `env -u VAR`, `nice -n 10`, `timeout -s KILL`
			// take an argument token after short flags.
			if (wrapper == "sudo" && (tok == "-u" || tok == "-g" || tok == "-C")) ||
				(wrapper == "env" && (tok == "-u" || tok == "-C" || tok == "-S")) ||
				(wrapper == "nice" && tok == "-n") ||
				(wrapper == "timeout" && (tok == "-s" || tok == "-k")) ||
				(wrapper == "stdbuf" && (tok == "-i" || tok == "-o" || tok == "-e")) {
				if i < len(tokens) {
					i++
				}
			}
			continue
		}
		// `timeout <duration> <cmd...>` has one positional duration argument before the command.
		if wrapper == "timeout" {
			i++
		}
		break
	}
	return i
}

func argsInvokeMutate(args []string) bool {
	for i := 0; i < len(args); i++ {
		arg := args[i]
		if arg == "--" {
			if i+1 < len(args) {
				return strings.EqualFold(args[i+1], "mutate")
			}
			return false
		}
		if strings.HasPrefix(arg, "-") {
			// Global flags on gdrive (`--json`, `-v`, `--version`, `--account=foo`)
			if arg == "--account" && i+1 < len(args) {
				i++
			}
			continue
		}
		return strings.EqualFold(arg, "mutate")
	}
	return false
}

func commandBasename(tok string) string {
	cleaned := strings.TrimSpace(tok)
	cleaned = strings.ReplaceAll(cleaned, "\\", "/")
	base := filepath.Base(cleaned)
	base = strings.ToLower(base)
	base = strings.TrimSuffix(base, ".exe")
	base = strings.TrimSuffix(base, ".cmd")
	base = strings.TrimSuffix(base, ".bat")
	return base
}

func isEnvAssignment(tok string) bool {
	eq := strings.IndexByte(tok, '=')
	if eq <= 0 {
		return false
	}
	name := tok[:eq]
	for idx, r := range name {
		if idx == 0 {
			if !((r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || r == '_') {
				return false
			}
		} else {
			if !((r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '_') {
				return false
			}
		}
	}
	return true
}

// splitShellSegments splits a shell command line on unquoted separators
// (`;`, `&`, `&&`, `|`, `||`, `\n`) and extracts `$(...)` and backtick subshells.
func splitShellSegments(s string) (segments []string, subshells []string) {
	var cur strings.Builder
	inSingle := false
	inDouble := false
	escaped := false

	flush := func() {
		if seg := strings.TrimSpace(cur.String()); seg != "" {
			segments = append(segments, seg)
		}
		cur.Reset()
	}

	for i := 0; i < len(s); i++ {
		ch := s[i]
		if escaped {
			cur.WriteByte(ch)
			escaped = false
			continue
		}
		if ch == '\\' && !inSingle {
			cur.WriteByte(ch)
			escaped = true
			continue
		}
		if ch == '\'' && !inDouble {
			inSingle = !inSingle
			cur.WriteByte(ch)
			continue
		}
		if ch == '"' && !inSingle {
			inDouble = !inDouble
			cur.WriteByte(ch)
			continue
		}
		if !inSingle {
			// Extract $(...) command substitution even inside double quotes.
			if ch == '$' && i+1 < len(s) && s[i+1] == '(' {
				end := findMatchingParen(s, i+2)
				if end > i+2 {
					subshells = append(subshells, s[i+2:end])
					i = end
					continue
				}
			}
			// Extract `...` backtick command substitution.
			if ch == '`' {
				end := findClosingBacktick(s, i+1)
				if end > i+1 {
					subshells = append(subshells, s[i+1:end])
					i = end
					continue
				}
			}
		}
		if !inSingle && !inDouble {
			if ch == ';' || ch == '\n' || ch == '|' || ch == '&' || ch == '(' || ch == ')' {
				flush()
				if (ch == '|' || ch == '&') && i+1 < len(s) && s[i+1] == ch {
					i++
				}
				continue
			}
		}
		cur.WriteByte(ch)
	}
	flush()
	return segments, subshells
}

func findMatchingParen(s string, start int) int {
	depth := 1
	inSingle := false
	inDouble := false
	escaped := false
	for i := start; i < len(s); i++ {
		ch := s[i]
		if escaped {
			escaped = false
			continue
		}
		if ch == '\\' && !inSingle {
			escaped = true
			continue
		}
		if ch == '\'' && !inDouble {
			inSingle = !inSingle
			continue
		}
		if ch == '"' && !inSingle {
			inDouble = !inDouble
			continue
		}
		if !inSingle && !inDouble {
			if ch == '(' {
				depth++
			} else if ch == ')' {
				depth--
				if depth == 0 {
					return i
				}
			}
		}
	}
	return -1
}

func findClosingBacktick(s string, start int) int {
	escaped := false
	for i := start; i < len(s); i++ {
		ch := s[i]
		if escaped {
			escaped = false
			continue
		}
		if ch == '\\' {
			escaped = true
			continue
		}
		if ch == '`' {
			return i
		}
	}
	return -1
}

// tokenizeSegment splits a single simple shell command into unquoted tokens.
func tokenizeSegment(seg string) []string {
	var tokens []string
	var cur strings.Builder
	inToken := false
	inSingle := false
	inDouble := false
	escaped := false

	for i := 0; i < len(seg); i++ {
		ch := seg[i]
		if escaped {
			cur.WriteByte(ch)
			inToken = true
			escaped = false
			continue
		}
		if ch == '\\' && !inSingle {
			escaped = true
			inToken = true
			continue
		}
		if ch == '\'' && !inDouble {
			inSingle = !inSingle
			inToken = true
			continue
		}
		if ch == '"' && !inSingle {
			inDouble = !inDouble
			inToken = true
			continue
		}
		if !inSingle && !inDouble && (ch == ' ' || ch == '\t' || ch == '\r') {
			if inToken {
				tokens = append(tokens, cur.String())
				cur.Reset()
				inToken = false
			}
			continue
		}
		cur.WriteByte(ch)
		inToken = true
	}
	if inToken {
		tokens = append(tokens, cur.String())
	}
	return tokens
}
