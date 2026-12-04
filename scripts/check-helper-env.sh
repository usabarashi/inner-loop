#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
helper="$(cd backend && cabal list-bin inner-loop-container-helper)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/inner-loop-helper-env.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT

base=(
  "INNER_LOOP_HELPER_SOCKET=$tmp/helper.sock"
  INNER_LOOP_HELPER_UID=0
  INNER_LOOP_HELPER_GID=0
  INNER_LOOP_HELPER_WORKSPACE_ROOT=/var/lib/inner-loop/workspace
  INNER_LOOP_HELPER_ROOTFS=/nix/store/rootfs
  INNER_LOOP_HELPER_PI=/sw/bin/fake-pi
  INNER_LOOP_HELPER_MODEL=test/model
  INNER_LOOP_HELPER_STORE=/nix/store
  INNER_LOOP_HELPER_TIMEOUT_SECONDS=1
)

cd "$tmp"

for name in SOCKET WORKSPACE_ROOT ROOTFS PI STORE; do
  status=0
  timeout -k 1s 5s env "${base[@]}" "INNER_LOOP_HELPER_${name}=./relative" "$helper" 2>"$tmp/err" || status=$?
  if [ "$status" -ne 1 ]; then
    echo "helper failed with status $status for relative $name" >&2
    exit 1
  fi
  grep -F "INNER_LOOP_HELPER_${name}: path must be absolute" "$tmp/err" >/dev/null
done

status=0
timeout -k 1s 5s env "${base[@]}" INNER_LOOP_HELPER_MODEL= "$helper" 2>"$tmp/err" || status=$?
[ "$status" -eq 1 ]
grep -F "INNER_LOOP_HELPER_MODEL: model must not be empty" "$tmp/err" >/dev/null

status=0
timeout -k 1s 5s env "${base[@]}" INNER_LOOP_HELPER_SOCKET=/var/lib/../helper.sock "$helper" 2>"$tmp/err" || status=$?
[ "$status" -eq 1 ]
grep -F "INNER_LOOP_HELPER_SOCKET: path must not contain .." "$tmp/err" >/dev/null

echo "helper path validation passed"
