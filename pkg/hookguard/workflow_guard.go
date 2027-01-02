package hookguard

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

var (
	workflowWorkerBranchRe = regexp.MustCompile(`^(feat|fix|test)/[a-z0-9][a-z0-9._/-]*$`)
	workflowCreatedRootRe  = regexp.MustCompile(`^(/(home|Users)/[a-zA-Z0-9._-]+|/root)/src/worktrees/[^/].*$`)
)

type gitWorktreeInfo struct {
	WorktreeRoot     string
	GitDir           string
	CommonDir        string
	Branch           string
	Detached         bool
	Unborn           bool
	IsLinkedWorktree bool
	Locked           bool
}

// CheckWorkflowWrite enforces basic_workflow invariants on write_file/edit_file
// calls inside git repositories when policy.EnableWorkflowGate is true:
//   - forbids direct edits on main/master or integration/* branches
//   - requires worker branch matching feat/*, fix/*, or test/*
//   - requires unlocked worktree located under ~/src/worktrees/* (or AGY_WORKTREE_ROOT)
//
// Paths outside git repositories, mock .git directories without HEAD, and unborn
// initial-bootstrap repositories are allowed.
func CheckWorkflowWrite(rawPath, cwd string, policy Policy) (decision string, reason string, matched bool) {
	if !policy.EnableWorkflowGate {
		return "allow", "", false
	}
	home, _ := os.UserHomeDir()
	target := expandUserPath(rawPath, cwd, home)
	if target == "" {
		return "allow", "", false
	}

	info, ok := inspectGitWorktreeForPath(target)
	if !ok || info.Unborn {
		return "allow", "", false
	}

	if info.Detached {
		return "deny", fmt.Sprintf(
			"[agy-admin:workflow-gate] Blocked file edit on detached HEAD in %s. Create an unlocked worker worktree under ~/src/worktrees/<repo>/* (feat/*, fix/*, or test/*) via scripts/workflow_create_worker.sh.",
			info.WorktreeRoot,
		), true
	}

	if info.Branch == "main" || info.Branch == "master" {
		return "deny", fmt.Sprintf(
			"[agy-admin:workflow-gate] Blocked direct file edit on protected branch %q in %s. Create an unlocked worker worktree under ~/src/worktrees/<repo>/* (feat/*, fix/*, or test/*) from locked integration/main via scripts/workflow_create_worker.sh.",
			info.Branch, info.WorktreeRoot,
		), true
	}

	if info.Branch == "integration/main" || strings.HasPrefix(info.Branch, "integration/") {
		return "deny", fmt.Sprintf(
			"[agy-admin:workflow-gate] Blocked direct file edit on integration branch %q in %s. Edit in an unlocked worker worktree (feat/*, fix/*, or test/*) and merge into integration/main via PR.",
			info.Branch, info.WorktreeRoot,
		), true
	}

	if !workflowWorkerBranchRe.MatchString(info.Branch) {
		return "deny", fmt.Sprintf(
			"[agy-admin:workflow-gate] Blocked file edit on non-contracted branch %q in %s. Basic workflow requires a worker branch matching feat/*, fix/*, or test/*.",
			info.Branch, info.WorktreeRoot,
		), true
	}

	if info.IsLinkedWorktree && info.Locked {
		return "deny", fmt.Sprintf(
			"[agy-admin:workflow-gate] Blocked file edit in locked worktree %s (branch %q). Worker worktrees must be unlocked.",
			info.WorktreeRoot, info.Branch,
		), true
	}

	if !isContractedWorktreeRoot(info.WorktreeRoot) {
		return "deny", fmt.Sprintf(
			"[agy-admin:workflow-gate] Blocked file edit in worktree %s (branch %q) outside '~/src/worktrees/*'. Create worker worktrees under ~/src/worktrees/<repo>/* via scripts/workflow_create_worker.sh.",
			info.WorktreeRoot, info.Branch,
		), true
	}

	return "allow", "", false
}

