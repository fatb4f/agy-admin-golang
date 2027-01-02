package router

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"path/filepath"
	"sort"
	"strings"
	"sync"
)

// JustfileSpec configures one justfile exposed by the MCP server.
// Use Namespace to avoid tool name collisions when multiple justfiles are mounted.
type JustfileSpec struct {
	Namespace string
	Path      string
}

// ParseJustfileSpec parses either "<path>" or "<namespace>:<path>".
func ParseJustfileSpec(raw string) (JustfileSpec, error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return JustfileSpec{}, fmt.Errorf("empty justfile spec")
	}
	// Split on ':' only when the prefix looks like a simple identifier namespace
	// (avoids clobbering absolute paths with colons elsewhere).
	if idx := strings.IndexByte(s, ':'); idx > 0 {
		ns := strings.TrimSpace(s[:idx])
		path := strings.TrimSpace(s[idx+1:])
		if isNamespaceToken(ns) && path != "" {
			return JustfileSpec{Namespace: ns, Path: path}, nil
		}
	}
	return JustfileSpec{Path: s}, nil
}

func isNamespaceToken(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isLower := c >= 'a' && c <= 'z'
		isUpper := c >= 'A' && c <= 'Z'
		isDigit := c >= '0' && c <= '9'
		if !isLower && !isUpper && !isDigit && c != '_' && c != '-' {
			return false
		}
	}
	return true
}

// ServerOptions configures a stdio JSON-RPC 2.0 MCP server backed by Router.
type ServerOptions struct {
	Justfiles         []JustfileSpec
	DefaultWorkingDir string
	DotenvPath        string
}

// Server exposes validated #WorkflowRouterJustModule recipes over MCP stdio.
type Server struct {
	router *Router
	opts   ServerOptions
	mu     sync.Mutex
}

// NewServer constructs an MCP stdio server wrapping an initialized Router.
func NewServer(r *Router, opts ServerOptions) *Server {
	return &Server{router: r, opts: opts}
}

type rpcRequest struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method"`
	Params  json.RawMessage `json:"params,omitempty"`
}

type rpcResponse struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id"`
	Result  any             `json:"result,omitempty"`
	Error   *rpcError       `json:"error,omitempty"`
}

type rpcError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

type mcpTool struct {
	Name        string         `json:"name"`
	Description string         `json:"description,omitempty"`
	InputSchema map[string]any `json:"inputSchema"`
	Annotations map[string]any `json:"annotations,omitempty"`
}

type toolTarget struct {
	spec   JustfileSpec
	recipe RecipeMeta
}

// ServeStdio serves newline-delimited JSON-RPC 2.0 MCP messages until EOF or ctx cancellation.
func (s *Server) ServeStdio(ctx context.Context, in io.Reader, out io.Writer) error {
	scanner := bufio.NewScanner(in)
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)

	for scanner.Scan() {
		select {
		case <-ctx.Done():
			return ctx.Err()
		default:
		}
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		resp := s.handleLine(ctx, []byte(line))
		if resp == nil {
			continue
		}
		if err := s.writeResponse(out, resp); err != nil {
			return err
		}
	}
	if err := scanner.Err(); err != nil {
		return fmt.Errorf("read MCP stdin: %w", err)
	}
	return nil
}

func (s *Server) writeResponse(out io.Writer, resp *rpcResponse) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	b, err := json.Marshal(resp)
	if err != nil {
		return fmt.Errorf("marshal MCP response: %w", err)
	}
	b = append(b, '\n')
	_, err = out.Write(b)
	return err
}

func (s *Server) handleLine(ctx context.Context, line []byte) *rpcResponse {
	var req rpcRequest
	if err := json.Unmarshal(line, &req); err != nil {
		return &rpcResponse{
			JSONRPC: "2.0",
			ID:      json.RawMessage("null"),
			Error:   &rpcError{Code: -32700, Message: fmt.Sprintf("parse error: %v", err)},
		}
	}

	// Notifications omit id and expect no response.
	isNotification := len(req.ID) == 0 || strings.TrimSpace(string(req.ID)) == ""

	switch req.Method {
	case "initialize":
		if isNotification {
			return nil
		}
		return &rpcResponse{
			JSONRPC: "2.0",
			ID:      req.ID,
			Result: map[string]any{
				"protocolVersion": "2024-11-05",
				"capabilities": map[string]any{
					"tools": map[string]any{},
				},
				"serverInfo": map[string]any{
					"name":    "agy-admin-just-router",
					"version": "0.1.0",
				},
			},
		}

	case "notifications/initialized":
		return nil

	case "ping":
		if isNotification {
			return nil
		}
		return &rpcResponse{
			JSONRPC: "2.0",
			ID:      req.ID,
			Result:  map[string]any{},
		}

	case "tools/list":
		if isNotification {
			return nil
		}
		tools, _, err := s.collectTools()
		if err != nil {
			return &rpcResponse{
				JSONRPC: "2.0",
				ID:      req.ID,
				Error:   &rpcError{Code: -32000, Message: err.Error()},
			}
		}
		return &rpcResponse{
			JSONRPC: "2.0",
			ID:      req.ID,
			Result:  map[string]any{"tools": tools},
		}

	case "tools/call":
		if isNotification {
			return nil
		}
		return s.handleToolCall(ctx, req.ID, req.Params)

	default:
		if isNotification {
			return nil
		}
		return &rpcResponse{
			JSONRPC: "2.0",
			ID:      req.ID,
			Error:   &rpcError{Code: -32601, Message: fmt.Sprintf("Method not found: %s", req.Method)},
		}
	}
}

