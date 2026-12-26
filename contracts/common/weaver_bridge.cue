// contracts/common/weaver_bridge.cue
// Matches Rust structs in scripts/weaver_resolve_and_check.rs 1:1.
package common

#TemplateTarget: {
	name:         string & !=""
	template_dir: string & !=""
	output_dir:   string & !=""
	target:       string & !=""
}

#WeaverBridgeRequest: {
	registry_dir:           string & !=""
	package_out_dir:        string & !=""
	policy_dirs?:           [...string]
	templates?:             [...#TemplateTarget]
	weaver_bin?:            string & !=""
	resolved_registry_uri?: string & !=""
	include_unreferenced?:  bool
	generate_from_package?: bool
	skip_package?:          bool
}

#StepResult: {
	step:      string & !=""
	ok:        bool
	exit_code: int | null
	stdout:    string
	stderr:    string
}

#WeaverBridgeResponse: {
	ok:              bool
	package_out_dir: string
	steps:           [...#StepResult]
	error?:          string
}

// Concrete default request for the local Weaver V2 -> CUE pipeline
defaultBridgeRequest: #WeaverBridgeRequest & {
	registry_dir:          "./semconv/model"
	package_out_dir:       "./semconv/dist"
	policy_dirs:           ["./upstream/opentelemetry-weaver-packages/policies/check"]
	resolved_registry_uri: "resolved.yaml"
	include_unreferenced:  true
	generate_from_package: false
	skip_package:          false
	templates: [
		{
			name:         "cue"
			template_dir: "./semconv/templates"
			target:       "cue"
			output_dir:   "./cue.mod/gen/otel_semconv"
		},
	]
}
