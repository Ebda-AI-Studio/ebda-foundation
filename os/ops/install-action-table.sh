#!/usr/bin/env bash
# install-action-table.sh: the files of the action table belong together (an older config next to a newer hook switches fixes off without a word).
#   bash os/ops/install-action-table.sh                    prints the exact commands for the real install; writes nothing. Ahmad runs them himself
#   bash os/ops/install-action-table.sh --test-home <dir>  fills a test folder
# It never writes to the real ~/.claude, whoever runs it: a script cannot prove that a person is at the terminal, so it does not try.
set -euo pipefail
OPS="$(cd "$(dirname "$0")" && pwd -P)"
OS="$(dirname "$OPS")"
# order: the hook goes last, so the files it reads are in place before it changes
FILES=("ops/hooks/action_table_second_look.py:scripts/hooks/action_table_second_look.py" "config/action-table.json:config/action-table.json"
  "ops/always-loaded-cap.sh:scripts/always-loaded-cap.sh" "ops/hooks/block-no-verify.sh:scripts/hooks/block-no-verify.sh" "ops/hooks/action-table.sh:scripts/hooks/action-table.sh")

if [ "$#" = 0 ]; then
  echo "# keep a copy of the old files, then install (hook last):"
  # shellcheck disable=SC2016 # the printed text is meant to be expanded by the shell that runs it
  printf 'B="$HOME/.claude/backups/action-table-$(date +%%s)"; mkdir -p "$B" && cp "$HOME/.claude/scripts/hooks/action-table.sh" "$HOME/.claude/config/action-table.json" "$HOME/.claude/scripts/always-loaded-cap.sh" "$HOME/.claude/scripts/hooks/block-no-verify.sh" "$B/"'
  # shellcheck disable=SC2016
  for f in "${FILES[@]}"; do printf ' && cp "%s" "$HOME/.claude/%s"' "$OS/${f%%:*}" "${f##*:}"; done
  printf '\n'
  exit 0
fi
[ "$#" = 2 ] && [ "$1" = "--test-home" ] || { echo "usage: install-action-table.sh [--test-home <dir>]" >&2; exit 2; }

no() { echo "install-action-table: refused: $1" >&2; exit 1; }
D="$2"
[ -d "$D" ] || no "the test folder does not exist"
[ "$(cd "$D" && pwd -P)" = "$D" ] || no "the test folder path must be absolute, without links or .."
# the real home from the user database, not only from \$HOME, which the caller can set
real="$(python3 -I -c 'import os, pwd; print(os.path.realpath(pwd.getpwuid(os.getuid()).pw_dir))')"
[ -n "$real" ] || no "cannot find the real home folder"
for h in "$real" "$(cd "$HOME" && pwd -P)"; do
  if [ "$D" -ef "$h" ]; then no "this is the real home folder"; fi
  case "$D/" in "$h/.claude/"*) no "inside the real Claude folder" ;; esac
  if [ -e "$D/.claude" ] && [ "$D/.claude" -ef "$h/.claude" ]; then no "this leads to the real Claude folder"; fi
done
for p in .claude .claude/scripts .claude/scripts/hooks .claude/config; do
  if [ -L "$D/$p" ]; then no "$p is a link"; fi
  mkdir -p "$D/$p"
done
for f in "${FILES[@]}"; do
  to="$D/.claude/${f##*:}"
  if [ -L "$to" ]; then no "${f##*:} is a link"; fi
  # a hard link to a real file would be written through: replace the name, never the contents
  rm -f "$to"
  cp "$OS/${f%%:*}" "$to"
done
echo "install-action-table: filled $D"