// CheckWorkflowCommand enforces basic_workflow invariants on run_command calls
// when policy.EnableWorkflowGate is true:
//   - blocks direct `git commit` on main/master/integration/*
//   - blocks direct `git push` to main/master and force pushes to main/integration/main
//   - blocks `git worktree add` targeting paths outside ~/src/worktrees/* (or AGY_WORKTREE_ROOT)
var mutatingRouterRecipes = map[string]bool{
	"workflow-seed-integration": true,
	"workflow-create-worker":    true,
	"workflow-commit":           true,
	"workflow-push":             true,
	"workflow-open-pr":          true,
	"workflow-merge-pr":         true,
	"workflow-cleanup-worktree": true,
	"sync-brain":                true,
}

func CheckWorkflowCommand(cmdLine, cwd string, policy Policy) (decision string, reason string, matched bool) {
	if !policy.EnableWorkflowGate || strings.TrimSpace(cmdLine) == "" {
		return "allow", "", false
	}
	home, _ := os.UserHomeDir()
	return checkWorkflowCommandRecursive(cmdLine, cwd, home, policy.EnableRouterInterlock, 0)
}

func checkWorkflowCommandRecursive(cmdLine, cwd, home string, interlock bool, depth int) (string, string, bool) {
	if depth > 4 || strings.TrimSpace(cmdLine) == "" {
		return "allow", "", false
	}
	segments, subshells := splitShellSegments(cmdLine)
	for _, sub := range subshells {
		if dec, reason, matched := checkWorkflowCommandRecursive(sub, cwd, home, interlock, depth+1); matched {
			return dec, reason, true
		}
	}
	for _, seg := range segments {
		tokens := tokenizeSegment(seg)
		if len(tokens) == 0 {
			continue
		}
		if dec, reason, matched := inspectWorkflowCommandTokens(tokens, cwd, home, interlock, depth); matched {
			return dec, reason, true
		}
	}
	return "allow", "", false
}

func inspectWorkflowCommandTokens(tokens []string, cwd, home string, interlock bool, depth int) (string, string, bool) {
	i := 0
	for i < len(tokens) {
		tok := tokens[i]
		if isEnvAssignment(tok) {
			i++
			continue
		}
		base := commandBasename(tok)
		if base == "eval" {
			return checkWorkflowCommandRecursive(strings.Join(tokens[i+1:], " "), cwd, home, interlock, depth+1)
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
						return checkWorkflowCommandRecursive(tokens[j+1], cwd, home, interlock, depth+1)
					}
					break
				}
			}
			return "allow", "", false
		}
		if base == "git" {
			return checkGitInvocation(tokens[i+1:], cwd, home, interlock)
		}
		if interlock {
			if base == "gh" {
				return checkGhInvocation(tokens[i+1:])
			}
			if base == "just" {
				return checkJustInvocation(tokens[i+1:])
			}
			if base == "brain-push" {
				return checkBrainPushInvocation(tokens[i+1:])
			}
		}
		return "allow", "", false
	}
	return "allow", "", false
}

func checkGitInvocation(args []string, cwd, home string, interlock bool) (string, string, bool) {
	repoDir := cwd
	idx := 0
	for idx < len(args) {
		a := args[idx]
		if a == "-C" && idx+1 < len(args) {
			repoDir = expandUserPath(args[idx+1], repoDir, home)
			idx += 2
			continue
		}
		if strings.HasPrefix(a, "-C") && len(a) > 2 {
			repoDir = expandUserPath(a[2:], repoDir, home)
			idx++
			continue
		}
		if a == "-c" || a == "--git-dir" || a == "--work-tree" || a == "--namespace" {
			idx += 2
			continue
		}
		if strings.HasPrefix(a, "-") {
			idx++
			continue
		}
		break
	}
	if idx >= len(args) {
		return "allow", "", false
	}
	sub := strings.ToLower(args[idx])
	subArgs := args[idx+1:]

	if interlock {
		return checkGitInvocationInterlock(sub, subArgs, repoDir)
	}

	switch sub {
	case "commit":
		info, ok := inspectGitWorktreeForPath(repoDir)
		if !ok || info.Unborn {
			return "allow", "", false
		}
		if info.Branch == "main" || info.Branch == "master" || info.Branch == "integration/main" || strings.HasPrefix(info.Branch, "integration/") {
			return "deny", fmt.Sprintf(
				"[agy-admin:workflow-gate] Blocked direct 'git commit' on protected branch %q in %s. Commit inside an unlocked worker worktree under ~/src/worktrees/<repo>/* (feat/*, fix/*, or test/*).",
				info.Branch, info.WorktreeRoot,
			), true
		}

	case "push":
		return checkGitPush(subArgs, repoDir)

	case "worktree":
		if len(subArgs) >= 1 && strings.ToLower(subArgs[0]) == "add" {
			return checkGitWorktreeAdd(subArgs[1:], repoDir, home)
		}
	}

	return "allow", "", false
}

