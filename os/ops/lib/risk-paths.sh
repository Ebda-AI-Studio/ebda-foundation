#!/usr/bin/env bash
# risk-paths.sh: classify repo-relative paths against lib/risk-paths.list (the one shared money/auth/migration/workflow list).
#   source it:  . lib/risk-paths.sh ; risk_path_hit "apps/api/src/lib/order-refunds.ts" && echo risky
#   or run it:  risk-paths.sh <path>...      prints "RISK <path>" per hit, exit 1 if any hit, 0 if none
#   stdin:      printf '%s\n' a b | risk-paths.sh -   (one path per line)
# Env RISK_PATHS_LIST overrides the list file (the tests use it).
_RP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RISK_PATHS_LIST="${RISK_PATHS_LIST:-$_RP_DIR/risk-paths.list}"

# risk_path_hit <path>: 0 = the path is on the risk list, 1 = not.
risk_path_hit() {
  local p="$1" pats rc
  [ -n "$p" ] || return 1
  # a missing, empty or broken list fails CLOSED: everything counts as risky
  pats="$(grep -Ev '^[[:space:]]*(#|$)' "$RISK_PATHS_LIST" 2>/dev/null)" || return 0
  grep -Eiq -e "$pats" <<< "$p"; rc=$?
  [ "$rc" -ne 1 ]   # grep: 1 = no match; 0 = match; 2 = error (broken regex) counts as risky
}

# risk_policy_filter <json>: stdin paths -> stdout the ones on the money/auth lists of the store's deploy-change-paths.json
# (JS regexes, matched with jq). Returns non-zero when the JSON has no usable money + auth list or a regex is broken.
risk_policy_filter() {
  jq -Rnr --arg policy "$1" '
    ($policy | fromjson) as $p
    | if ([$p.money, $p.auth] | all(type == "array" and length > 0 and all(type == "string" and length > 0)))
      then ($p.money + $p.auth) else error("no money/auth list") end
    | . as $res | ([$res[] as $re | "" | test($re)] | length) as $checked
    | inputs | select(length > 0) | select(. as $f | any($res[]; . as $re | $f | test($re)))' 2>/dev/null
}

# risk_paths_filter: stdin paths -> stdout only the risky ones.
risk_paths_filter() {
  local p
  while IFS= read -r p; do risk_path_hit "$p" && printf '%s\n' "$p"; done
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  hits=0
  if [ "${1:-}" = "-" ]; then
    while IFS= read -r p; do risk_path_hit "$p" && { echo "RISK $p"; hits=$((hits + 1)); }; done
  else
    for p in "$@"; do risk_path_hit "$p" && { echo "RISK $p"; hits=$((hits + 1)); }; done
  fi
  [ "$hits" -eq 0 ]
fi
