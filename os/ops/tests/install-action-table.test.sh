#!/usr/bin/env bash
# install-action-table: prints the real install, fills a test folder, and never writes to the real Claude folder, by any path
set -uo pipefail
OPS="$(cd "$(dirname "$0")/.." && pwd -P)"
I="$OPS/install-action-table.sh"
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT
fail=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 - got '$2' want '$3'"; fail=1; fi; }
C="$T/real/.claude"; mkdir -p "$C/scripts/hooks" "$C/config"
echo old-hook > "$C/scripts/hooks/action-table.sh"; echo old-config > "$C/config/action-table.json"; echo old-cap > "$C/scripts/always-loaded-cap.sh"; echo old-nv > "$C/scripts/hooks/block-no-verify.sh"
sum() { find "$T/real" -type f -exec cksum {} + | sort | cksum; }
before="$(sum)"
run() { HOME="$T/real" bash "$I" "$@" > "$T/out" 2>&1; echo $?; }

ok "no argument: prints, exit 0" "$(run)" 0
ok "no argument: wrote nothing" "$(sum)" "$before"
printed="$(tail -1 "$T/out")"
ok "refuses the home folder" "$(run --test-home "$T/real")" 1
if command -v script > /dev/null 2>&1; then
  if [ "$(uname -s)" = Darwin ]; then HOME="$T/real" script -q /dev/null bash "$I" --test-home "$T/real" > /dev/null 2>&1 < /dev/null
  else HOME="$T/real" script -qec "bash '$I' --test-home '$T/real'" /dev/null > /dev/null 2>&1 < /dev/null; fi
  ok "a faked terminal changes nothing" "$(sum)" "$before"
fi
userhome="$(python3 -I -c 'import os, pwd; print(os.path.realpath(pwd.getpwuid(os.getuid()).pw_dir))')"
ok "refuses the real home even when HOME lies" "$(run --test-home "$userhome")" 1
ln -s "$T/real" "$T/link"; ok "refuses a link to the home folder" "$(run --test-home "$T/link")" 1
ok "refuses a path with .." "$(run --test-home "$T/link/../real")" 1
mkdir "$T/a"; ln -s "$C" "$T/a/.claude"; ok "refuses a linked .claude" "$(run --test-home "$T/a")" 1
mkdir -p "$T/b/.claude/scripts"; ln -s "$C/scripts/hooks" "$T/b/.claude/scripts/hooks"; ok "refuses a linked hooks folder" "$(run --test-home "$T/b")" 1
mkdir -p "$T/c/.claude/scripts/hooks"; ln -s "$C/scripts/hooks/action-table.sh" "$T/c/.claude/scripts/hooks/action-table.sh"; ok "refuses a linked file" "$(run --test-home "$T/c")" 1
mkdir -p "$C/x"; ok "refuses a folder inside the Claude folder" "$(run --test-home "$C/x")" 1; rmdir "$C/x"
mkdir -p "$T/d/.claude/scripts/hooks"; ln "$C/scripts/hooks/action-table.sh" "$T/d/.claude/scripts/hooks/action-table.sh"; ok "a hard link: fills the test folder" "$(run --test-home "$T/d")" 0
ok "after all of that the home folder is unchanged" "$(sum)" "$before"

mkdir "$T/h"; ok "fills a test folder" "$(run --test-home "$T/h")" 0
same() { for p in ops/hooks/action-table.sh:scripts/hooks/action-table.sh ops/hooks/action_table_second_look.py:scripts/hooks/action_table_second_look.py \
  config/action-table.json:config/action-table.json ops/always-loaded-cap.sh:scripts/always-loaded-cap.sh ops/hooks/block-no-verify.sh:scripts/hooks/block-no-verify.sh; do cmp -s "$OPS/../${p%%:*}" "$1/.claude/${p##*:}" || return 1; done; }
ok "all files, same bytes" "$(same "$T/h"; echo $?)" 0
rc() { printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$1" | HOME="$T/h" ACTION_TABLE_QUEUE=/dev/null bash "$T/h/.claude/scripts/hooks/action-table.sh" > /dev/null 2>&1; echo $?; }
ok "the filled copy allows a read" "$(rc ls)" 0
ok "and denies a refund" "$(rc 'stripe refunds create --charge ch_1')" 2
# the printed line itself, run against the stand-in home
HOME="$T/real" bash -c "$printed" > /dev/null 2>&1
ok "the printed line installs all files" "$(same "$T/real"; echo $?)" 0
ok "and keeps the old hook" "$(cat "$C"/backups/action-table-*/action-table.sh)" old-hook
exit "$fail"
