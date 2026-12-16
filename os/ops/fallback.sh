#!/usr/bin/env bash
# Ebda AI OS - fallback.sh: the Telegram switch for when Claude usage ends (Ruling OS-FALLBACK-1, Ahmad 2026-12-01).
#
#   fallback.sh on [--hands] [--force]   (--force: also take over a controller lease renewed in the last 20 min) hand the repos to the no-AI drain loops (and, with --hands, arm the API-key hands runner)
#   fallback.sh on --dry-run   (same as: status --would-merge) change nothing: per repo, could the loop start, which PRs would merge, which wait and why
#   fallback.sh off            stop what `on` started (stop files + the literal pids this script recorded) and disarm the hands
#   fallback.sh status         loops, controller leases, last merge, hands mode, and in plain words how many PRs are ready, wait for a review, are red or in conflict
#   fallback.sh poll [--once]  read Ahmad's Telegram texts from the brain inbox (brain-inbox.sh list), act on /fallback commands, reply, then ack
#
# Who may send: the brain (os/cloud/brain/src/tg-inbox.ts) stores a message only when BOTH its chat id and its sender id are Ahmad's; an inbox item carries
# no sender id, so this side cannot re-check it. It adds what it can: an exact command grammar (anything else is data and is left unread for the
# controller), no attachments, and a freshness limit (FALLBACK_MAX_AGE_MIN, default 15) so an old unread `/fallback on` can never fire later.
#
# on (per repo from os/config/fallback.repos.json): the repo's OWN gate must exist (else refused, never drain.sh's default gate); a live controller lease
#   is read from the brain (GET /hands/leases), released as its holder, re-read, and only a confirmed-free repo is started (unreadable or still held =
#   not started, said so). Then <name>.stop is removed, <name>.enabled touched, and drain.sh started with --gate <that gate> --hold-risky --reviewed-only (no --freeze).
#   REVIEWED ONLY (Ruling FALLBACK-REVIEWED-1): no session is there to look, so EVERY PR needs controller/review = success on its exact head (drain.sh). The
#   marker drain/<name>.reviewed-only makes any drain of that repo obey it, whoever started it.
#   KEPT ALIVE: the poll (launchd, every minute) starts a loop again that died (restart of the Mac, crash), at most 5 times an hour, never against a lease.
#   The pid goes to $OS_STATE_DIR/fallback/<name>.pid. The global ~/.claude/handoff/drain.stop is never touched (status reports it).
# off: <name>.stop written and <name>.enabled removed first (the loop exits at its next check), then, only if the recorded pid is alive AND its command
#   line is drain.sh --name <name>, that ONE pid gets TERM. Never a pattern kill. A gate child still running is reported, not killed: it reads the stop file once
#   more right before its merge step (lib/reviewed-merge.sh) and merges NOTHING after `off`. Only a merge command that was already sent can still finish.
#   `off` is obeyed however old the message is; an `on` sent before the newest handled `off` is never run (watermark $FB/off-at).
# No AI review and no stamping happens here: the drain merges only what was reviewed before and what the gate accepts (green + required approvals).
# Seams for tests: FALLBACK_REPOS_FILE FALLBACK_DRAIN FALLBACK_LEASE_CMD FALLBACK_LEASES_CMD FALLBACK_INBOX_CMD FALLBACK_SEND_CMD FALLBACK_LAST_MERGE_CMD
#   FALLBACK_KEYCHAIN_CHECK_CMD FALLBACK_ALIVE_WAIT FALLBACK_HALT_CMD FALLBACK_HANDS_TTL_MIN FALLBACK_NO_GRACE=1 FALLBACK_DRAIN_ONCE FALLBACK_NOW_MS.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/os-config.sh
. "$HERE/lib/os-config.sh" 2>/dev/null && os_config_load 2>/dev/null || true
# shellcheck source=lib/single-instance.sh
. "$HERE/lib/single-instance.sh" 2>/dev/null || true
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

STATE="${OS_STATE_DIR:-$HOME/.whisky-os-state}"
FB="$STATE/fallback"; DSD="$STATE/drain"; LOCKS="${OS_LOCK_DIR:-$STATE/locks}"
GLOBAL_STOP="${FALLBACK_GLOBAL_STOP:-$HOME/.claude/handoff/drain.stop}"
PROJECTS="${OS_PROJECTS_DIR:?os_config_load did not set OS_PROJECTS_DIR}"
REPOS_FILE="${FALLBACK_REPOS_FILE:-$HERE/../config/fallback.repos.json}"
DRAIN="${FALLBACK_DRAIN:-$HERE/drain.sh}"
LEASE_CMD="${FALLBACK_LEASE_CMD:-$HERE/controller-lease.sh}"
SEND_CMD="${FALLBACK_SEND_CMD:-$HERE/brain-send.sh}"
INBOX_CMD="${FALLBACK_INBOX_CMD:-$HERE/brain-inbox.sh}"
MAX_AGE_MIN="${FALLBACK_MAX_AGE_MIN:-15}"
mkdir -p "$FB" "$DSD" 2>/dev/null || true

# Values the Mac runner config may keep in the services env: read by name, never sourced.
svc_get() { # <KEY> -> value from env, else $OS_SERVICES_ENV (last assignment, quotes stripped)
  local k="$1" v="${!1:-}"
  if [ -z "$v" ] && [ -f "${OS_SERVICES_ENV:-}" ]; then v="$(grep -E "^${k}=" "$OS_SERVICES_ENV" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '"'"'")"; fi
  printf '%s' "$v"
}
is_num() { case "${1:-}" in ''|*[!0-9.]*|.|*.*.*) return 1 ;; esac; awk -v n="$1" 'BEGIN{exit !(n>0)}'; }