func checkGitInvocationInterlock(sub string, subArgs []string, repoDir string) (string, string, bool) {
	switch sub {
	case "add":
		return denyWorkflowCmd(
			"Blocked raw 'git add' in run_command. Use MCP tool workflow_workflow-commit with explicit paths_json and message.",
		)
	case "commit":
		return denyWorkflowCmd(
			"Blocked raw 'git commit' in run_command. Use MCP tool workflow_workflow-commit with explicit paths_json and message.",
		)
	case "push":
		return denyWorkflowCmd(
			"Blocked raw 'git push' in run_command. Use MCP tool workflow_workflow-push (or workflow_workflow-open-pr with push=true).",
		)
	case "worktree":
		if len(subArgs) >= 1 {
			switch strings.ToLower(subArgs[0]) {
			case "add":
				return denyWorkflowCmd(
					"Blocked raw 'git worktree add' in run_command. Use MCP tool workflow_workflow-seed-integration or workflow_workflow-create-worker.",
				)
			case "remove":
				return denyWorkflowCmd(
					"Blocked raw 'git worktree remove' in run_command. Use MCP tool workflow_workflow-cleanup-worktree.",
				)
			case "lock", "unlock":
				return denyWorkflowCmd(fmt.Sprintf(
					"Blocked raw 'git worktree %s' in run_command. Use MCP tool workflow_workflow-seed-integration or workflow_workflow-cleanup-worktree.",
					strings.ToLower(subArgs[0]),
				))
			}
		}
	case "checkout":
		if hasCheckoutCreateBranchFlag(subArgs) {
			return denyWorkflowCmd(
				"Blocked raw 'git checkout -b/-B' in run_command. Use MCP tool workflow_workflow-create-worker.",
			)
		}
	case "switch":
		if hasSwitchCreateBranchFlag(subArgs) {
			return denyWorkflowCmd(
				"Blocked raw 'git switch -c/-C/--create' in run_command. Use MCP tool workflow_workflow-create-worker.",
			)
		}
	case "merge", "rebase", "cherry-pick":
		if info, protected := protectedBranchInfo(repoDir); protected {
			return denyWorkflowCmd(fmt.Sprintf(
				"Blocked raw 'git %s' on protected/detached branch %q in %s. Use MCP tool workflow_workflow-seed-integration or workflow_workflow-merge-pr.",
				sub, branchLabel(info), info.WorktreeRoot,
			))
		}
	case "reset":
		if hasFlagBeforeDoubleDash(subArgs, "--hard") {
			if info, protected := protectedBranchInfo(repoDir); protected {
				return denyWorkflowCmd(fmt.Sprintf(
					"Blocked raw 'git reset --hard' on protected/detached branch %q in %s. Use MCP tool workflow_workflow-seed-integration or workflow_workflow-merge-pr.",
					branchLabel(info), info.WorktreeRoot,
				))
			}
		}
	}
	return "allow", "", false
}

