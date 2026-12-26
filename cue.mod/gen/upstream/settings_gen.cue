// Antigravity CLI settings
//
// Settings for Antigravity CLI, stored in
// ~/.gemini/antigravity-cli/settings.json. Every key is optional, and a key
// you leave out uses its default. The CLI keeps keys it doesn't recognize.
// Documentation: https://antigravity.google/docs/settings?tab=cli
package upstream

import (
	"strings"
	"list"
)

#agy_cli_settings_schema: {
	@jsonschema(schema="https://json-schema.org/draft/2020-12/schema")
	@jsonschema(id="https://antigravity.google/schemas/v1/settings.json")

	// URL of this schema, for editor autocomplete and validation. The CLI ignores it.
	$schema?: string

	// Execution mode the CLI starts in: "" (default mode, which asks before file
	// edits), "accept-edits" (approves workspace file edits automatically), "auto"
	// (approves workspace edits, reads files outside the workspace without
	// prompting in CLI 1.5.14+ while outside-workspace writes still prompt, runs
	// commands in the terminal sandbox, and evaluates commands outside the sandbox
	// so safe commands run and irreversible actions prompt; CLI 1.3.5+ on macOS
	// and Linux and 1.4.4+ on Windows, needs the terminal sandbox, and isn't
	// available for business or enterprise accounts), or "plan" (researches and
	// plans before making changes). --mode overrides it for one session. If
	// agentMode isn't set, CLI 1.5.7+ starts in "auto" where it's available and in
	// default mode otherwise; set "" to always start in default mode. If "auto"
	// isn't available, the CLI starts in default mode.
	agentMode?: "" | "accept-edits" | "auto" | "plan"

	// Opens bare interactive CLI sessions in Agent View by default without passing
	// the agentview subcommand (CLI 1.6.0+). Takes effect on the next launch.
	// Local sessions attach to or start the shared local CLI server unless
	// --no-server is passed. Launches that continue or resume a conversation (-c,
	// -r, --conversation, --resume), pass an initial prompt (-i), or pass
	// --remote-control stay in single-conversation view. /config: Agent View on
	// Start.
	agentViewOnStart?: bool

	// Lets the agent read and edit files outside your workspace folders, subject to
	// toolPermission, agentMode, and your permission rules (in "auto" mode in CLI
	// 1.5.14+, outside-workspace file reads are already allowed by default while
	// outside-workspace writes still prompt unless this is true or a write_file
	// allow rule matches). /config: Non-Workspace Access.
	allowNonWorkspaceAccess?: bool

	// How the TUI uses the terminal: "default" renders the conversation inline and
	// opens full-screen views in the alternate screen, "always" runs the whole TUI
	// in the alternate screen, and "never" never uses the alternate screen.
	// /config: Rendering Mode ("never" is available only here).
	altScreenMode?: "default" | "always" | "never"

	// Whether the agent waits for your review when it asks for feedback on an
	// artifact, such as an implementation plan: "asks-for-review" always waits,
	// "agent-decides" currently works the same as "asks-for-review", and
	// "always-proceed" never waits. It doesn't affect file edits. /config:
	// Artifact Review.
	artifactReviewPolicy?: "asks-for-review" | "agent-decides" | "always-proceed"

	// In inline rendering, clears the terminal scrollback when the CLI redraws the
	// conversation, such as after you resize the window.
	clearScrollbackOnResize?: bool

	// Color theme: a built-in scheme, "terminal" (uses your terminal's colors),
	// "adaptive" (switches between lightColorScheme and darkColorScheme when your
	// terminal's background changes), or the name of a custom theme in
	// ~/.gemini/antigravity-cli/themes/. /config: Color Scheme.
	colorScheme?: matchN(>=1, [
		"terminal" |
			"light" |
			"solarized light" |
			"colorblind-friendly light" |
			"dark" |
			"solarized dark" |
			"colorblind-friendly dark" |
			"tokyo night" |
			"adaptive",
		strings.MinRunes(1),
	])

	// In alt-screen mode, copies text to the clipboard when you release a mouse
	// selection. When false, the artifact viewer uses your terminal's own text
	// selection. /config: Copy on Select.
	copyOnSelect?: bool

	// Extra models for /model when you use a Gemini API key. The CLI reads it only
	// when modelProvider is "gemini" and GEMINI_API_KEY is set, and ignores it
	// when you sign in with a Google Account.
	customModelsConfig?: #customModelsConfig

	// The color scheme (built-in or custom dark theme) that colorScheme "adaptive"
	// uses on a dark terminal background. Other color schemes ignore it. /config:
	// Color Scheme › Dark.
	darkColorScheme?: matchN(>=1, [
		"terminal" | "dark" | "solarized dark" | "colorblind-friendly dark" | "tokyo night",
		strings.MinRunes(1),
	])

	// In headless mode (-p), sends prompts that start with / to the model as typed
	// instead of running slash commands or skills. Same as
	// --disable-slash-commands.
	disableSlashCommands?: bool

	// External editor for opening artifacts and files and for composing prompts
	// (Ctrl+G). "auto" uses $EDITOR, then falls back to vim (macOS and Linux) or
	// to edit and notepad (Windows). Any other value is run as the editor command.
	// /config: Editor.
	editor?: string

	// Editing model for the prompt: "default" or "vim" (modal editing). /config: Editor Mode.
	editorMode?: "default" | "vim"

	// Not read from settings.json. Enable Telemetry in /config is saved with your
	// account, and the CLI removes this key when it saves the file.
	enableTelemetry?: _ @deprecated()

	// Runs the agent's terminal commands in the terminal sandbox. Since CLI 1.4.4,
	// it has no effect where the sandbox isn't available. --sandbox turns it on
	// for one session. /config: Sandbox Mode.
	enableTerminalSandbox?: bool

	// Saved by the "Use a Google Cloud project" sign-in option, which uses it to
	// fill in the next sign-in. You don't need to edit it.
	gcp?: #gcpConfig

	// Hides the list of active subagents and background tasks below the prompt box.
	// /config: Show Active Tasks (inverted).
	hideActiveItems?: bool

	// Number of prompt history entries kept on disk. The CLI trims the history when
	// it exits: -1 keeps every entry, and 0 clears the history.
	historySize?: int & >=-1

	// Not read from settings.json. Put hooks in ~/.gemini/config/hooks.json or
	// <workspace>/.agents/hooks.json instead.
	hooks?: _ @deprecated()

	// The color scheme (built-in or custom light theme) that colorScheme "adaptive"
	// uses on a light terminal background. Other color schemes ignore it. /config:
	// Color Scheme › Light.
	lightColorScheme?: matchN(>=1, [
		"terminal" | "light" | "solarized light" | "colorblind-friendly light",
		strings.MinRunes(1),
	])

	// Legacy name for voice. Still read when voice is absent, and replaced by voice on the next save.
	live?: #voice @deprecated()

	// The model chosen with /model, saved by its label. If it's no longer
	// available, the CLI uses the default model and shows a warning.
	model?: string

	// Set to "gemini" to send model requests directly to the Gemini API with the key in GEMINI_API_KEY.
	modelProvider?: "" | "gemini"

	// Rings the terminal bell and shows a desktop notification when the agent needs
	// your approval or an answer, or finishes its turn. /config: Notifications.
	notifications?: bool

	// Models that Orchestrator mode plans and executes with. An empty string or an
	// unavailable model falls back to the role's default.
	orchestrator?: #orchestrator

	// Allow, ask, and deny rules for the agent's tools (the Global scope in
	// /permissions). A deny rule takes precedence over an ask rule, and an ask
	// rule over an allow rule.
	permissions?: #permissions

	// How the /resume picker lists conversations: "none" (one list, most recent
	// first) or "grouped" (grouped by workspace). /config: Conversation Picker
	// Grouping.
	pickerGrouping?: "none" | "grouped"

	// What happens to a message you send while the agent is working: "queue" holds
	// it until the current turn ends, and "send-immediately" interrupts the agent
	// and sends it right away. /config: Queued Messages.
	queuedMessages?: "queue" | "send-immediately"

	// Speed of the progress indicator animation. /config: Animation Speed.
	runningLightSpeed?: "fast" | "medium" | "slow" | "off"

	// Sends network traffic from sandboxed terminal commands through your own HTTP
	// proxy instead of the built-in one. It applies only while the terminal
	// sandbox is on, and your proxy then has to enforce any read_url rules.
	sandboxProxy?: #sandboxProxy

	// Controls whether local interactive CLI sessions attach to or start the shared
	// local CLI server by default (CLI 1.6.0+): "off" keeps regular sessions
	// standalone unless --server or Agent View startup is used, "attach" attaches
	// when a shared CLI server is already running and otherwise stays standalone,
	// and "auto-start" attaches to a running server or starts one in the
	// background when inactive (falling back to standalone on error). Takes effect
	// on the next launch. Launching with agy agentview or agentViewOnStart enabled
	// attaches to or starts a shared server unless --no-server is passed. /config:
	// Shared Server.
	sharedServer?: "off" | "attach" | "auto-start"

	// Shows a brief feedback survey from time to time after a task finishes.
	// /config: Show Feedback Survey.
	showFeedbackSurvey?: bool

	// Streams the model's full thinking in the transcript while it thinks and keeps
	// it expanded when done. Toggled with /thinking.
	showThinking?: bool

	// Shows usage tips while the agent is generating a response. /config: Show Tips.
	showTips?: bool

	// Runs your own script to draw the status line below the prompt box.
	statusLine?: matchN(>=1, [#statusLine, bool])

	// Runs your own script to set the terminal window title.
	title?: matchN(>=1, [#title, bool])

	// When the agent asks before using a tool: "request-review" asks before write,
	// bash, web, and MCP tools unless an allow rule covers them;
	// "proceed-in-sandbox" runs terminal commands without asking when the sandbox
	// is on and the command runs inside it (since CLI 1.4.4, it works like
	// "request-review" where the sandbox isn't available); "always-proceed" runs
	// commands, web requests, and MCP tools without asking unless an ask or deny
	// rule matches; and "strict" asks before every tool action, including file
	// reads, even if an allow rule matches. Deny rules apply in every mode.
	// /config: Tool Permission.
	toolPermission?: "request-review" | "proceed-in-sandbox" | "always-proceed" | "strict"

	// Folders you chose to trust when the CLI asked. The CLI adds entries for you.
	trustedWorkspaces?: [...string]

	// Opt-in live usage indicators around the prompt: "context" shows conversation
	// context window usage as a rounded percentage aligned with the
	// auto-compaction ceiling (for example, ctx 42%) on the bottom prompt divider,
	// "quota" shows the active model's remaining quota bar and percentage in the
	// built-in status line, and "reset" shows time until the active model's quota
	// resets in the built-in status line. /config: Usage Indicators (toggle with
	// Space for a live preview before pressing Enter to save).
	usageIndicators?: list.UniqueItems() & [..."context" | "quota" | "reset"]

	// Uses your AI credits for model requests after your plan's quota runs out. Not
	// available for business accounts. /config: Use AI Credits.
	useG1Credits?: bool

	// Uses your terminal's own cursor shape instead of a block cursor.
	useTerminalCursor?: bool

	// How much of the agent's work the conversation shows: "high" shows every tool
	// call, command, and thought in full; "medium" groups related tool calls and
	// thoughts into summaries while keeping commands and responses visible; and
	// "low" shows only responses and collapses tool activity into a token usage
	// summary. /config: Verbosity.
	verbosity?: "high" | "medium" | "low"

	// When editorMode is "vim", starts the prompt in Insert mode and makes a bare
	// Enter submit. /config: Editor Mode › Insert First.
	vimInsertFirst?: bool

	// Voice mode preferences kept across sessions for /voice.
	voice?: #voice

	#customModel: close({
		// Required. The model to call, in the form gemini-api://<base_url>/models/<model>.
		modelName!: string

		// Name shown in /model. Defaults to "Custom Model: <model>".
		label?: string

		// Context window size in tokens, including the response.
		maxTokens?: int & >=1

		// Capabilities of the model. Each one is true unless you set it to false.
		modelFeatures?: close({
			supportsImages?:    bool
			supportsVideo?:     bool
			supportsPdf?:       bool
			supportsAudio?:     bool
			supportsToolCalls?: bool
			supportsThinking?:  bool
			zeroShotCapable?:   bool
		})

		// How tools are presented to the model. TOOL_FORMATTER_TYPE_NONE uses the model
		// API's native tool calling. Unrecognized values fall back to
		// TOOL_FORMATTER_TYPE_XML.
		toolFormatterType?: "TOOL_FORMATTER_TYPE_XML" |
			"TOOL_FORMATTER_TYPE_NONE" |
			"TOOL_FORMATTER_TYPE_HERMES" |
			"TOOL_FORMATTER_TYPE_LLAMA_3" |
			"TOOL_FORMATTER_TYPE_CHAT_TRANSCRIPT" |
			"TOOL_FORMATTER_TYPE_UNSPECIFIED"

		// Optional. Leave it unset; the CLI infers the provider from modelName.
		apiProvider?: string

		// Not used.
		modelId?: string @deprecated()
	})

	#customModelsConfig: close({
		// Custom models by key. The key or the label selects the model in /model or --model.
		customModels?: [string]: #customModel
	})

	#gcpConfig: close({
		// Google Cloud project ID.
		project?: string

		// Location chosen at sign-in.
		location?: "global" | "us" | "eu"
	})

	#orchestrator: close({
		// Model label or ID used for the Orchestrator planner role. An empty string
		// uses the role's default.
		planner?: string

		// Model label or ID used for the Orchestrator executor role. An empty string
		// uses the role's default.
		executor?: string
	})

	// A rule in the form action(target), with no space before the parenthesis.
	// Actions: command, read_file, write_file, read_url, execute_url, and mcp
	// (unsandboxed for business and enterprise accounts). For example: command(git
	// status), read_file(/var/log), read_url(github.com), or mcp(github/*). The
	// CLI ignores rules it can't parse.
	#permissionRule: =~"^(command|read_file|write_file|read_url|execute_url|mcp|unsandboxed)\\(.*\\)$"

	#permissions: close({
		// Actions the agent may take without asking.
		allow?: [...#permissionRule]

		// Actions the agent always asks about first.
		ask?: [...#permissionRule]

		// Actions the agent may never take. Deny rules take precedence over ask and allow rules.
		deny?: [...#permissionRule]
	})

	#sandboxProxy: close({
		// HTTP proxy settings. address and certFile go together, and so do username and
		// password; if either pair is incomplete, the CLI ignores sandboxProxy.
		http?: close({
			// The proxy's host:port.
			"address"?: string

			// Path to the proxy's CA certificate, which the sandbox trusts.
			"certFile"?: string

			// Proxy user name. Requires password.
			"username"?: string

			// Proxy password. Requires username.
			"password"?: string
			address?:    _
			if address != _|_ {
				certFile!: _
			}
			certFile?: _
			if certFile != _|_ {
				address!: _
			}
			username?: _
			if username != _|_ {
				password!: _
			}
			password?: _
			if password != _|_ {
				username!: _
			}
			{}
		})
	})

	#statusLine: close({
		// Optional. "command" is the only supported type.
		type?: "command"

		// Shell command to run, through sh -c (cmd /c on Windows). It receives the
		// session state as JSON on stdin, and its output becomes the status line.
		// Multi-line output and ANSI colors are supported, and a leading ~ expands to
		// your home directory.
		command?: string

		// Number of blank lines above the status line.
		padding?: int & >=0

		// Set to false to stop running command and show the built-in status line
		// instead. The command stays in settings.json.
		enabled?: bool

		// When true, shows your status line below the built-in one instead of replacing it.
		stack_with_default?: bool
	})

	#title: close({
		// Optional. "command" is the only supported type.
		type?: "command"

		// Shell command to run, through sh -c (cmd /c on Windows). It receives the
		// session state as JSON on stdin, and its output becomes the window title:
		// lines are joined with spaces and control characters are removed, so print
		// one line of plain text.
		command?: string

		// Set to false to stop updating the title. The command stays in settings.json.
		enabled?: bool
	})

	#voice: close({
		// Mode started by a bare /voice command: "auto" starts live voice mode when
		// available and falls back to dictation, "live" starts live voice mode, and
		// "dictation" starts dictation.
		voiceMode?: "auto" | "live" | "dictation"

		// Spoken voice name for live voice mode (default "Fola" when unset, or the
		// voice shared with Antigravity App).
		voice?: string

		// Leaves the microphone open while the agent speaks.
		fullDuplex?: bool

		// Voice output volume percentage from 0 (silent) to 100. Omit to use the volume
		// shared with Antigravity App.
		volume?: int & >=0 & <=100

		// Voice playback speed multiplier. Omit or set to 0 for 1x.
		playbackSpeed?: >=0
	})
	...
}