# repos as TSV: name<TAB>repo<TAB>dir(abs)<TAB>gate(abs)<TAB>requiredJson-or-empty
repo_rows() {
  python3 -I -c '
import json,sys,os
root=sys.argv[2]
for r in json.load(open(sys.argv[1]))["repos"]:
    d=os.path.join(root,r["dir"]); g=r["gate"] if r["gate"].startswith("/") else os.path.join(d,r["gate"])
    print("\t".join([r["name"],r["repo"],d,g,json.dumps(r["requiredJson"]) if r.get("requiredJson") else ""]))' "$REPOS_FILE" "$PROJECTS"
}

pid_is_drain() { # <pid> <name> : the literal pid is alive and its command line is drain.sh ... --name <name>
  local pid="$1" name="$2" cmd
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$pid" 2>/dev/null || return 1
  cmd="$(ps -o command= -p "$pid" 2>/dev/null) "
  case "$cmd" in *drain.sh*"--name $name "*) return 0 ;; esac
  return 1
}
# <pid> <name> <tenths> : the drain shows up in ANY sample of the next <tenths>/10 s (a single `ps` can catch the child between fork and exec, or inside the exec
# itself, with an empty command line); a pid that no longer exists can never come back, so that ends the wait at once as "no".
pid_alive_as_drain() {
  local pid="$1" name="$2" n="${3:-20}" i=0
  while :; do
    pid_is_drain "$pid" "$name" && return 0
    kill -0 "$pid" 2>/dev/null || return 1
    [ "$i" -ge "$n" ] && return 1
    sleep 0.1; i=$((i+1))
  done
}
our_pid() { head -1 "$FB/$1.pid" 2>/dev/null; }
lock_pid() { head -1 "$LOCKS/drain-$1/pid" 2>/dev/null; }

# ---- controller leases ----
# The Mac's brain bearer lives in the Keychain (service ebda-os-brain-HANDS_MAC_TOKEN, override HANDS_MAC_TOKEN_KEYCHAIN_SERVICE); the services env never had it
# (2026-12-01: /hands/leases answered 401 to an empty bearer). Read only into a variable, passed to curl on stdin, never printed.
mac_token_from_keychain() {
  # shellcheck source=lib/keychain.sh
  . "$HERE/lib/keychain.sh" 2>/dev/null || return 0
  keychain_get "${HANDS_MAC_TOKEN_KEYCHAIN_SERVICE:-ebda-os-brain-HANDS_MAC_TOKEN}" 2>/dev/null | head -1
}
# lease_holder <owner/name> -> prints "free" | "held <holder>" | "unknown"
lease_holder() {
  local repo="$1" out
  if [ -n "${FALLBACK_LEASES_CMD:-}" ]; then out="$($FALLBACK_LEASES_CMD 2>/dev/null)" || { echo unknown; return; }
  else
    local url tok; url="$(svc_get BRAIN_URL)"; [ -n "$url" ] || url="$(svc_get OS_BRAIN_URL)"; tok="$(svc_get HANDS_MAC_TOKEN)"; [ -n "$tok" ] || tok="$(mac_token_from_keychain)"
    { [ -n "$url" ] && [ -n "$tok" ]; } || { echo unknown; return; }
    out="$(printf 'header = "Authorization: Bearer %s"\n' "$tok" | curl -sS -m 15 -K - "${url%/}/hands/leases" 2>/dev/null)" || { echo unknown; return; }
  fi
  python3 -I -c '
import json,sys
try: d=json.loads(sys.stdin.read())
except Exception: print("unknown"); sys.exit()
if not isinstance(d,dict) or not isinstance(d.get("leases"),list): print("unknown"); sys.exit()
repo=sys.argv[1].lower()
for l in d["leases"]:
    if str(l.get("repo","")).lower()==repo: print("held "+str(l.get("holder",""))+" "+str(l.get("claimedAt","?"))); sys.exit()
print("free")' "$repo" <<<"$out"
}
# free_repo <owner/name> [force] -> 0 when the repo has no live lease (a stale holder's lease is released first), else 1 with the reason on stdout.
# A lease claimed/renewed within FALLBACK_LEASE_FRESH_MIN (default 20) belongs to a controller that is probably still running: both would drive the
# same queue, so it is refused unless force (`/fallback on --force`). A claim time the brain does not report counts as fresh (fail closed).
# Every release is recorded in $FREED (a line naming the holder) for the reply.
free_repo() {
  local repo="$1" force="${2:-0}" st rest holder claimed age fresh="${FALLBACK_LEASE_FRESH_MIN:-20}"
  st="$(lease_holder "$repo")"
  case "$st" in
    free) return 0 ;;
    unknown)
      # a lease that cannot be read (brain unreachable, token missing/wrong) is not proof that nobody holds it: refused, and said how to go on anyway.
      # `--force` is Ahmad's explicit word that no controller session is running, so then the repo is taken without the read.
      if [ "$force" = 1 ]; then echo "$repo: lease state unreadable (brain/token); taken over because you sent --force: make sure no controller session is driving this repo" >> "$FREED"; return 0; fi
      echo "lease state unreadable (brain/token): not started; send '/fallback on --force' to take it over anyway"; return 1 ;;
    held\ *) rest="${st#held }"; holder="${rest% *}"; claimed="${rest##* }"
      if [ "$force" != 1 ]; then
        age=-1; case "$claimed" in ''|*[!0-9]*) ;; *) age=$(( ($(date +%s) * 1000 - claimed) / 60000 )) ;; esac
        if [ "$age" -lt 0 ] || [ "$age" -lt "$fresh" ]; then
          echo "live controller lease held by $holder ($([ "$age" -ge 0 ] && echo "renewed ${age} min ago" || echo "renewal time unknown")): not taken over; send '/fallback on --force' if that session is gone"; return 1
        fi
      fi
      OS_CONTROLLER_ID="$holder" "$LEASE_CMD" release "$repo" </dev/null >/dev/null 2>&1 || true
      st="$(lease_holder "$repo")"
      if [ "$st" = free ]; then echo "$repo: controller lease released (holder $holder): stop that session" >> "$FREED"; return 0; fi
      echo "lease still held (${st#held }): not started"; return 1 ;;
  esac
  return 1
}

