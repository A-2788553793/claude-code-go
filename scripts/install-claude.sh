#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# Installs official execution engine in project-local tools; no global configuration edited.
npm install --prefix "$ROOT/.runtime/claude" --save-exact @anthropic-ai/claude-code@2.1.337
printf 'Claude executable: %s\n' "$ROOT/.runtime/claude/node_modules/.bin/claude"
"$ROOT/.runtime/claude/node_modules/.bin/claude" --version
