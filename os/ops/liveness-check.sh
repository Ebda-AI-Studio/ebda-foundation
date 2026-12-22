#!/usr/bin/env bash
# liveness-check.sh (AHMAD-RETRO-1222 #6 + #8): who went silent, which lane is idle.
#   liveness-check.sh [--session df18deab] [--silent-min 15] [--idle-min 10] [--roles builder,browser-verifier,evidence-verifier,reviewer]
# Reads <session>-<role>.heartbeat files (written by heartbeat.sh; the file mtime is the signal).
#   SILENT  a heartbeat older than --silent-min whose note is not "done": the agent likely died or hit its context limit.
#           Action: read its handoff/report file, push what it left, spawn a SUCCESSOR with that file as the brief.
#   IDLE    a required role FAMILY (builder / browser-verifier / evidence-verifier / reviewer) with no heartbeat fresher than
#           --idle-min (or none at all): spawn one now.
# Heartbeats older than --max-age-h (default 12 h) are ignored (last session's leftovers); "done" ones do not count as live.
# Prints one line per alarm and "liveness: ok" when clean. Exit 1 on any alarm. It only reports; it spawns nothing.
# Env: HEARTBEAT_DIR, LIVENESS_NOW (epoch, tests), LIVENESS_ROLES. Works on macOS bash 3.2 (no associative arrays).
set -u
dir="${HEARTBEAT_DIR:-$HOME/.claude/handoff}"
sess=""; silent=15; idle=10; maxh=12
roles="${LIVENESS_ROLES:-builder,browser-verifier,evidence-verifier,reviewer}"
while [ $# -gt 0 ]; do
  case "$1" in
    --session) sess="$2"; shift 2 ;; --silent-min) silent="$2"; shift 2 ;; --idle-min) idle="$2"; shift 2 ;;
    --roles) roles="$2"; shift 2 ;; --max-age-h) maxh="$2"; shift 2 ;; *) echo "unknown arg $1" >&2; exit 2 ;;
  esac
done
now="${LIVENESS_NOW:-$(date +%s)}"
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }   # GNU first: on Linux `stat -f` is another command
family() {
  case "$1" in
    *browser*) echo browser-verifier ;; *evidence*|*verif*) echo evidence-verifier ;;
    *review*) echo reviewer ;; *build*) echo builder ;; *) echo "$1" ;;
  esac
}
alarms=0
live=""   # lines: "<age-min> <family>" for every non-done, non-stale heartbeat
shopt -s nullglob
for f in "$dir"/${sess:+$sess-}*.heartbeat; do
  base="$(basename "$f" .heartbeat)"
  if [ -n "$sess" ]; then role="${base#"$sess"-}"; else role="${base#*-}"; fi
  mt="$(mtime "$f")" || continue
  age=$(( (now - mt) / 60 ))
  [ "$age" -le $((maxh * 60)) ] || continue
  note="$(cut -d' ' -f3- "$f" 2>/dev/null | head -c 80)"
  case "$note" in done*|DONE*) continue ;; esac
  if [ "$age" -gt "$silent" ]; then
    echo "SILENT $base: no heartbeat for ${age} min (last: ${note:-?}) -> read its report, push its work, spawn a successor"
    alarms=$((alarms + 1))
  fi
  live="$live$age $(family "$role")
"
done
nfam=0
IFS=',' read -r -a want <<< "$roles"
for fam in "${want[@]}"; do
  a="$(printf '%s' "$live" | awk -v f="$fam" '$2==f && (m==""||$1<m){m=$1} END{print m}')"
  if [ -z "$a" ]; then echo "IDLE $fam: no live agent (no heartbeat) -> spawn one"; alarms=$((alarms + 1))
  elif [ "$a" -gt "$idle" ]; then echo "IDLE $fam: newest heartbeat ${a} min old (> ${idle}) -> spawn one"; alarms=$((alarms + 1))
  else nfam=$((nfam + 1)); fi
done
[ "$alarms" -eq 0 ] && { echo "liveness: ok ($nfam role families live)"; exit 0; }
exit 1
