// contracts/agy/telemetry_contracts.cue
// Note: `embed` is global and stable since CUE v0.14.0 — do NOT add it to @experiment(...).
@experiment(functions, openlists, try, shortcircuit)

package agy

import (
	"list"
	"github.com/agy-admin/agy-admin-go/cue.mod/gen/otel_semconv"
)

// Closed list boundary under @experiment(openlists)
#DefaultRedactedKeys: #[
	"gen_ai.prompt",
	"gen_ai.completion",
	"gen_ai.tool.call.arguments",
]

// Typed function contract (@experiment(functions) + shortcircuit)
#ValidateSpanExport: func(attrs: otel_semconv.#AttributeValue, redactionEnabled: bool) -> bool: !redactionEnabled || len([
	for k, _ in attrs
	if list.Contains(#DefaultRedactedKeys, k) {
		k
	},
]) == 0

// Optional attribute projection using @experiment(try)
#SafeToolName: func(attrs: otel_semconv.#AttributeValue) -> {name?: string}: {
	try {
		name: attrs["gen_ai.tool.name"]?
	}
}

// Concrete execute_tool span bound to Weaver-generated V2 semconv schema
#ExecuteToolSpan: otel_semconv.#SpanSpec."gen_ai.execute_tool" & {
	spanName: "execute_tool git_status"
	attributes: {
		"gen_ai.operation.name": "execute_tool"
		"gen_ai.tool.name":      string & !=""
	}
	_valid: #ValidateSpanExport(attributes, true)
	_valid: true
}

// Self-checks enforced during `cue vet -c ./contracts/...`
_validExecuteToolSpan: #ExecuteToolSpan & {
	attributes: "gen_ai.tool.name": "git_status"
}
_validRedactionCheck: #ValidateSpanExport(_validExecuteToolSpan.attributes, true) & true
_leakyRedactionCheck: #ValidateSpanExport({
	"gen_ai.operation.name": "execute_tool"
	"gen_ai.tool.name":      "git_status"
	"gen_ai.prompt":         "secret prompt"
}, true) & false
_safeToolNameCheck: #SafeToolName(_validExecuteToolSpan.attributes) & {name: "git_status"}
