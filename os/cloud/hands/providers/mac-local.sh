#!/usr/bin/env bash
# mac-local hands runner: one claim run. Started by the fallback poll while the hands are armed (os/ops/fallback.sh), or by launchd
# (providers/launchd/com.ebda.os.hands-mac-local.plist, opt-in OS_HANDS_LOCAL=1). One run at a time (mkdir lock); claims queued work from the brain
# (POST /hands/claim) and runs it here. Credentials come from OS_SERVICES_ENV (BRAIN_URL, HANDS_MAC_TOKEN, GH_TOKEN, HANDS_GIT_NAME, HANDS_GIT_EMAIL) and
# the per-repo config from HANDS_CONFIG_FILE (default ~/.ebda-os.hands.json when it exists, else this checkout's os/config/hands.ebda.json).
#
#   mac-local.sh           one claim run
#   mac-local.sh --check   claims and starts NOTHING: one line per thing the API-key hands need ("ok ..." / "MISSING ...", never a value);
#                          exit 0 = ready, 3 = something is missing
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
OS_DIR="$(cd "$HERE/../.." && pwd)"
case "${1:-}" in ''|--check) ;; *) echo "hands-mac-local: unknown argument $1 (only --check exists); nothing claimed" >&2; exit 64 ;; esac
# shellcheck source=/dev/null
. "$OS_DIR/ops/lib/os-config.sh" && os_config_load
if [ "${1:-}" != --check ]; then
  # shellcheck source=/dev/null
  . "$OS_DIR/ops/lib/single-instance.sh"
  single_instance hands-mac-local
fi
# shellcheck source=/dev/null
[ -f "${OS_SERVICES_ENV:-}" ] && set -a && . "$OS_SERVICES_ENV" && set +a
if [ -z "${HANDS_CONFIG_FILE:-}" ]; then
  HANDS_CONFIG_FILE="$HOME/.ebda-os.hands.json"; [ -f "$HANDS_CONFIG_FILE" ] || HANDS_CONFIG_FILE="$OS_DIR/config/hands.ebda.json"
fi
export HANDS_CONFIG_FILE
export BRAIN_URL="${BRAIN_URL:-${OS_BRAIN_URL:-}}"   # fallback.sh accepts both names, so the runner must too
export HANDS_OS_HOME="${HANDS_OS_HOME:-$OS_DIR}"
export OS_STATE_DIR OS_REPO_SLUG
API_SVC="${HANDS_API_KEYCHAIN_SERVICE:-ebda-anthropic-api-key}"; MAC_SVC="${HANDS_MAC_TOKEN_KEYCHAIN_SERVICE:-ebda-os-brain-HANDS_MAC_TOKEN}"
CLAUDE_VARS="ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY AWS_BEARER_TOKEN_BEDROCK"

if [ "${1:-}" = --check ]; then
  miss=0
  need() { if [ "$1" = 0 ]; then echo "ok $2"; else echo "MISSING $2${3:+: $3}"; miss=1; fi; }
  for k in BRAIN_URL GH_TOKEN HANDS_GIT_NAME HANDS_GIT_EMAIL; do [ -n "${!k:-}" ]; need $? "$k" "set it in the services env file"; done
  # without -w `security` answers only whether the item exists: no secret is read here
  [ -n "${HANDS_MAC_TOKEN:-}" ] || security find-generic-password -s "$MAC_SVC" >/dev/null 2>&1; need $? "brain token of this Mac" "Keychain item $MAC_SVC"
  security find-generic-password -s "$API_SVC" >/dev/null 2>&1; need $? "Claude API key" "Keychain item $API_SVC"
  for k in node git gh python3 "${HANDS_CLAUDE_BIN:-claude}"; do command -v "$k" >/dev/null 2>&1; need $? "program $k" "not on the PATH of this job"; done
  [ -f "$HANDS_CONFIG_FILE" ]; need $? "repo config" "$HANDS_CONFIG_FILE"
  for k in $CLAUDE_VARS; do [ -z "${!k:-}" ] || need 1 "a clean environment" "$k is set, remove it from the services env file"; done
  [ "$miss" = 0 ] || exit 3
  exit 0
