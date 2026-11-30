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
finish
