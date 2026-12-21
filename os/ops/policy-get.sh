#!/usr/bin/env bash
# policy-get.sh (AHMAD-RETRO-1222 #7): read the machine-readable POLICY block that lives INSIDE the one rule source,
# ~/.claude/CLAUDE.md (ONE-WAY-ALL-AGENTS-1222: one source, rendered byte-for-byte to AGENTS.md; no parallel policy file).
#   policy-get.sh <key> [default]     print the value; with no default, exit 1 if the key is missing
#   policy-get.sh --list              print every key=value
#   policy-get.sh --ask <class>       print "ask" (needs Ahmad) or "default" (take the recommended default and record it)
# Block format (between the two marker comments in CLAUDE.md), one `key=value` per line, `#` starts a comment:
#   <!-- POLICY:BEGIN -->
#   ask.money=ahmad
#   pr.softcap=25   # GROUPS-1222
#   <!-- POLICY:END -->
# `--ask` is fail-safe: a class not listed as ask.<class>=default asks. Ahmad changes the block (it is his rule source);
# agents never edit it themselves. Env POLICY_SRC overrides the file (tests).
set -u
SRC="${POLICY_SRC:-$HOME/.claude/CLAUDE.md}"
block() {
  [ -r "$SRC" ] || return 1
  awk '/<!-- POLICY:BEGIN/{b=1;next} /<!-- POLICY:END/{b=0} b' "$SRC" \
    | sed 's/[[:space:]]*#.*$//; s/^[[:space:]]*//; s/[[:space:]]*$//' | grep -E '^[A-Za-z0-9_.-]+='
}
case "${1:-}" in
  --list) block; exit $? ;;
  --ask)
    cls="${2:-}"; [ -n "$cls" ] || { echo "usage: policy-get.sh --ask <class>" >&2; exit 2; }
    v="$(block | awk -F= -v k="ask.$cls" '$1==k{print $2; exit}')"
    [ "$v" = "default" ] && echo default || echo ask
    ;;
  ''|-h|--help) sed -n 2,16p "$0"; exit 0 ;;
  *)
    key="$1"
    v="$(block | awk -F= -v k="$key" '$1==k{sub(/^[^=]*=/,""); print; f=1; exit} END{exit !f}')" && { echo "$v"; exit 0; }
    [ $# -ge 2 ] && { echo "$2"; exit 0; }
    echo "policy-get: key '$key' not in the POLICY block of $SRC" >&2; exit 1
    ;;
esac
