#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

tmp="${TMPDIR:-/tmp}/inner-loop-tla-traces"
rm -rf "$tmp"
mkdir -p "$tmp"

tlc \
  -config specs/TaskStateMachine.small.cfg \
  -metadir "$tmp/metadir" \
  -cleanup \
  -workers 1 \
  -dump dot,actionlabels "$tmp/graph.dot" \
  specs/TaskStateMachine.tla

node scripts/tla-dot-traces.js "$tmp/graph.dot" > "$tmp/traces.jsonl"
cabal run -v0 trace-replay -- "$tmp/traces.jsonl"