fi

# F-06: no key that changes Claude's credential or endpoint may be in this environment (a key anywhere bills the API in -p mode). OS_SERVICES_ENV is
# `set -a` sourced and may hold other tools' keys: only the Claude-affecting ones stop the run (run-batch.mjs drops the others from every child).
for k in $CLAUDE_VARS; do
  [ -z "${!k:-}" ] || { echo "hands-mac-local: REFUSED: $k is set in the environment (the Mac uses its own login; remove it from OS_SERVICES_ENV); nothing claimed" >&2; exit 4; }
done
# F-06b: the Mac has its OWN bearer; the container's per-run token and the HMAC key never exist here. It lives in the Keychain (the services env never
# had it): read it from there when the services env does not set it, into this process only (never printed).
if [ -z "${HANDS_MAC_TOKEN:-}" ]; then
  # shellcheck source=/dev/null
  . "$OS_DIR/ops/lib/keychain.sh"
  HANDS_MAC_TOKEN="$(keychain_get "$MAC_SVC" 2>/dev/null | head -1)"; export HANDS_MAC_TOKEN
fi
for k in BRAIN_URL HANDS_MAC_TOKEN GH_TOKEN HANDS_GIT_NAME HANDS_GIT_EMAIL; do
  [ -n "${!k:-}" ] || { echo "hands-mac-local: $k unset (put it in OS_SERVICES_ENV); nothing claimed"; exit 0; }
done
[ -f "$HANDS_CONFIG_FILE" ] || { echo "hands-mac-local: no repo config at $HANDS_CONFIG_FILE; nothing claimed"; exit 0; }
export HANDS_WORKDIR="${HANDS_WORKDIR:-$HOME/.ebda-os-hands/work}"
npid=""
# a crash or a stop must not leave checkouts behind: sweep only job_* dirs (never the whole workdir)
cleanup() { find "$HANDS_WORKDIR" -mindepth 1 -maxdepth 1 -type d -name 'job_*' -exec rm -rf {} + 2>/dev/null; si_release hands-mac-local; }
trap cleanup EXIT
# node runs in the background and is waited for: bash runs a trap only after a foreground child ended, so a stop would otherwise wait for (and pay) the whole run
stop() { [ -n "$npid" ] && kill -TERM "$npid" 2>/dev/null && wait "$npid" 2>/dev/null; exit 143; }
trap stop TERM INT HUP
# OS-FALLBACK-1 phase 2 (Ruling OS-FALLBACK-1): when Ahmad sent `/fallback on --hands` the switch left $OS_STATE_DIR/fallback/hands.armed. Only then does the
# Mac run on an API key: there is NO dollar cap and no limit marker is required (OS-FALLBACK-2: waste guards instead, spend is recorded and reported), the key is read from the
# Keychain (service ebda-anthropic-api-key) at this moment and goes into the node process env ONLY (inline prefix: not exported, never printed or logged).
# Without the marker nothing changes: the Mac uses Ahmad's own login. HANDS_MAY_MERGE stays false (lib/policy.mjs); the brain's HANDS_HALT still gates every claim.
if [ -f "${OS_STATE_DIR:-$HOME/.whisky-os-state}/fallback/hands.armed" ]; then
  # shellcheck source=/dev/null
  . "$OS_DIR/ops/lib/keychain.sh"
  _key="$(keychain_get "$API_SVC" 2>/dev/null)"
  [ -n "$_key" ] || { echo "hands-mac-local: REFUSED: API-key fallback armed but the Keychain has no $API_SVC; nothing claimed" >&2; exit 4; }
  HANDS_MAC_AUTH=api ANTHROPIC_API_KEY="$_key" \
    node "$HERE/run-batch.mjs" --claim --max "${HANDS_MAC_MAX_JOBS:-5}" --provider mac-local &
  npid=$!; unset _key
else
  node "$HERE/run-batch.mjs" --claim --max "${HANDS_MAC_MAX_JOBS:-5}" --provider mac-local &
  npid=$!
fi
wait "$npid"