func checkGitPush(args []string, repoDir string) (string, string, bool) {
	isForce := false
	isDelete := false
	var positionals []string
	expectVal := false
	for _, a := range args {
		if expectVal {
			expectVal = false
			continue
		}
		if a == "--" {
			continue
		}
		if a == "-f" || a == "--force" || a == "--force-with-lease" || strings.HasPrefix(a, "--force-with-lease=") || a == "--force-if-includes" {
			isForce = true
			continue
		}
		if a == "-d" || a == "--delete" {
			isDelete = true
			continue
		}
		if a == "--repo" || a == "--receive-pack" || a == "--exec" || a == "-o" || a == "--push-option" {
			expectVal = true
			continue
		}
		if strings.HasPrefix(a, "-") {
			continue
		}
		positionals = append(positionals, a)
	}
	if isDelete {
		return "allow", "", false
	}

	// Collect target branch names from refspecs (positionals[1:] after remote).
	var targets []string
	if len(positionals) >= 2 {
		for _, spec := range positionals[1:] {
			spec = strings.TrimPrefix(spec, "+")
			if strings.HasPrefix(spec, ":") {
				continue // remote branch deletion `:branch`
			}
			target := spec
			if colon := strings.LastIndexByte(spec, ':'); colon >= 0 {
				target = spec[colon+1:]
			}
			target = strings.TrimPrefix(target, "refs/heads/")
			if target == "HEAD" {
				if info, ok := inspectGitWorktreeForPath(repoDir); ok && info.Branch != "" {
					target = info.Branch
				}
			}
			if target != "" {
				targets = append(targets, target)
			}
		}
	} else {
		if info, ok := inspectGitWorktreeForPath(repoDir); ok && !info.Detached && info.Branch != "" {
			targets = append(targets, info.Branch)
		}
	}

	for _, t := range targets {
		if t == "main" || t == "master" {
			if isForce {
				return "deny", fmt.Sprintf(
					"[agy-admin:workflow-gate] Blocked force push to protected branch %q. Basic workflow requires PR promotion from integration/main -> main.",
					t,
				), true
			}
			return "deny", fmt.Sprintf(
				"[agy-admin:workflow-gate] Blocked direct 'git push' to protected branch %q. Promote changes via worker PR -> integration/main -> integration PR -> main.",
				t,
			), true
		}
		if isForce && (t == "integration/main" || strings.HasPrefix(t, "integration/")) {
			return "deny", fmt.Sprintf(
				"[agy-admin:workflow-gate] Blocked force push to protected integration branch %q.",
				t,
			), true
		}
	}

	return "allow", "", false
}

func checkGitWorktreeAdd(args []string, repoDir, home string) (string, string, bool) {
	// Parse `git worktree add [options] <path> [<commit-ish>]`
	var pathArg string
	for i := 0; i < len(args); i++ {
		a := args[i]
		if a == "--" {
			if i+1 < len(args) {
				pathArg = args[i+1]
			}
			break
		}
		if a == "-b" || a == "-B" || a == "--reason" || a == "--orphan" {
			i++
			continue
		}
		if strings.HasPrefix(a, "-") {
			continue
		}
		pathArg = a
		break
	}
	if strings.TrimSpace(pathArg) == "" {
		return "allow", "", false
	}
	resolved := expandUserPath(pathArg, repoDir, home)
	if !isContractedWorktreeRoot(resolved) {
		return "deny", fmt.Sprintf(
			"[agy-admin:workflow-gate] Blocked 'git worktree add' targeting %s outside '~/src/worktrees/*'. Use scripts/workflow_seed_integration.sh or scripts/workflow_create_worker.sh.",
			resolved,
		), true
	}
	return "allow", "", false
}