# ---- hands (phase 2) ----
# The brain halts the hands by a Worker var (wrangler HANDS_HALT=1), and a deploy from main never switches them on. `/fallback on --hands` lifts it for the
# Mac's OWN claims through POST /hands/halt (the Mac bearer, from the Keychain; limited time, the brain re-halts by itself), `off` puts it back. A stored halt
# (cost stop) is not lifted. brain_hands_halt <true|false> prints a short result and returns 0 only when the brain answered ok.
brain_hands_halt() {
  local want="$1" out body ttl="${FALLBACK_HANDS_TTL_MIN:-360}"
  case "$want" in true) body='{"halt":true}' ;; *) body="{\"halt\":false,\"ttlMin\":$ttl}" ;; esac
  if [ -n "${FALLBACK_HALT_CMD:-}" ]; then out="$($FALLBACK_HALT_CMD "$want" 2>/dev/null)" || { echo "the brain did not answer"; return 1; }
  else
    local url tok; url="$(svc_get BRAIN_URL)"; [ -n "$url" ] || url="$(svc_get OS_BRAIN_URL)"; tok="$(svc_get HANDS_MAC_TOKEN)"; [ -n "$tok" ] || tok="$(mac_token_from_keychain)"
    { [ -n "$url" ] && [ -n "$tok" ]; } || { echo "no brain URL or Mac token on this Mac"; return 1; }
    out="$(printf 'header = "Authorization: Bearer %s"\n' "$tok" | curl -sS -m 15 -K - -X POST -H 'content-type: application/json' --data-binary "$body" "${url%/}/hands/halt" 2>/dev/null)" || { echo "the brain did not answer"; return 1; }
  fi
  python3 -I -c '
