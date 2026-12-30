#!/usr/bin/env bash
# Fail-closed Antigravity lifecycle hook launcher for the agy-admin plugin.
# Always exits 0 with strict Antigravity-valid JSON on stdout so missing binaries
# or build failures cannot silently fail open.
set -uo pipefail

MODE="${1:-}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="${PLUGIN_ROOT:-$(cd -- "$SCRIPT_DIR/.." && pwd)}"

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '%s' "$s"
}

fail_closed() {
  local msg
  msg="$(json_escape "$1")"
  case "$MODE" in
    pre-subagent|pre-read|pre-write|pre-command)
      printf '{"decision":"deny","reason":"%s"}\n' "$msg"
      ;;
    pre-invocation)
      printf '{"injectSteps":[{"errorMessage":{"userMessage":"%s"}}],"terminationBehavior":"terminate"}\n' "$msg"
      ;;
    stop)
      printf '{"decision":"stop"}\n'
      ;;
    *)
      printf '{}\n'
      ;;
  esac
  exit 0
}

# 1. Explicit binary override
if [[ -n "${AGY_ADMIN_BIN:-}" && -x "${AGY_ADMIN_BIN}" ]]; then
  exec "${AGY_ADMIN_BIN}" hook "$MODE"
fi

# 2. Compute fast source fingerprint so cached binaries rebuild automatically on plugin update
compute_stamp() {
  local files=()
  local candidate
  for candidate in \
    "$PLUGIN_DIR/plugin.json" \
    "$PLUGIN_DIR/hooks.json" \
    "$PLUGIN_DIR/go.sum" \
    "$PLUGIN_DIR/embed.go" \
    "$PLUGIN_DIR/contracts/agy/swarm_guard.cue" \
    "$PLUGIN_DIR/contracts/agy/manual_schemas.cue" \
    "$PLUGIN_DIR/contracts/basic_workflow/main.cue" \
    "$PLUGIN_DIR/cmd/agy-admin/main.go" \
    "$PLUGIN_DIR"/pkg/guard/*.go \
    "$PLUGIN_DIR"/pkg/hookguard/*.go; do
    [[ -f "$candidate" ]] && files+=("$candidate")
  done
  if ((${#files[@]} == 0)); then
    printf 'nostamp'
    return
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${files[@]}" 2>/dev/null | sha256sum | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "${files[@]}" 2>/dev/null | shasum -a 256 | awk '{print $1}'
  else
    cksum "${files[@]}" 2>/dev/null | cksum | awk '{print $1}'
  fi
}

STAMP="$(compute_stamp)"

# 3. Pre-built local binary in plugin root (from `just build`)
LOCAL_BIN="$PLUGIN_DIR/bin/agy-admin"
LOCAL_STAMP="$PLUGIN_DIR/bin/.agy-admin.stamp"
if [[ -x "$LOCAL_BIN" ]]; then
  if [[ ! -f "$LOCAL_STAMP" ]] || [[ "$(cat "$LOCAL_STAMP" 2>/dev/null || true)" == "$STAMP" ]]; then
    exec "$LOCAL_BIN" hook "$MODE"
  fi
fi

# 4. Persistent per-plugin cached binary in PLUGIN_DATA (or XDG cache)
CACHE_BASE="${PLUGIN_DATA:-${XDG_CACHE_HOME:-$HOME/.cache}/agy-admin}"
CACHE_DIR="$CACHE_BASE/bin"
CACHE_BIN="$CACHE_DIR/agy-admin"
CACHE_STAMP="$CACHE_DIR/.agy-admin.stamp"

if [[ -x "$CACHE_BIN" && -f "$CACHE_STAMP" ]] && [[ "$(cat "$CACHE_STAMP" 2>/dev/null || true)" == "$STAMP" ]]; then
  exec "$CACHE_BIN" hook "$MODE"
fi

# 5. Build fresh binary into writable cache dir (never writes into read-only PLUGIN_ROOT)
if command -v go >/dev/null 2>&1 && [[ -f "$PLUGIN_DIR/go.mod" ]]; then
  mkdir -p "$CACHE_DIR" 2>/dev/null || fail_closed "agy-admin: cannot create cache dir $CACHE_DIR"
  LOCK_FILE="$CACHE_DIR/.build.lock"
  BUILD_LOG="$CACHE_DIR/.build.log"
  build_cmd() {
    if [[ -x "$CACHE_BIN" && -f "$CACHE_STAMP" ]] && [[ "$(cat "$CACHE_STAMP" 2>/dev/null || true)" == "$STAMP" ]]; then
      return 0
    fi
    local tmp_bin="$CACHE_DIR/.agy-admin.$$"
    if (cd "$PLUGIN_DIR" && go build -o "$tmp_bin" ./cmd/agy-admin >"$BUILD_LOG" 2>&1); then
      chmod 0755 "$tmp_bin" 2>/dev/null || true
      mv -f "$tmp_bin" "$CACHE_BIN"
      printf '%s\n' "$STAMP" > "$CACHE_STAMP"
      return 0
    fi
    rm -f "$tmp_bin" 2>/dev/null || true
    return 1
  }

  if command -v flock >/dev/null 2>&1; then
    exec 9>"$LOCK_FILE"
    flock -w 12 9 || fail_closed "agy-admin: timed out waiting for binary build lock"
    build_cmd || fail_closed "agy-admin: go build failed ($(tail -n 3 "$BUILD_LOG" 2>/dev/null | tr '\n' ' '))"
    flock -u 9
    exec 9>&-
  else
    build_cmd || fail_closed "agy-admin: go build failed ($(tail -n 3 "$BUILD_LOG" 2>/dev/null | tr '\n' ' '))"
  fi
  exec "$CACHE_BIN" hook "$MODE"
fi

# 6. Fallback to installed agy-admin binary on PATH if Go toolchain is absent
if PATH_BIN="$(command -v agy-admin 2>/dev/null)" && [[ -x "$PATH_BIN" ]]; then
  exec "$PATH_BIN" hook "$MODE"
fi

fail_closed "agy-admin: no agy-admin binary found and Go toolchain is unavailable. Run 'just install-plugin' or 'go install github.com/agy-admin/agy-admin-go/cmd/agy-admin@latest'."
