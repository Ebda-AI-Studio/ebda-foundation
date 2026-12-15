#!/usr/bin/env bash
# Shared harness for the canon-guard tests: an isolated copy of the guard + lib + a notify.sh stub that records every call.
# usage: . lib-canon-guards.sh <script-name>   sets T (temp root), OPS (copy), HOME (fake), NOTIFY_LOG, pass/fail helpers
OPS_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
OPS="$T/ops"; mkdir -p "$OPS"; cp -R "$OPS_SRC/lib" "$OPS/lib"; cp "$OPS_SRC/$1" "$OPS/$1"
export NOTIFY_LOG="$T/notify.log"; : > "$NOTIFY_LOG"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$(printf "%%s " "$@" | tr "\\n" " ")" >> "$NOTIFY_LOG"\n[ -z "${NOTIFY_FAIL:-}" ]\n' > "$OPS/notify.sh"; chmod +x "$OPS/notify.sh"
export HOME="$T/home"; mkdir -p "$HOME/.claude"
export OS_STATE_DIR="$T/state" OS_PROJECTS_DIR="$T/projects"; mkdir -p "$OS_PROJECTS_DIR"
unset NOTIFY_FAIL ALWAYS_LOADED_EXTRA ALWAYS_LOADED_MEMORY_FILE KEY_AGE_NOW KEY_AGE_WRANGLER_DIRS ADMIN_BYPASS_REPOS
pass=0; fail=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1 - got '$2' want '$3'"; fail=$((fail+1)); fi; }
notifies() { grep -c . "$NOTIFY_LOG" | tr -d ' '; }
finish() { echo; echo "passed=$pass failed=$fail"; [ "$fail" = 0 ]; }