import json,os,sys
try: d=json.loads(sys.stdin.read())
except Exception: print("the brain answered something unreadable"); sys.exit(1)
if d.get("ok") is not True: print("the brain refused: "+str(d.get("error",d))[:120]); sys.exit(1)
h=d.get("halted")
u=d.get("until")
f=sys.argv[1]+"/hands.release-until"
if isinstance(u,(int,float)): open(f,"w").write(str(int(u)))   # the release expiry (epoch ms), shown by status and renewed by the poll
elif os.path.exists(f): os.remove(f)
print("still halted by the brain ("+str(h)+")" if h else "the brain is not halted for the Mac")' "$FB" <<<"$out"
}
# keepalive (poll, every cycle while mode=on and the hands are armed): renew the brain's release so it lapses only if this Mac or its poll dies. A renewal
# that fails is said ONCE (Telegram) with the time the halt returns; the next success clears it. `off` re-halts at once and never renews.
hands_keepalive() {
  [ "$(cat "$FB/mode" 2>/dev/null)" = on ] && [ -f "$FB/hands.armed" ] || return 0
  local r
  if r="$(brain_hands_halt false)" && [ "${r#still halted}" = "$r" ]; then rm -f "$FB/hands.keepalive-error"; return 0; fi
  [ -f "$FB/hands.keepalive-error" ] && return 0
  printf '%s\n' "$r" > "$FB/hands.keepalive-error"
  reply "fallback: hands keepalive FAILED ($r). The brain's release lapses at $(release_until_text); after that the hands stop even though fallback says on. /fallback off, then /fallback on --hands retries."
}
# the release expiry as text ("2026-12-02 03:10 UTC (in 347 min)"), or "unknown"
release_until_text() {
  local f="$FB/hands.release-until" u now; u="$(head -1 "$f" 2>/dev/null)"
  case "$u" in ''|*[!0-9]*) echo "unknown"; return ;; esac
  now="${FALLBACK_NOW_MS:-$(( $(date +%s) * 1000 ))}"
  printf '%s (in %s min)' "$(date -u -r $(( u / 1000 )) '+%Y-%m-%d %H:%M UTC' 2>/dev/null || date -u -d "@$(( u / 1000 ))" '+%Y-%m-%d %H:%M UTC' 2>/dev/null)" "$(( (u - now) / 60000 ))"
}
arm_hands() {
  local kc svc
  svc="${HANDS_API_KEYCHAIN_SERVICE:-$(svc_get HANDS_API_KEYCHAIN_SERVICE)}"; svc="${svc:-ebda-anthropic-api-key}"   # same service name as cloud/hands/providers/mac-local.sh (os_config_load sourced ~/.ebda-os.local.env)
  if [ -n "${FALLBACK_KEYCHAIN_CHECK_CMD:-}" ]; then $FALLBACK_KEYCHAIN_CHECK_CMD >/dev/null 2>&1; kc=$?; else security find-generic-password -s "$svc" >/dev/null 2>&1; kc=$?; fi
  if [ "$kc" != 0 ]; then echo "hands: NOT armed, no Keychain item $svc"; return; fi
  local run chk; run="$(hands_dir)/providers/mac-local.sh"
  if ! hands_knows "$run" --check; then echo "hands: NOT armed, hands runner not found (or too old) at $run"; return; fi
  if ! chk="$(bash "$run" --check </dev/null 2>&1)"; then printf 'hands: NOT armed, the runner is not ready:\n%s\n' "$(grep MISSING <<<"$chk" | head -10 | cut -c1-200 || true)"; return; fi
  touch "$FB/hands.armed"
  local hr
  if hr="$(brain_hands_halt false)" && [ "${hr#still halted}" = "$hr" ]; then hr="brain halt: lifted for the Mac's claims for ${FALLBACK_HANDS_TTL_MIN:-360} min (it lapses by itself; /fallback off puts it back now)"
  else hr="brain halt: NOT lifted ($hr): the brain will hand out no jobs, so the hands cannot run. Send /fallback on --hands again once that is fixed"; fi
  echo "hands: armed (API key, NO dollar cap, waste guards on: approved PRs only, max 2 attempts per head, stop on no progress, one job at a time, HANDS_MAY_MERGE=false). $hr; the poll renews it every minute while fallback is on (expires $(release_until_text) if the Mac dies)."
}
# The hands runner (os/cloud/hands) is not installed under ~/.claude/scripts: it runs from the foundation checkout this copy was installed from.
hands_dir() {
  local src; [ -n "${FALLBACK_HANDS_DIR:-}" ] && { printf '%s' "$FALLBACK_HANDS_DIR"; return; }
  src="$(head -1 "$HERE/.fallback-src" 2>/dev/null)"; src="${src:-$HERE/fallback.sh}"; printf '%s/cloud/hands' "${src%/ops/*}"
}
# An older runner does not know --check / --status and would start a real (paid) run: the file must name the option before it is called with it
hands_knows() { grep -q -- "$2" "$1" 2>/dev/null; }
pid_is_hands() { case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac; case "$(ps -o command= -p "$1" 2>/dev/null)" in *hands/providers/mac-local.sh*) return 0 ;; esac; return 1; }
# poll, while mode=on and the hands are armed: one claim run every 5 minutes at most, never two, never beside the opt-in launchd job. In its own session, like
# the drain loops (a run can take 90 min and must outlive this poll).
hands_run() {
  [ "$(cat "$FB/mode" 2>/dev/null)" = on ] && [ -f "$FB/hands.armed" ] || return 0
  local run last; run="$(hands_dir)/providers/mac-local.sh"
  pid_is_hands "$(head -1 "$FB/hands.pid" 2>/dev/null)" && return 0
  last="$(head -1 "$FB/hands.last" 2>/dev/null)"; [ $(( $(date +%s) - ${last:-0} )) -ge 300 ] || return 0
  hands_knows "$run" --check || { echo "fallback: hands runner not found at $run"; return 0; }
  launchctl list "$OS_LAUNCHD_PREFIX.hands-mac-local" >/dev/null 2>&1 && return 0
  date +%s > "$FB/hands.last"
  local det=(nohup); command -v perl >/dev/null 2>&1 && det=(perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' --)
  "${det[@]}" bash "$run" </dev/null >>"$FB/hands.log" 2>&1 & printf '%s\n' "$!" > "$FB/hands.pid"
}
# the hands' spend ledger (one number per job, one file per UTC day, written by cloud/hands lib/usage-guard.mjs SpendLedgerGuard): reported, never a cap
hands_spend_line() {
  local f="${HANDS_SPEND_LEDGER_DIR:-$FB/hands-spend}/$(date -u +%Y-%m-%d).usd"
  if [ ! -f "$f" ]; then echo "spend today (UTC): \$0.00 over 0 jobs"; return; fi
  awk 'NF{n++; s+=$1; l=$1} END{printf "spend today (UTC): $%.2f over %d job(s), last job $%.2f", s, n, l}' "$f"
}
disarm_hands() {
  [ -f "$FB/hands.armed" ] || return 0
  rm -f "$FB/hands.armed"
  local hr; if hr="$(brain_hands_halt true)"; then hr="brain halt: restored"; else hr="brain halt: NOT restored ($hr): the release lapses by itself within ${FALLBACK_HANDS_TTL_MIN:-360} min"; fi
  local hp; hp="$(head -1 "$FB/hands.pid" 2>/dev/null)"
  if pid_is_hands "$hp"; then kill "$hp" 2>/dev/null; hr+="; the running job (pid $hp) was told to stop: it takes no new job, the one it is working on may still finish"; fi
  rm -f "$FB/hands.pid" "$FB/hands.last"
  echo "hands: disarmed; $hr"
}

# ---- what can merge, in plain words ----
# pr_words <full 0|1>: one block per repo. The running loop's own report when it is fresh, else a read-only `drain.sh --report` (repos side by side).
pr_words() {
  local full="$1" d name repo dir gate req age pids="" p; d="$(mktemp -d)"
  while IFS=$'\t' read -r name repo dir gate req; do
    [ -n "$name" ] || continue
    if [ ! -d "$dir" ] || [ ! -f "$gate" ]; then echo "$name: its checkout or its gate is missing: nothing can merge" > "$d/$name"; continue; fi
    age=$(( $(date +%s) - $(stat -c %Y "$DSD/$name.report" 2>/dev/null || stat -f %m "$DSD/$name.report" 2>/dev/null || echo 0) ))
    if [ "$full" = 0 ] && [ "$age" -lt 1800 ] && pid_is_drain "$(our_pid "$name")" "$name"; then
      { python3 -I "$HERE/lib/drain_eligible.py" --mode summary --name "$name" < "$DSD/$name.report" 2>/dev/null && echo "  (checked $((age / 60)) min ago)"; } > "$d/$name"; continue
    fi
    ( [ -n "$req" ] && export DRAIN_REQUIRED_JSON="$req"
      export DRAIN_GH_TIMEOUT=20   # a reply is waiting (and the next command behind it): a slow GitHub is "not known", not a long silence
      bash "$DRAIN" --repo "$repo" --dir "$dir" --gate "$gate" --name "$name" --hold-risky --reviewed-only "$([ "$full" = 1 ] && echo --report-full || echo --report)" </dev/null > "$d/$name" 2>/dev/null ) &
    pids+=" $!"
  done < <(repo_rows)
  for p in $pids; do wait "$p"; done   # by pid: a bare wait would also wait for the drain loops
  while IFS=$'\t' read -r name _; do [ -s "$d/$name" ] && cat "$d/$name" || echo "$name: not known what can merge (the check gave no answer)"; done < <(repo_rows)
  rm -rf "$d"
}
cmd_would() {
  echo "DRY RUN: nothing is started, merged or changed."
  [ -f "$GLOBAL_STOP" ] && echo "global stop file present ($GLOBAL_STOP): 'on' would refuse without --force"
  local name repo dir gate req l
  while IFS=$'\t' read -r name repo dir gate req; do
    [ -n "$name" ] || continue
    l="$(lease_holder "$repo")"
    case "$l" in free) echo "$name: the loop could start" ;; unknown) echo "$name: lease unreadable: 'on' would refuse without --force" ;; *) echo "$name: lease $l: 'on' takes it over only when it is older than ${FALLBACK_LEASE_FRESH_MIN:-20} min, or with --force" ;; esac
  done < <(repo_rows)
  pr_words 1
}

