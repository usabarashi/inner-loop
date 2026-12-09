#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p dist
elm make src/Main.elm --output=dist/main.js
