#!/usr/bin/env bash
# CLI wrapper for skills and operators running agy-admin subcommands directly
# from an installed plugin directory without requiring agy-admin on PATH.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="${PLUGIN_ROOT:-$(cd -- "$SCRIPT_DIR/.." && pwd)}"

if [[ -n "${AGY_ADMIN_BIN:-}" && -x "${AGY_ADMIN_BIN}" ]]; then
  exec "${AGY_ADMIN_BIN}" "$@"
fi

CACHE_BASE="${PLUGIN_DATA:-${XDG_CACHE_HOME:-$HOME/.cache}/agy-admin}"
CACHE_DIR="$CACHE_BASE/bin"
CACHE_BIN="$CACHE_DIR/agy-admin"

if [[ -x "$PLUGIN_DIR/bin/agy-admin" ]]; then
  exec "$PLUGIN_DIR/bin/agy-admin" "$@"
fi

if [[ -x "$CACHE_BIN" ]]; then
  exec "$CACHE_BIN" "$@"
fi

if command -v go >/dev/null 2>&1 && [[ -f "$PLUGIN_DIR/go.mod" ]]; then
  mkdir -p "$CACHE_DIR"
  tmp_bin="$CACHE_DIR/.agy-admin.$$"
  (cd "$PLUGIN_DIR" && go build -o "$tmp_bin" ./cmd/agy-admin) >&2
  chmod 0755 "$tmp_bin"
  mv -f "$tmp_bin" "$CACHE_BIN"
  exec "$CACHE_BIN" "$@"
fi

if PATH_BIN="$(command -v agy-admin 2>/dev/null)" && [[ -x "$PATH_BIN" ]]; then
  exec "$PATH_BIN" "$@"
fi

echo "agy-admin: binary not found and Go toolchain unavailable" >&2
exit 1