# ---- on ----
# start_loop <name> <repo> <dir> <gate> <requiredJson>: starts one drain loop. Sets START_MSG; rc 0 only when the loop was seen alive.
start_loop() {
    local name="$1" repo="$2" dir="$3" gate="$4" req="$5"
    if [ "${REVIVE:-0}" = 1 ]; then
      # a restart of a dead loop never undoes an `off` (stop file) or `rm <name>.enabled`: the lease read before this took up to 15 s, so look again now
      { [ ! -f "$DSD/$name.stop" ] && [ -f "$DSD/$name.enabled" ]; } || { START_MSG="$name: not started again, it was switched off meanwhile"; return 1; }
      rm -f "$DSD/$name.report"; touch "$DSD/$name.reviewed-only" || { START_MSG="$name: NOT RUNNING: cannot write $DSD"; return 1; }
    else
      rm -f "$DSD/$name.stop" "$DSD/$name.report"; touch "$DSD/$name.reviewed-only" && touch "$DSD/$name.enabled" || { START_MSG="$name: NOT RUNNING: cannot write $DSD"; return 1; }
    fi
    local args=(--repo "$repo" --dir "$dir" --gate "$gate" --name "$name" --hold-risky --reviewed-only --max-wait-min 5)
    [ -n "${FALLBACK_DRAIN_ONCE:-}" ] && args+=(--once)
    # The loop must outlive this script. It is started from the launchd-run poll job, and launchd kills a job's leftover process group when the job exits
    # (2026-12-01 rehearsal 3: all three loops died within a second of `/fallback on`). So the loop gets its OWN session (perl setsid; nohup alone keeps the
    # group), the plist abandons the group too, and the start is only reported as started after the loop is seen alive (below).
    local det=(nohup); command -v perl >/dev/null 2>&1 && det=(perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' --)
    if [ -n "$req" ]; then DRAIN_REQUIRED_JSON="$req" "${det[@]}" bash "$DRAIN" ${args[@]+"${args[@]}"} </dev/null >>"$FB/$name.log" 2>&1 & else "${det[@]}" bash "$DRAIN" ${args[@]+"${args[@]}"} </dev/null >>"$FB/$name.log" 2>&1 & fi
    local npid=$!; printf '%s\n' "$npid" > "$FB/$name.pid"
    [ -z "${FALLBACK_NO_GRACE:-}" ] && sleep 1
    local aw="${FALLBACK_ALIVE_WAIT:-3}"; [ -n "${FALLBACK_NO_GRACE:-}" ] && aw="${FALLBACK_ALIVE_WAIT:-0}"
    # fork-to-exec window: right after the fork `ps` can still show THIS script's command line (Linux CI: every loop looked dead at wait 0), so the child
    # gets up to 5 s (a loaded CI VM took longer than 1 s: main run 49228768179 lost the first loop) to show up as the drain before it counts as gone
    local tries=0; until pid_is_drain "$npid" "$name" || [ "$tries" -ge 50 ]; do sleep 0.1; tries=$((tries+1)); done
    [ "$aw" -gt 0 ] 2>/dev/null && sleep "$aw"
    # The second look is NOT one `ps` sample (main run 49680055971): the child is `perl ... exec bash drain.sh`, and while perl execs, /proc/<pid>/cmdline is
    # briefly empty, so a sample taken in that instant reads "not the drain" about a loop that is alive and was seen as the drain a moment before (the diag `ps`
    # showed it running, ELAPSED 1 s, after `on` had said NOT RUNNING and removed its state). The loop counts as gone only when its pid is dead, or when it
    # does not show up as the drain in any sample of the next 2 s.
    if ! pid_alive_as_drain "$npid" "$name" 20; then
      rm -f "$FB/$name.pid"
      # A failed FIRST start leaves nothing behind (no marker, no switch): a later normal drain must not hold PRs. A failed RESTART keeps BOTH the switch (the
      # next poll may try again, 5 an hour) and the reviewed-only marker: mode stays on, so a drain launched by launchd meanwhile must still obey FALLBACK-REVIEWED-1.
      [ "${REVIVE:-0}" = 1 ] || rm -f "$DSD/$name.reviewed-only" "$DSD/$name.enabled"
      START_MSG="$name: NOT RUNNING: the drain loop (pid $npid) was gone ${aw}s after it started, so nothing will be merged for this repo. Last log lines: $(tail -3 "$FB/$name.log" 2>/dev/null | tr '\n' '|' | cut -c1-300)"; return 1
    fi
    START_MSG="$name: drain started (pid $npid, gate ${gate#"$dir"/}, hold-risky, reviewed PRs only, stop file $DSD/$name.stop)"
}
# poll, every minute while mode=on: a loop that `on` started and that is gone (restart of the Mac, crash) is started again. Never against a stop file, another
# loop or a controller lease; an unreadable lease counts as free only when Ahmad had sent --force. At most 5 times an hour, then said once.
revive_loops() {
  [ "$(cat "$FB/mode" 2>/dev/null)" = on ] && [ ! -f "$GLOBAL_STOP" ] || return 0
  local name repo dir gate req l now n; now="$(date +%s)"
  while IFS=$'\t' read -r name repo dir gate req; do
    [ -n "$name" ] && [ -f "$FB/$name.wanted" ] && [ ! -f "$DSD/$name.stop" ] && [ -f "$DSD/$name.enabled" ] && [ -f "$gate" ] || continue
    pid_is_drain "$(our_pid "$name")" "$name" && continue
    pid_is_drain "$(lock_pid "$name")" "$name" && continue
    l="$(lease_holder "$repo")"
    [ "$l" = free ] || { [ "$l" = unknown ] && [ "$(cat "$FB/$name.wanted")" = 1 ]; } || { echo "fallback: $name loop is gone, not started again (lease: $l)"; continue; }
    n="$(awk -v t="$((now - 3600))" '$1>t' "$FB/$name.restarts" 2>/dev/null | grep -c .)"
    if [ "$n" -ge 5 ]; then
      [ -f "$FB/$name.restart-gaveup" ] || { : > "$FB/$name.restart-gaveup"; reply "fallback: the $name loop stopped 5 times in an hour. I try again later. Last log lines: $(tail -3 "$FB/$name.log" 2>/dev/null | tr '\n' '|' | cut -c1-300)"; }
      continue
    fi
    echo "$now" >> "$FB/$name.restarts"; rm -f "$FB/$name.restart-gaveup"
    REVIVE=1 start_loop "$name" "$repo" "$dir" "$gate" "$req"; echo "fallback: the $name loop was gone; $START_MSG"
    [ "$n" = 0 ] && reply "fallback: the $name loop had stopped (restart of the Mac or a crash). $START_MSG"
  done < <(repo_rows)
}
cmd_on() {
  local hands=0 force=0 started=0 refused=0 out="" a START_MSG=""
  # a mistyped word ("--dryrun") must not become a real `on`: any word that is not one of the three options switches nothing on
  for a in "$@"; do case "$a" in --dry-run|--hands|--force) ;; *) printf "fallback on: '%s' is not an option, so NOTHING was switched on. Options: --dry-run, --hands, --force.\n" "$a"; return 2 ;; esac; done
  for a in "$@"; do [ "$a" = --dry-run ] && { cmd_would; return; }; done
  for a in "$@"; do case "$a" in --hands) hands=1 ;; --force) force=1 ;; esac; done
  FREED="$(mktemp)"; : > "$FREED"
  [ -f "$REPOS_FILE" ] || { echo "fallback: repo list $REPOS_FILE missing (re-run os/install.sh, it installs fallback.repos.json)"; return 1; }
  # A global stop file makes EVERY drain idle without a word (a Nov-21 drain.stop did exactly that in the 2026-12-01 rehearsal). Refuse loudly instead;
  # `--force` parks it (renamed, never deleted) because Ahmad asked for the drain to run.
  if [ -f "$GLOBAL_STOP" ]; then
    if [ "$force" = 1 ]; then
      local parked="$GLOBAL_STOP.parked-$(date -u +%Y%m%dT%H%M%SZ)"; mv "$GLOBAL_STOP" "$parked" 2>/dev/null && out+="global stop file parked as $parked because you sent --force (rename it back to stop all drains)"$'\n'
    else
      printf 'fallback on: refused, 0 started. The global stop file %s is present, so every drain would idle without merging anything. Remove it, or send /fallback on --force to park it and start.\n' "$GLOBAL_STOP"; return 1
    fi
  fi
  while IFS=$'\t' read -r name repo dir gate req; do
    [ -n "$name" ] || continue
    if [ ! -d "$dir" ]; then out+="$name: refused, checkout $dir missing"$'\n'; refused=$((refused+1)); continue; fi
    if [ ! -f "$gate" ]; then out+="$name: refused, its gate $gate is missing (never the default gate)"$'\n'; refused=$((refused+1)); continue; fi
    local pid; pid="$(our_pid "$name")"
    if pid_is_drain "$pid" "$name"; then rm -f "$DSD/$name.stop"; touch "$DSD/$name.enabled" "$DSD/$name.reviewed-only"; printf '%s\n' "$force" > "$FB/$name.wanted"; out+="$name: already running (pid $pid)"$'\n'; started=$((started+1)); continue; fi
    local lp; lp="$(lock_pid "$name")"
    if [ -n "$lp" ] && pid_is_drain "$lp" "$name"; then out+="$name: another drain loop already holds it (pid $lp); left alone"$'\n'; refused=$((refused+1)); continue; fi
    local why; if ! why="$(free_repo "$repo" "$force")"; then out+="$name: $why"$'\n'; refused=$((refused+1)); continue; fi
    if start_loop "$name" "$repo" "$dir" "$gate" "$req"; then printf '%s\n' "$force" > "$FB/$name.wanted"; rm -f "$FB/$name.restarts"; started=$((started+1)); else refused=$((refused+1)); fi
    out+="$START_MSG"$'\n'
  done < <(repo_rows)
  [ -s "$FREED" ] && out+="$(cat "$FREED")"$'\n'
  rm -f "$FREED"
  [ -f "$GLOBAL_STOP" ] && out+="NOTE: global stop file $GLOBAL_STOP is present: every drain idles until it is removed (left alone)"$'\n'
  { [ "$started" -gt 0 ] && printf 'on\n' || printf 'off\n'; } > "$FB/mode"
  [ "$hands" = 1 ] && out+="$(arm_hands)"$'\n'
  printf 'fallback on: %s started, %s refused\n%s' "$started" "$refused" "$out"
  [ "$started" -gt 0 ] && { echo "Only PRs with a review of their latest version merge. Now:"; pr_words 0; }
  [ "$started" -gt 0 ]
}

