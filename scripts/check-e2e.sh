#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

tmp="$(mktemp -d "${TMPDIR:-/tmp}/inner-loop-e2e.XXXXXXXX")"
api_port="${INNER_LOOP_E2E_API_PORT:-$((20000 + RANDOM % 10000))}"
mcp_port="${INNER_LOOP_E2E_MCP_PORT:-$((30000 + RANDOM % 10000))}"
api_pid=""
mcp_pid=""
cleanup() {
  local status=$?
  if [ -n "$mcp_pid" ]; then kill "$mcp_pid" 2>/dev/null || true; fi
  if [ -n "$api_pid" ]; then kill "$api_pid" 2>/dev/null || true; fi
  wait "$mcp_pid" 2>/dev/null || true
  wait "$api_pid" 2>/dev/null || true
  if [ "$status" -ne 0 ]; then
    tail -40 "$tmp/api.log" >&2 || true
    tail -40 "$tmp/mcp.log" >&2 || true
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT

workspace="$tmp/workspace"
log_root="$tmp/logs"
mkdir -p "$workspace"
pi="$tmp/pi"
printf '#!/bin/sh\nexit 0\n' > "$pi"
chmod 755 "$pi"

wait_for_http() {
  local url="$1"
  for _ in $(seq 1 100); do
    if curl -fsS "$url" >/dev/null 2>&1; then return 0; fi
    sleep 0.1
  done
  echo "timed out waiting for $url" >&2
  return 1
}

cabal build -v0 inner-loop-server
server_bin="$(cabal list-bin inner-loop-server)"

INNER_LOOP_WORKSPACE="$workspace" \
INNER_LOOP_PI_PATH="$pi" \
INNER_LOOP_LOG_ROOT="$log_root" \
INNER_LOOP_PORT="$api_port" \
"$server_bin" >"$tmp/api.log" 2>&1 &
api_pid=$!
wait_for_http "http://127.0.0.1:$api_port/healthz"

(cd mcp-adapter && exec env \
  INNER_LOOP_API_URL="http://127.0.0.1:$api_port" \
  INNER_LOOP_MCP_PORT="$mcp_port" \
  node dist/src/main.js >"$tmp/mcp.log" 2>&1) &
mcp_pid=$!
wait_for_http "http://127.0.0.1:$mcp_port/healthz"

(cd mcp-adapter && node test/e2e-client.mjs "http://127.0.0.1:$mcp_port/mcp")
