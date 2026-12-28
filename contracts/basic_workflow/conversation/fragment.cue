// contracts/basic_workflow/conversation/fragment.cue
// Conversation reference, NDJSON run transcript, and seed execution binding contracts.
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package conversation

import (
	"list"
	"github.com/agy-admin/agy-admin-go/contracts/agy"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/otel_semconv"
)

// ---------------------------------------------------------------------------
// Primitives & Enums
// ---------------------------------------------------------------------------

#NonEmptyString: string & !=""

#SHA256Digest: string & =~"^[0-9a-f]{64}$"

#CommitOID: string & =~"^[0-9a-f]{40}$" & !~"^0{40}$"

#Surface: agy.#Surface & (otel_semconv.#AttributeValue & {"agy.surface": _})."agy.surface"

#RunStatus: "success" | "error" | "cancelled" | "timeout"

// ---------------------------------------------------------------------------
// Conversation Reference, Execution Transcript & Seed Binding
// ---------------------------------------------------------------------------

#ConversationRef: #{
	conversationId: #NonEmptyString
	surface:        #Surface
	projectId?:     #NonEmptyString
	promptDigest:   #SHA256Digest
}

#RunTranscript: #{
	conversationId: #NonEmptyString
	surface:        #Surface
	promptDigest:   #SHA256Digest
	events:         [...agy.#AgyNDJSONEvent] & [_, ...]
	result: agy.#AgyHeadlessResult & {
		conversation_id: #NonEmptyString
		status:          #RunStatus
	}
}

#SeedExecutionBinding: #{
	seedId:       string & =~"^[a-z0-9][a-z0-9_-]{2,63}$"
	conversation: #ConversationRef
	execution:    #RunTranscript
	headCommit:   #CommitOID
}

// ---------------------------------------------------------------------------
// Verdict & Validator
// ---------------------------------------------------------------------------

#ConversationVerdict: #{
	ok:         bool
	violations: [...string]
}

#ValidateConversationFn: func(binding: #SeedExecutionBinding) -> #ConversationVerdict

validateConversation: #ValidateConversationFn & (func(binding: #SeedExecutionBinding) -> #ConversationVerdict: {
	let _conv = binding.conversation
	let _exec = binding.execution

	let _convViolations = [
		if _exec.conversationId != _conv.conversationId {
			"execution.conversationId does not match conversation.conversationId"
		},
		if _exec.surface != _conv.surface {
			"execution.surface does not match conversation.surface"
		},
		if _exec.promptDigest != _conv.promptDigest {
			"execution.promptDigest does not match conversation.promptDigest"
		},
		if _exec.result.conversation_id != _exec.conversationId {
			"execution.result.conversation_id does not match execution.conversationId"
		},
		if _exec.result.status != "success" {
			"execution.result.status must be 'success', got '\(_exec.result.status)'"
		},
		if _exec.result.status == "success" && {
			try {
				_e: _exec.result.error?
				v:  _e != _|_ && _e != ""
			}
			v: *false | bool
		}.v {
			"execution.result.error must be absent or empty on success"
		},
	]

	let _matchingResultEvents = [
		for ev in _exec.events
		if ev.event == "result" &&
			ev.result.conversation_id == _exec.conversationId &&
			ev.result.status == _exec.result.status {
			ev
		},
	]
	let _allResultEvents = [
		for ev in _exec.events
		if ev.event == "result" {
			ev
		},
	]
	let _eventViolations = [
		if len(_matchingResultEvents) != 1 {
			"execution.events must contain exactly one matching 'result' event"
		},
		if len(_matchingResultEvents) == 1 && len(_allResultEvents) != 1 {
			"execution.events must not contain additional non-matching 'result' events"
		},
	]

	let _all = list.Concat([
		_convViolations,
		_eventViolations,
	])
	violations: _all
	ok:         len(_all) == 0
})

// ---------------------------------------------------------------------------
// Self-Checks Enforced During `cue vet -c ./contracts/...` (synthetic data)
// ---------------------------------------------------------------------------

_sampleDigest:     "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
_otherDigest:      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
_sampleHeadCommit: "2222222222222222222222222222222222222222"

_sampleResult: {
	conversation_id:  "conv-synth-001"
	status:           "success"
	response:         "implemented conversation fragment"
	duration_seconds: 8.25
	num_turns:        2
	usage: {
		input_tokens:      120
		output_tokens:     64
		thinking_tokens:   16
		cache_read_tokens: 0
		total_tokens:      200
	}
}

_sampleBinding: {
	seedId: "seed-feature-042"
	conversation: {
		conversationId: "conv-synth-001"
		surface:        "desktop"
		projectId:      "agy-admin-golang"
		promptDigest:   _sampleDigest
	}
	execution: {
		conversationId: "conv-synth-001"
		surface:        "desktop"
		promptDigest:   _sampleDigest
		events: [
			{event: "init", init: {phase: "start"}},
			{event: "step_update", step_update: {step: 1}},
			{event: "result", result: _sampleResult},
		]
		result: _sampleResult
	}
	headCommit: _sampleHeadCommit
}