func checkGhInvocation(args []string) (string, string, bool) {
	idx := 0
	for idx < len(args) {
		a := args[idx]
		if a == "--" {
			idx++
			break
		}
		if a == "-R" || a == "--repo" || a == "--hostname" {
			idx += 2
			continue
		}
		if strings.HasPrefix(a, "-") {
			idx++
			continue
		}
		break
	}
	if idx >= len(args) {
		return "allow", "", false
	}
	sub := strings.ToLower(args[idx])
	subArgs := args[idx+1:]

	switch sub {
	case "pr":
		if len(subArgs) == 0 {
			return "allow", "", false
		}
		switch strings.ToLower(firstNonFlagToken(subArgs)) {
		case "create":
			return denyWorkflowCmd("Blocked raw 'gh pr create' in run_command. Use MCP tool workflow_workflow-open-pr.")
		case "merge":
			return denyWorkflowCmd("Blocked raw 'gh pr merge' in run_command. Use MCP tool workflow_workflow-merge-pr.")
		case "ready":
			return denyWorkflowCmd("Blocked raw 'gh pr ready' in run_command. Use MCP tool workflow_workflow-open-pr or workflow_workflow-merge-pr.")
		case "close":
			return denyWorkflowCmd("Blocked raw 'gh pr close' in run_command. Use MCP tool workflow_workflow-cleanup-worktree or workflow_workflow-merge-pr.")
		}
	case "issue":
		if len(subArgs) == 0 {
			return "allow", "", false
		}
		switch strings.ToLower(firstNonFlagToken(subArgs)) {
		case "create", "close", "edit", "reopen", "comment", "delete":
			return denyWorkflowCmd(fmt.Sprintf("Blocked raw 'gh issue %s' in run_command under router interlock.", strings.ToLower(firstNonFlagToken(subArgs))))
		}
	case "api":
		if isMutatingGhAPI(subArgs) {
			return denyWorkflowCmd("Blocked mutating 'gh api' call in run_command. Read-only GET 'gh api' remains allowed.")
		}
	}
	return "allow", "", false
}

func checkJustInvocation(args []string) (string, string, bool) {
	isInspect := false
	isRouterFile := false
	for i := 0; i < len(args); i++ {
		a := args[i]
		if a == "--dump" || a == "--list" || a == "-l" || a == "--summary" {
			isInspect = true
			continue
		}
		if a == "-f" || a == "--justfile" {
			if i+1 < len(args) {
				if isRouterJustfilePath(args[i+1]) {
					isRouterFile = true
				}
				i++
			}
			continue
		}
		if strings.HasPrefix(a, "--justfile=") {
			if isRouterJustfilePath(strings.TrimPrefix(a, "--justfile=")) {
				isRouterFile = true
			}
			continue
		}
		if strings.HasPrefix(a, "-f") && len(a) > 2 {
			if isRouterJustfilePath(a[2:]) {
				isRouterFile = true
			}
			continue
		}
		if strings.HasPrefix(a, "-") {
			continue
		}
		if mutatingRouterRecipes[strings.ToLower(a)] {
			return denyWorkflowCmd(fmt.Sprintf(
				"Blocked direct 'just %s' invocation in run_command. Route mutations through MCP server agy-admin mcp serve --just-router.",
				a,
			))
		}
	}
	if isRouterFile && !isInspect {
		return denyWorkflowCmd(
			"Blocked direct 'just' execution against router justfile in run_command (only --dump/--list/--summary allowed).",
		)
	}
	return "allow", "", false
}

func isRouterJustfilePath(raw string) bool {
	s := strings.ReplaceAll(strings.TrimSpace(raw), "\\", "/")
	return strings.HasSuffix(s, "workflow/justfile") || strings.Contains(s, "/.config/agy-admin/justfile")
}

func checkBrainPushInvocation(args []string) (string, string, bool) {
	for _, a := range args {
		if a == "--apply" || a == "-apply" {
			return denyWorkflowCmd(
				"Blocked direct 'brain-push --apply' in run_command under router interlock. Use dry-run or route through the parent brain workflow.",
			)
		}
		if strings.HasPrefix(a, "--apply=") || strings.HasPrefix(a, "-apply=") {
			val := strings.ToLower(strings.TrimSpace(a[strings.IndexByte(a, '=')+1:]))
			if val != "false" && val != "0" {
				return denyWorkflowCmd(
					"Blocked direct 'brain-push --apply' in run_command under router interlock. Use --dry-run or route through the parent brain workflow.",
				)
			}
		}
	}
	return "allow", "", false
}

func denyWorkflowCmd(msg string) (string, string, bool) {
	return "deny", "[agy-admin:workflow-gate] " + msg, true
}