# ---- off ----
cmd_off() {
  local out=""
  while IFS=$'\t' read -r name repo dir gate req; do
    [ -n "$name" ] || continue
    touch "$DSD/$name.stop"; rm -f "$DSD/$name.enabled" "$DSD/$name.reviewed-only" "$FB/$name.wanted" "$FB/$name.restarts" "$FB/$name.restart-gaveup"
    local pid; pid="$(our_pid "$name")"
    if [ -z "$pid" ]; then out+="$name: stop file written; no loop of ours recorded"$'\n'; continue; fi
    if pid_is_drain "$pid" "$name"; then
      [ -z "${FALLBACK_NO_GRACE:-}" ] && sleep 2
      if pid_is_drain "$pid" "$name"; then
        local kids; kids="$(ps -axo pid=,ppid=,command= 2>/dev/null | awk -v p="$pid" '$2==p && /merge-gate/ {print $1}' | tr '\n' ' ')"
        [ -n "${kids// /}" ] && out+="$name: gate process(es) ${kids}running; each reads the stop file again right before its merge step and merges nothing; only a merge command already sent can still finish"$'\n'
        kill "$pid" 2>/dev/null
        local i=0
        while pid_is_drain "$pid" "$name" && [ "$i" -lt 10 ]; do [ -n "${FALLBACK_NO_GRACE:-}" ] && break; sleep 1; i=$((i+1)); done
      fi
      if pid_is_drain "$pid" "$name"; then out+="$name: pid $pid still alive after TERM (stop file is present; it exits at its next check)"$'\n'
      else out+="$name: stopped (pid $pid gone, stop file present)"$'\n'; fi
    else
      out+="$name: recorded pid $pid is not a live drain.sh for this repo (nothing signalled); stop file present"$'\n'
    fi
    rm -f "$FB/$name.pid"
  done < <(repo_rows)
  printf 'off\n' > "$FB/mode"
  out+="$(disarm_hands)"
  printf 'fallback off:\n%s\n' "$out"
}

