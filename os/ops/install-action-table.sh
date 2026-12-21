#!/usr/bin/env bash
# install-action-table.sh: installs the action-table hook, its second look, its config and the always-loaded-cap check TOGETHER (an older config next to a newer hook
# switches fixes off without a word). For Ahmad only: it needs a real terminal, so a tool call cannot run it.
#   bash os/ops/install-action-table.sh              install (keeps a backup)
#   bash os/ops/install-action-table.sh --rollback   put the newest backup back
# INSTALL_ACTION_TABLE_HOME=<dir> targets another home (tests); only then is no terminal needed.
set -euo pipefail
OPS="$(cd "$(dirname "$0")" && pwd)"
DEST="${INSTALL_ACTION_TABLE_HOME:-$HOME}"
if [ "$DEST" -ef "$HOME" ] && ! { [ -t 0 ] && [ -t 1 ]; }; then
  echo "install-action-table: run this in your own terminal" >&2
  exit 1
fi
C="$DEST/.claude"
BK="$C/backups/action-table"
# the hook goes last: the files it reads are in place before it changes
FILES=("ops/hooks/action_table_second_look.py:scripts/hooks/action_table_second_look.py" "config/action-table.json:config/action-table.json"
  "ops/always-loaded-cap.sh:scripts/always-loaded-cap.sh" "ops/hooks/action-table.sh:scripts/hooks/action-table.sh")

put() { # <from> <to>: replace in one step, so a hook call never sees half a file
  mkdir -p "$(dirname "$2")"
  cp "$1" "$2.new.$$"
  chmod 755 "$2.new.$$"
  mv -f "$2.new.$$" "$2"
}

restore() { # <backup dir>
  local f to
  for f in "${FILES[@]}"; do
    to="${f##*:}"
    if [ -f "$1/$to" ]; then put "$1/$to" "$C/$to"; fi
  done
  # a file that did not exist before goes last, after the old hook is back
  for f in "${FILES[@]}"; do
    to="${f##*:}"
    if [ ! -f "$1/$to" ]; then rm -f "$C/$to"; fi
  done
}

check() { # the installed hook must allow a plain read and deny a refund
  local rc=0
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | HOME="$DEST" ACTION_TABLE_QUEUE=/dev/null bash "$C/scripts/hooks/action-table.sh" > /dev/null 2>&1 || return 1
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"stripe refunds create --charge ch_1"}}' | HOME="$DEST" ACTION_TABLE_QUEUE=/dev/null bash "$C/scripts/hooks/action-table.sh" > /dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ]
}

if [ "${1:-}" = "--rollback" ]; then
  last="$(find "$BK" -mindepth 1 -maxdepth 1 -type d 2> /dev/null | sort | tail -1)"
  [ -n "$last" ] || { echo "install-action-table: no backup in $BK" >&2; exit 1; }
  restore "$last"
  echo "install-action-table: restored $last"
  exit 0
fi

NOW="$BK/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$NOW"
for f in "${FILES[@]}"; do
  to="${f##*:}"
  if [ -f "$C/$to" ]; then mkdir -p "$(dirname "$NOW/$to")"; cp -p "$C/$to" "$NOW/$to"; fi
done
for f in "${FILES[@]}"; do put "$OPS/../${f%%:*}" "$C/${f##*:}"; done
if ! check; then
  restore "$NOW"
  echo "install-action-table: the check failed, the old files are back" >&2
  exit 1
fi
echo "install-action-table: installed; undo with: bash $OPS/install-action-table.sh --rollback"