_validConversationCheck: validateConversation(_sampleBinding) & {ok: true, violations: []}

_mismatchedConversationIdRejected: validateConversation({
	seedId:       _sampleBinding.seedId
	conversation: _sampleBinding.conversation
	execution: {
		conversationId: "conv-other-999"
		surface:        _sampleBinding.execution.surface
		promptDigest:   _sampleBinding.execution.promptDigest
		events:         _sampleBinding.execution.events
		result:         _sampleBinding.execution.result
	}
	headCommit: _sampleBinding.headCommit
}) & {ok: false}

_mismatchedSurfaceAndDigestRejected: validateConversation({
	seedId:       _sampleBinding.seedId
	conversation: _sampleBinding.conversation
	execution: {
		conversationId: _sampleBinding.execution.conversationId
		surface:        "cli"
		promptDigest:   _otherDigest
		events:         _sampleBinding.execution.events
		result:         _sampleBinding.execution.result
	}
	headCommit: _sampleBinding.headCommit
}) & {ok: false}

_missingResultEventRejected: validateConversation({
	seedId:       _sampleBinding.seedId
	conversation: _sampleBinding.conversation
	execution: {
		conversationId: _sampleBinding.execution.conversationId
		surface:        _sampleBinding.execution.surface
		promptDigest:   _sampleBinding.execution.promptDigest
		events: [
			{event: "init", init: {phase: "start"}},
		]
		result: _sampleBinding.execution.result
	}
	headCommit: _sampleBinding.headCommit
}) & {ok: false}

_duplicateResultEventsRejected: validateConversation({
	seedId:       _sampleBinding.seedId
	conversation: _sampleBinding.conversation
	execution: {
		conversationId: _sampleBinding.execution.conversationId
		surface:        _sampleBinding.execution.surface
		promptDigest:   _sampleBinding.execution.promptDigest
		events: [
			{event: "result", result: _sampleResult},
			{event: "result", result: _sampleResult},
		]
		result: _sampleBinding.execution.result
	}
	headCommit: _sampleBinding.headCommit
}) & {ok: false}

_errorStatusResult: {
	conversation_id:  "conv-synth-001"
	status:           "error"
	response:         ""
	error:            "execution failed"
	duration_seconds: 1.5
	num_turns:        1
	usage: {
		input_tokens:      50
		output_tokens:     0
		thinking_tokens:   0
		cache_read_tokens: 0
		total_tokens:      50
	}
}

_errorStatusRejected: validateConversation({
	seedId:       _sampleBinding.seedId
	conversation: _sampleBinding.conversation
	execution: {
		conversationId: _sampleBinding.execution.conversationId
		surface:        _sampleBinding.execution.surface
		promptDigest:   _sampleBinding.execution.promptDigest
		events: [
			{event: "result", result: _errorStatusResult},
		]
		result: _errorStatusResult
	}
	headCommit: _sampleBinding.headCommit
}) & {ok: false}

_nonEmptyErrorOnSuccessRejected: validateConversation({
	seedId:       _sampleBinding.seedId
	conversation: _sampleBinding.conversation
	execution: {
		conversationId: _sampleBinding.execution.conversationId
		surface:        _sampleBinding.execution.surface
		promptDigest:   _sampleBinding.execution.promptDigest
		events: [
			{event: "result", result: _sampleResult & {error: "unexpected error text"}},
		]
		result: _sampleResult & {error: "unexpected error text"}
	}
	headCommit: _sampleBinding.headCommit
}) & {ok: false}

_emptyErrorOnSuccessAllowed: validateConversation({
	seedId:       _sampleBinding.seedId
	conversation: _sampleBinding.conversation
	execution: {
		conversationId: _sampleBinding.execution.conversationId
		surface:        _sampleBinding.execution.surface
		promptDigest:   _sampleBinding.execution.promptDigest
		events: [
			{event: "result", result: _sampleResult & {error: ""}},
		]
		result: _sampleResult & {error: ""}
	}
	headCommit: _sampleBinding.headCommit
}) & {ok: true, violations: []}

_mismatchedResultConvIdRejected: validateConversation({
	seedId:       _sampleBinding.seedId
	conversation: _sampleBinding.conversation
	execution: {
		conversationId: _sampleBinding.execution.conversationId
		surface:        _sampleBinding.execution.surface
		promptDigest:   _sampleBinding.execution.promptDigest
		events: [
			{event: "result", result: {
				conversation_id:  "conv-other-999"
				status:           "success"
				response:         "mismatched"
				duration_seconds: 1.0
				num_turns:        1
				usage:            _sampleResult.usage
			}},
		]
		result: {
			conversation_id:  "conv-other-999"
			status:           "success"
			response:         "mismatched"
			duration_seconds: 1.0
			num_turns:        1
			usage:            _sampleResult.usage
		}
	}
	headCommit: _sampleBinding.headCommit
}) & {ok: false}