# ---- status ----
cmd_status() {
  [ "${1:-}" = --would-merge ] && { cmd_would; return; }
  local mode; mode="$(cat "$FB/mode" 2>/dev/null || echo off)"
  printf 'fallback: %s\n' "$mode"
  while IFS=$'\t' read -r name repo dir gate req; do
    [ -n "$name" ] || continue
    local pid lp state hb lease lm
    pid="$(our_pid "$name")"; lp="$(lock_pid "$name")"
    if pid_is_drain "$pid" "$name"; then state="running (pid $pid, ours)"
    elif [ -n "$lp" ] && pid_is_drain "$lp" "$name"; then state="running (pid $lp, not ours)"
    else state="not running"; fi
    hb=""; [ -f "$DSD/$name.heartbeat" ] && hb=", heartbeat $(( ($(date +%s) - $(stat -c %Y "$DSD/$name.heartbeat" 2>/dev/null || stat -f %m "$DSD/$name.heartbeat" 2>/dev/null || echo 0)) / 60 )) min ago"
    lease="$(lease_holder "$repo")"
    if [ -n "${FALLBACK_LAST_MERGE_CMD:-}" ]; then lm="$($FALLBACK_LAST_MERGE_CMD "$repo" 2>/dev/null)"
    else lm="$(gh pr list --repo "$repo" --state merged --limit 1 --json number,mergedAt --jq '.[0] | "#\(.number) \(.mergedAt)"' 2>/dev/null)"; fi
    printf '%s: %s%s; enabled=%s stop=%s; lease: %s; last merge: %s; gate %s\n' "$name" "$state" "$hb" "$([ -f "$DSD/$name.enabled" ] && echo yes || echo no)" "$([ -f "$DSD/$name.stop" ] && echo yes || echo no)" "$lease" "${lm:-unknown}" "${gate#"$dir"/}"
  done < <(repo_rows)
  [ -f "$GLOBAL_STOP" ] && echo "global stop file present ($GLOBAL_STOP): all drains idle"
  pr_words 0
  if [ -f "$FB/hands.armed" ]; then echo "hands: armed (API key, no dollar cap, waste guards on); $(hands_spend_line); brain release expires $(release_until_text) (renewed every poll cycle)$([ -f "$FB/hands.keepalive-error" ] && printf '; LAST RENEWAL FAILED: %s' "$(head -1 "$FB/hands.keepalive-error")")"
  else echo "hands: not armed (Mac uses Ahmad's own login; brain HANDS_HALT stays as deployed)"; fi
  local rb; rb="$(hands_dir)/run-batch.mjs"
  if [ -f "$FB/hands.armed" ] && hands_knows "$rb" --status; then node "$rb" --status </dev/null 2>/dev/null | head -15; fi
}

