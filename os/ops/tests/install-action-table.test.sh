#!/usr/bin/env bash
# install-action-table: all four files together, a backup, a rollback, never from a tool call
set -uo pipefail
OPS="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 - got '$2' want '$3'"; fail=1; fi; }
C="$T/h/.claude"; mkdir -p "$C/scripts/hooks" "$C/config" "$T/real"
echo old-hook > "$C/scripts/hooks/action-table.sh"; echo old-config > "$C/config/action-table.json"
run() { INSTALL_ACTION_TABLE_HOME="$T/h" bash "$OPS/install-action-table.sh" "$@" > /dev/null 2>&1; echo $?; }
ok "no terminal on the real home: refused" "$(HOME="$T/real" bash "$OPS/install-action-table.sh" < /dev/null > /dev/null 2>&1; echo $?)" 1
ok "and nothing was written" "$(find "$T/real" -type f | wc -l | tr -d ' ')" 0
ok "installs" "$(run)" 0
for p in ops/hooks/action-table.sh:scripts/hooks/action-table.sh ops/hooks/action_table_second_look.py:scripts/hooks/action_table_second_look.py \
  config/action-table.json:config/action-table.json ops/always-loaded-cap.sh:scripts/always-loaded-cap.sh; do
  ok "same bytes: ${p##*:}" "$(cmp -s "$OPS/../${p%%:*}" "$C/${p##*:}"; echo $?)" 0
done
ok "rollback" "$(run --rollback)" 0
ok "the old hook is back" "$(cat "$C/scripts/hooks/action-table.sh")" old-hook
ok "the old config is back" "$(cat "$C/config/action-table.json")" old-config
ok "the file that did not exist before is gone" "$([ -e "$C/scripts/hooks/action_table_second_look.py" ]; echo $?)" 1
exit "$fail"
