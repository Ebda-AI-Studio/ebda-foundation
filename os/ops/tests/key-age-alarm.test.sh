#!/usr/bin/env bash
# key-age-alarm: payment/whatsapp/signing alarm after 180 days, others after 365, rotated resets the clock, bad input is loud, Worker secrets need an entry.
set -uo pipefail
. "$(dirname "$0")/lib-canon-guards.sh" key-age-alarm.sh
S="$OPS/key-age-alarm.sh"
export KEY_AGE_NOW=2026-12-01 KEY_INVENTORY="$T/inv.json"
inv() { printf '{"secrets":[%s]}' "$1" > "$KEY_INVENTORY"; }
run() { bash "$S" 2>&1; }

inv '{"name":"PAY","category":"payment","created":"2026-06-04"}'            # 180 days exactly
run >/dev/null; ok "1 payment key exactly 180 days old passes" "$?" "0"
inv '{"name":"PAY","category":"payment","created":"2026-06-03"}'            # 181 days
out="$(run)"; rc=$?; ok "2 payment key 181 days old alarms" "$rc.$(printf '%s' "$out" | grep -c 'PAY (payment): 181 days old, rotate at 180')" "1.1"
inv '{"name":"WA","category":"whatsapp","created":"2025-01-01"},{"name":"SIG","category":"signing","created":"2025-01-01"}'
out="$(run)"; ok "3 whatsapp and signing use the 6-month rule" "$(printf '%s' "$out" | grep -c 'rotate at 180')" "2"
inv '{"name":"OTHER","category":"other","created":"2025-12-01"}'              # 365 days
run >/dev/null; ok "4 other key at 365 days passes" "$?" "0"
inv '{"name":"OTHER","created":"2025-11-30"}'                                 # 366, no category
out="$(run)"; ok "4b other key (no category) at 366 days alarms at 365" "$?.$(printf '%s' "$out" | grep -c 'rotate at 365')" "1.1"
inv '{"name":"PAY","category":"payment","created":"2025-01-01","rotated":"2026-11-01"}'
run >/dev/null; ok "5 a recent rotated date resets the clock" "$?" "0"

inv '{"name":"X","category":"payment"}'; out="$(run)"; ok "6 an entry without a date is loud" "$?.$(printf '%s' "$out" | grep -c 'X: created/rotated missing')" "1.1"
echo '{broken' > "$KEY_INVENTORY"; out="$(run)"; ok "6b unreadable inventory is loud" "$?.$(printf '%s' "$out" | grep -c 'unreadable')" "1.1"
rm -f "$KEY_INVENTORY"; out="$(run)"; ok "6c missing inventory is loud" "$?.$(printf '%s' "$out" | grep -c 'inventory missing')" "1.1"

# wrangler: names only, an uninventoried Worker secret is flagged
mkdir -p "$T/bin" "$T/worker"; export PATH="$T/bin:$PATH"
printf '#!/usr/bin/env bash\necho '"'"'[{"name":"KNOWN","type":"secret_text"},{"name":"STRAY","type":"secret_text"}]'"'"'\n' > "$T/bin/wrangler"; chmod +x "$T/bin/wrangler"
inv '{"name":"KNOWN","category":"other","created":"2026-11-01"}'
KEY_AGE_WRANGLER_DIRS="$T/worker" bash "$S" >/dev/null 2>"$T/err"; rc=$?
ok "7 a Worker secret with no inventory entry is flagged (and only that one)" "$rc.$(grep -c 'STRAY' "$T/err").$(grep -c 'KNOWN' "$T/err")" "1.1.0"
bash "$S" >/dev/null 2>&1; ok "7b wrangler is only consulted when KEY_AGE_WRANGLER_DIRS is set" "$?" "0"