func (s *Server) collectTools() ([]mcpTool, map[string]toolTarget, error) {
	targets := make(map[string]toolTarget)
	tools := make([]mcpTool, 0)

	for _, spec := range s.opts.Justfiles {
		mod, _, err := s.router.LoadJustfile(spec.Path)
		if err != nil {
			return nil, nil, err
		}
		for name, meta := range mod.Recipes {
			toolName := name
			if spec.Namespace != "" {
				toolName = spec.Namespace + "_" + name
			}
			if _, dup := targets[toolName]; dup {
				return nil, nil, fmt.Errorf("duplicate MCP tool name %q across mounted justfiles", toolName)
			}
			targets[toolName] = toolTarget{spec: spec, recipe: meta}

			props := make(map[string]any, len(meta.Recipe.Parameters))
			required := make([]string, 0)
			for _, p := range meta.Recipe.Parameters {
				prop := map[string]any{
					"type": "string",
				}
				if def, err := resolveParameterDefault(p.Default, s.defaultWD(mod.Path)); err == nil {
					prop["default"] = def
				}
				if meta.Group == "mutating" && p.Name == "dry_run" {
					prop["description"] = "Defaults to 'true' (dry-run). Set 'false' to execute mutation."
				}
				props[p.Name] = prop
				if isNullDefault(p.Default) {
					required = append(required, p.Name)
				}
			}

			schema := map[string]any{
				"type":                 "object",
				"properties":           props,
				"additionalProperties": false,
			}
			if len(required) > 0 {
				schema["required"] = required
			}

			isRO := meta.Group == "readonly"
			tools = append(tools, mcpTool{
				Name:        toolName,
				Description: meta.Doc,
				InputSchema: schema,
				Annotations: map[string]any{
					"readOnlyHint":    isRO,
					"destructiveHint": !isRO,
				},
			})
		}
	}

	sort.Slice(tools, func(i, j int) bool { return tools[i].Name < tools[j].Name })
	return tools, targets, nil
}

func (s *Server) handleToolCall(ctx context.Context, id json.RawMessage, params json.RawMessage) *rpcResponse {
	var call struct {
		Name      string         `json:"name"`
		Arguments map[string]any `json:"arguments"`
	}
	if err := json.Unmarshal(params, &call); err != nil {
		return &rpcResponse{
			JSONRPC: "2.0",
			ID:      id,
			Error:   &rpcError{Code: -32602, Message: fmt.Sprintf("invalid params: %v", err)},
		}
	}
	_, targets, err := s.collectTools()
	if err != nil {
		return &rpcResponse{
			JSONRPC: "2.0",
			ID:      id,
			Error:   &rpcError{Code: -32000, Message: err.Error()},
		}
	}
	target, ok := targets[call.Name]
	if !ok {
		return &rpcResponse{
			JSONRPC: "2.0",
			ID:      id,
			Error:   &rpcError{Code: -32602, Message: fmt.Sprintf("unknown tool %q", call.Name)},
		}
	}

	wd := s.defaultWD(target.spec.Path)
	res, err := s.router.Invoke(ctx, target.spec.Path, target.recipe.Name, call.Arguments, wd)
	if err != nil {
		return &rpcResponse{
			JSONRPC: "2.0",
			ID:      id,
			Result: map[string]any{
				"content": []map[string]any{{"type": "text", "text": err.Error()}},
				"isError": true,
			},
		}
	}

	payload, _ := json.MarshalIndent(res, "", "  ")
	return &rpcResponse{
		JSONRPC: "2.0",
		ID:      id,
		Result: map[string]any{
			"content": []map[string]any{{"type": "text", "text": string(payload)}},
			"isError": !res.OK,
		},
	}
}

func (s *Server) defaultWD(justfilePath string) string {
	if strings.TrimSpace(s.opts.DefaultWorkingDir) != "" {
		return s.opts.DefaultWorkingDir
	}
	return filepath.Dir(justfilePath)
}