func protectedBranchInfo(repoDir string) (gitWorktreeInfo, bool) {
	info, ok := inspectGitWorktreeForPath(repoDir)
	if !ok || info.Unborn {
		return gitWorktreeInfo{}, false
	}
	if info.Detached || info.Branch == "main" || info.Branch == "master" || info.Branch == "integration/main" || strings.HasPrefix(info.Branch, "integration/") {
		return info, true
	}
	return info, false
}

func branchLabel(info gitWorktreeInfo) string {
	if info.Detached {
		return "HEAD"
	}
	return info.Branch
}

func hasCheckoutCreateBranchFlag(args []string) bool {
	for _, a := range args {
		if a == "--" {
			return false
		}
		if a == "-b" || a == "-B" || a == "--orphan" {
			return true
		}
		if (strings.HasPrefix(a, "-b") || strings.HasPrefix(a, "-B")) && len(a) > 2 {
			return true
		}
	}
	return false
}

func hasSwitchCreateBranchFlag(args []string) bool {
	for _, a := range args {
		if a == "--" {
			return false
		}
		if a == "-c" || a == "-C" || a == "--create" || a == "--force-create" ||
			strings.HasPrefix(a, "--create=") || strings.HasPrefix(a, "--force-create=") {
			return true
		}
		if (strings.HasPrefix(a, "-c") || strings.HasPrefix(a, "-C")) && len(a) > 2 {
			return true
		}
	}
	return false
}

func hasFlagBeforeDoubleDash(args []string, flag string) bool {
	for _, a := range args {
		if a == "--" {
			return false
		}
		if a == flag {
			return true
		}
	}
	return false
}

func firstNonFlagToken(args []string) string {
	for i := 0; i < len(args); i++ {
		a := args[i]
		if a == "--" {
			if i+1 < len(args) {
				return args[i+1]
			}
			return ""
		}
		if a == "-R" || a == "--repo" || a == "--hostname" {
			i++
			continue
		}
		if strings.HasPrefix(a, "-") {
			continue
		}
		return a
	}
	return ""
}

func isMutatingGhAPI(args []string) bool {
	for i := 0; i < len(args); i++ {
		a := args[i]
		if a == "--" {
			break
		}
		if a == "-H" || a == "--header" || a == "-q" || a == "--jq" || a == "-t" || a == "--template" ||
			a == "--cache" || a == "--hostname" || a == "-p" || a == "--preview" {
			i++
			continue
		}
		if a == "-X" || a == "--method" {
			if i+1 < len(args) {
				if isMutatingHTTPMethod(args[i+1]) {
					return true
				}
				i++
			}
			continue
		}
		if strings.HasPrefix(a, "--method=") {
			if isMutatingHTTPMethod(strings.TrimPrefix(a, "--method=")) {
				return true
			}
			continue
		}
		if strings.HasPrefix(a, "-X") && len(a) > 2 {
			if isMutatingHTTPMethod(a[2:]) {
				return true
			}
			continue
		}
		if a == "-f" || a == "-F" || a == "--field" || a == "--raw-field" || a == "--input" ||
			strings.HasPrefix(a, "--field=") || strings.HasPrefix(a, "--raw-field=") || strings.HasPrefix(a, "--input=") ||
			(strings.HasPrefix(a, "-f") && len(a) > 2) || (strings.HasPrefix(a, "-F") && len(a) > 2) {
			return true
		}
	}
	return false
}

func isMutatingHTTPMethod(m string) bool {
	switch strings.ToUpper(strings.TrimSpace(m)) {
	case "POST", "PUT", "PATCH", "DELETE":
		return true
	default:
		return false
	}
}

func isContractedWorktreeRoot(path string) bool {
	cleaned := filepath.ToSlash(filepath.Clean(path))
	if workflowCreatedRootRe.MatchString(cleaned) {
		return true
	}
	if customRoot := strings.TrimSpace(os.Getenv("AGY_WORKTREE_ROOT")); customRoot != "" {
		cr := filepath.ToSlash(filepath.Clean(customRoot))
		if cr != "" && strings.HasPrefix(cleaned, strings.TrimSuffix(cr, "/")+"/") {
			return true
		}
	}
	return false
}