inv '{"name":"PAY","category":"payment","created":"2025-01-01"}'
: > "$NOTIFY_LOG"; bash "$S" --notify >/dev/null 2>&1; bash "$S" --notify >/dev/null 2>&1
ok "8 --notify sends one Telegram a day and never contains a value" "$(notifies).$(grep -c 'PAY' "$NOTIFY_LOG")" "1.1"
ok "8b wiring: a daily plist + the Mac-local list install it" "$(grep -c 'key-age-alarm.sh' "$OPS_SRC/launchd/com.ebda.os.key-age-alarm.plist")$(grep -c '^key-age-alarm	' "$OPS_SRC/../launchd/mac-local.list")" "11"
ok "8c the committed example is valid and fake" "$(python3 -c 'import json;d=json.load(open("'"$OPS_SRC"'/../config/secret-inventory/secret-inventory.example.json"));print(all(s["name"].startswith("EXAMPLE_") for s in d["secrets"]))')" "True"
# review HOLD fixes: never claim "all within rotation age" having checked nothing
inv ''; out="$(run)"; rc=$?; ok "9 an empty secrets list is loud, never 'all within rotation age'" "$rc.$(printf '%s' "$out" | grep -c 'has no secrets').$(printf '%s' "$out" | grep -c 'inside its rotation age')" "1.1.0"
echo '{"secrets":["sk_live_SUPERSECRET_VALUE_1234567890",42]}' > "$KEY_INVENTORY"; : > "$NOTIFY_LOG"; out="$(bash "$S" --notify 2>&1)"; rc=$?
ok "9a a bare-string entry (could be a secret value) is NEVER echoed to the log or Telegram: only its index" "$(printf '%s' "$out" | grep -c 'sk_live').$(grep -c 'sk_live' "$NOTIFY_LOG").$(printf '%s' "$out" | grep -c 'entry 0 is not an object')" "0.0.1"
echo '{"secrets":["sk_live_SUPERSECRET_VALUE_1234567890",42]}' > "$KEY_INVENTORY"; out="$(run)"; rc=$?
ok "9b non-object inventory entries are loud (one finding each) and not 'all within rotation age'" "$rc.$(printf '%s' "$out" | grep -c 'is not an object').$(printf '%s' "$out" | grep -c 'inside its rotation age')" "1.2.0"
inv '{"name":"KNOWN","category":"other","created":"2026-11-01"}'
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/bin/wrangler"; chmod +x "$T/bin/wrangler"
out="$(KEY_AGE_WRANGLER_DIRS="$T/worker" bash "$S" 2>&1)"; rc=$?
ok "9c a failing 'wrangler secret list' is a finding (exit 1), not silence" "$rc.$(printf '%s' "$out" | grep -c 'NOT checked').$(printf '%s' "$out" | grep -c 'inside its rotation age')" "1.1.0"
printf '#!/usr/bin/env bash\necho "not json"\n' > "$T/bin/wrangler"
out="$(KEY_AGE_WRANGLER_DIRS="$T/worker" bash "$S" 2>&1)"; ok "9d unparseable wrangler output is a finding too" "$?.$(printf '%s' "$out" | grep -c 'NOT checked')" "1.1"
rm -f "$T/bin/wrangler"; out="$(KEY_AGE_WRANGLER_DIRS="$T/worker" KEY_AGE_WRANGLER_BIN=no-such-wrangler-xyz bash "$S" 2>&1)"
ok "9e KEY_AGE_WRANGLER_DIRS set but wrangler missing is a finding" "$?.$(printf '%s' "$out" | grep -c 'wrangler is not installed')" "1.1"

inv '{"name":"FUT","category":"other","created":"2027-01-01"}'
out="$(run)"; ok "10 a future-dated created alarms (no negative age passes silently)" "$?.$(printf '%s' "$out" | grep -c 'in the future')" "1.1"
inv '{"name":"FUT2","category":"payment","created":"2025-01-01","rotated":"2026-12-25"}'
out="$(run)"; ok "10b a future-dated rotated alarms too" "$?.$(printf '%s' "$out" | grep -c 'in the future')" "1.1"
inv '{"name":"PAY","category":"  Payment ","created":"2026-06-03"}'
out="$(run)"; ok "11 category is trimmed and lower-cased (' Payment ' gets the 180-day rule)" "$?.$(printf '%s' "$out" | grep -c 'rotate at 180')" "1.1"
inv '{"name":"TYPO","category":"payments","created":"2026-11-01"}'
out="$(run)"; ok "11b an unknown category is flagged, not silently 365 days" "$?.$(printf '%s' "$out" | grep -c "unknown category 'payments'")" "1.1"
ok "12 the daily plist passes --notify" "$(grep -c -- '--notify' "$OPS_SRC/launchd/com.ebda.os.key-age-alarm.plist")" "1"
inv '{"category":"other","created":"2026-11-01"}'
out="$(run)"; ok "13 an entry with no name is flagged" "$?.$(printf '%s' "$out" | grep -c 'entry 0 has no name')" "1.1"
inv '{"name":"   ","created":"2026-11-01"}'
out="$(run)"; ok "13b a blank name is flagged" "$?.$(printf '%s' "$out" | grep -c 'has no name')" "1.1"
inv '{"name":"DUP","created":"2026-11-01"},{"name":"DUP","created":"2025-01-01"}'
out="$(run)"; ok "14 duplicate names are flagged (the second would hide the first)" "$?.$(printf '%s' "$out" | grep -c 'duplicate inventory name')" "1.1"
finish
