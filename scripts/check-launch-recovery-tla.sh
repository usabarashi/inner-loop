#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

metadir="$(mktemp -d "${TMPDIR:-/tmp}/inner-loop-launch-recovery-tlc.XXXXXXXX")"
trap 'rm -rf "$metadir"' EXIT

tlc \
  -config specs/LaunchRecovery.cfg \
  -metadir "$metadir" \
  -cleanup \
  -workers 1 \
  specs/LaunchRecovery.tla