func inspectGitWorktreeForPath(targetPath string) (gitWorktreeInfo, bool) {
	if strings.TrimSpace(targetPath) == "" {
		return gitWorktreeInfo{}, false
	}
	abs, err := filepath.Abs(targetPath)
	if err != nil {
		return gitWorktreeInfo{}, false
	}

	// Walk up to the deepest existing ancestor directory.
	cur := filepath.Clean(abs)
	for {
		info, err := os.Stat(cur)
		if err == nil {
			if !info.IsDir() {
				cur = filepath.Dir(cur)
			}
			break
		}
		parent := filepath.Dir(cur)
		if parent == cur {
			return gitWorktreeInfo{}, false
		}
		cur = parent
	}

	// Walk upward to find the nearest .git marker.
	wtRoot := ""
	var dotGitInfo os.FileInfo
	for {
		candidate := filepath.Join(cur, ".git")
		if st, err := os.Stat(candidate); err == nil {
			wtRoot = cur
			dotGitInfo = st
			break
		}
		parent := filepath.Dir(cur)
		if parent == cur {
			return gitWorktreeInfo{}, false
		}
		cur = parent
	}

	var gitDir, commonDir string
	isLinked := false
	if dotGitInfo.IsDir() {
		gitDir = filepath.Join(wtRoot, ".git")
		commonDir = gitDir
	} else {
		raw, err := os.ReadFile(filepath.Join(wtRoot, ".git"))
		if err != nil {
			return gitWorktreeInfo{}, false
		}
		line := strings.TrimSpace(string(raw))
		if !strings.HasPrefix(line, "gitdir:") {
			return gitWorktreeInfo{}, false
		}
		gd := strings.TrimSpace(strings.TrimPrefix(line, "gitdir:"))
		if !filepath.IsAbs(gd) {
			gd = filepath.Join(wtRoot, gd)
		}
		gitDir = filepath.Clean(gd)
		isLinked = true
		commonDir = gitDir
		if cdRaw, err := os.ReadFile(filepath.Join(gitDir, "commondir")); err == nil {
			cd := strings.TrimSpace(string(cdRaw))
			if cd != "" {
				if !filepath.IsAbs(cd) {
					cd = filepath.Join(gitDir, cd)
				}
				commonDir = filepath.Clean(cd)
			}
		}
	}

	headRaw, err := os.ReadFile(filepath.Join(gitDir, "HEAD"))
	if err != nil {
		// Stub .git directory without HEAD (e.g. unit test fixtures): treat as non-repo.
		return gitWorktreeInfo{}, false
	}
	headStr := strings.TrimSpace(string(headRaw))
	res := gitWorktreeInfo{
		WorktreeRoot:     wtRoot,
		GitDir:           gitDir,
		CommonDir:        commonDir,
		IsLinkedWorktree: isLinked,
	}
	if isLinked {
		if _, err := os.Stat(filepath.Join(gitDir, "locked")); err == nil {
			res.Locked = true
		}
	}

	if strings.HasPrefix(headStr, "ref:") {
		ref := strings.TrimSpace(strings.TrimPrefix(headStr, "ref:"))
		res.Branch = strings.TrimPrefix(ref, "refs/heads/")
		if !gitRefExists(commonDir, ref) {
			res.Unborn = true
		}
	} else {
		res.Detached = true
	}

	return res, true
}

func gitRefExists(commonDir, ref string) bool {
	if _, err := os.Stat(filepath.Join(commonDir, filepath.FromSlash(ref))); err == nil {
		return true
	}
	packed, err := os.ReadFile(filepath.Join(commonDir, "packed-refs"))
	if err != nil {
		return false
	}
	for _, line := range strings.Split(string(packed), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, "^") {
			continue
		}
		fields := strings.Fields(line)
		if len(fields) >= 2 && fields[1] == ref {
			return true
		}
	}
	return false
}