# ---- poll ----
# The command grammar. Prints "<verb>[ --hands]" for a valid command, nothing otherwise.
parse_cmd() {
  python3 -I -c '
import re,sys
t=sys.argv[1].strip()
# iPhone Smart Punctuation turns "--" into an em dash (and sometimes an en dash): read any dash-like character as the "--" of a flag
t=re.sub(r"[‐-―−]","--",t)
m=re.fullmatch(r"/fallback(?:@[A-Za-z0-9_]+)?\s+(on|off|status)((?:\s+--(?:hands|force))*)",t,re.I)
if m:
    fl=m.group(2).split()
    if (not fl or m.group(1).lower()=="on") and len(set(fl))==len(fl): print(" ".join([m.group(1).lower()]+sorted(x.lower() for x in fl)))' "$1"
}
# The installer records where this copy came from (~/.claude/scripts/.fallback-src). When that file has since changed, this copy is stale: say so in the reply.
stale_note() {
  local src f old=""; src="$(head -1 "$HERE/.fallback-src" 2>/dev/null)"
  [ -n "$src" ] && [ -f "$src" ] || return 0
  cmp -s "$src" "${BASH_SOURCE[0]}" || old=" fallback.sh"
  for f in drain.sh lib/drain_eligible.py lib/reviewed-merge.sh; do [ ! -f "${src%/*}/$f" ] || cmp -s "${src%/*}/$f" "$HERE/$f" || old+=" $f"; done
  [ -z "$old" ] || printf '\nNOTE: this installed%s differs from %s (it is stale): re-run os/install.sh.' "$old" "$src"
}
reply() { "$SEND_CMD" text "$1$(stale_note)" </dev/null >/dev/null 2>&1 || echo "fallback: reply failed (brain-send)" >&2; }

cmd_poll() {
  type single_instance >/dev/null 2>&1 && single_instance fallback-poll
  revive_loops
  hands_keepalive   # before the inbox read: a brain-inbox outage must not stop the release renewal
  hands_run
  local raw; raw="$($INBOX_CMD list 2>/dev/null)" || { echo "fallback: inbox unreadable"; return 2; }
  local now_ms="${FALLBACK_NOW_MS:-$(( $(date +%s) * 1000 ))}"
  # TSV: id<TAB>text<TAB>age_min<TAB>hasfile. Only items that LOOK like a /fallback command are touched; everything else stays unread for the controller.
  local rows; rows="$(printf '%s' "$raw" | python3 -I -c '
import json,sys
now=int(sys.argv[1])
try: items=json.load(sys.stdin).get("items",[])
except Exception: items=[]
for i in sorted(items,key=lambda x:x.get("at",0)):
    t=str(i.get("text","")).strip().replace("\t"," ").replace("\n"," ")
    if not t.lower().startswith("/fallback"): continue
    print("\t".join([str(i.get("id","")),t,str((now-int(i.get("at",0)))//60000),"1" if i.get("file") else "0",str(int(i.get("at",0)))]))' "$now_ms")"
  [ -n "$rows" ] || return 0
  # `off` is obeyed however old it is (stopping is never the risky direction). The newest `off` handled so far is remembered in $FB/off-at (its time in the
  # brain's clock): an `on` sent before it is never run, so an `on` whose ack failed cannot come back to life after a later `off` (and a re-read `off` does nothing new).
  local off_at; off_at="$(cat "$FB/off-at" 2>/dev/null)"; case "$off_at" in ''|*[!0-9]*) off_at=0 ;; esac
  while IFS=$'\t' read -r id text age hasfile at; do
    [ "$hasfile" = 0 ] && [ "$(parse_cmd "$text")" = off ] && [ "${at:-0}" -gt "$off_at" ] && off_at="$at"
  done <<<"$rows"
  while IFS=$'\t' read -r id text age hasfile at; do
    [ -n "$id" ] || continue
    local c msg
    c="$(parse_cmd "$text")"
    if [ "$hasfile" = 1 ] || [ -z "$c" ]; then msg="fallback: not a valid command ('/fallback on|off|status' or '/fallback on --hands'); ignored"
    elif [ "$c" = off ]; then
      if [ "${at:-0}" -le "$(cat "$FB/off-at" 2>/dev/null | grep -E '^[0-9]+$' || echo 0)" ]; then msg="fallback: this off was already carried out; nothing changed"
      else msg="$(cmd_off 2>&1)"; printf '%s\n' "$off_at" > "$FB/off-at"; fi
    elif [ "${at:-0}" -le "$off_at" ] && [ "${c%% *}" = on ]; then msg="fallback: '$c' was sent before a later off; ignored"
    elif [ "$age" -gt "$MAX_AGE_MIN" ] 2>/dev/null; then msg="fallback: '$c' is ${age} min old (limit ${MAX_AGE_MIN}); ignored, send it again"
    else
      case "$c" in
        on*) msg="$(cmd_on ${c#on} 2>&1)" ;;
        status) msg="$(cmd_status 2>&1)" ;;
      esac
    fi
    reply "$msg"
    "$INBOX_CMD" ack "$id" </dev/null >/dev/null 2>&1 || echo "fallback: ack of $id failed" >&2
  done <<<"$rows"
  return 0
}

verb="${1:-}"; shift || true
case "$verb" in
  on) cmd_on "$@" ;;
  off) cmd_off ;;
  status) cmd_status "$@"; stale_note ;;
  poll) cmd_poll "$@" ;;
  *) sed -n 2,8p "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
