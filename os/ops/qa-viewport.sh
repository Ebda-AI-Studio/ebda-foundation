#!/usr/bin/env bash
# qa-viewport.sh - the installed entry for the phone-width check (PHONE-WIDTH-TOOL-1216). Installed copy: ~/.claude/scripts/qa-viewport.sh
# next to qa-viewport.mjs. Literal arguments only; every refusal (host allow-list, out dir, state dir) is in qa-viewport.mjs.
#
#   qa-viewport.sh --url https://<store>.myebda.com/ --out <scratchpad dir> [--width 390] [--lang ar|en] [--state ~/.claude/qa-state/x.json]
#
# Read-only: it navigates and measures, never clicks or submits. See qa-viewport.mjs for the full contract and exit codes.
set -euo pipefail
SRC="${BASH_SOURCE[0]}"
while [ -L "$SRC" ]; do
  DIR="$(cd "$(dirname "$SRC")" && pwd)"
  SRC="$(readlink "$SRC")"
  case "$SRC" in /*) ;; *) SRC="$DIR/$SRC" ;; esac
done
HERE="$(cd "$(dirname "$SRC")" && pwd)"
command -v node >/dev/null 2>&1 || { echo "qa-viewport: node is not installed" >&2; exit 3; }
exec node "$HERE/qa-viewport.mjs" "$@"
