#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

config="${1:-specs/TaskStateMachine.cfg}"
metadir="${TMPDIR:-/tmp}/inner-loop-tlc"

rm -rf "$metadir"
exec tlc \
  -config "$config" \
  -metadir "$metadir" \
  -cleanup \
  -workers 1 \
  specs/TaskStateMachine.tla
