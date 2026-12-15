#!/usr/bin/env bash
# admin-bypass-watch: a new bypass rule-suite alerts once, a seen one never again, first run seeds silently, a blind API is loud.
set -uo pipefail
. "$(dirname "$0")/lib-canon-guards.sh" admin-bypass-watch.sh
S="$OPS/admin-bypass-watch.sh"
mkdir -p "$T/bin"; export PATH="$T/bin:$PATH"
export FAKE_SUITES="$T/suites.json"; echo '[]' > "$FAKE_SUITES"
cat > "$T/bin/gh" <<'EOS'
#!/usr/bin/env bash
case "$*" in
  *rule-suites*bypass*) [ -n "${FAKE_GH_FAIL:-}" ] && exit 1; cat "$FAKE_SUITES" ;;
  *"repo list"*) echo "Org/one"; echo "Org/two" ;;
  *) exit 1 ;;
esac
EOS
chmod +x "$T/bin/gh"
suite() { printf '[{"id":%s,"actor_name":"ahmad","ref":"refs/heads/main","after_sha":"abcdef0123456789","pushed_at":"2026-11-30T10:00:00Z","result":"bypass"}]' "$1" > "$FAKE_SUITES"; }
export ADMIN_BYPASS_REPOS="Org/one"

suite 11; bash "$S" >/dev/null 2>&1; rc=$?
ok "1 first run records the existing bypass without alerting" "$rc.$(notifies)" "0.0"
ok "1b the ledger has it" "$(grep -c '^Org/one	11	' "$OS_STATE_DIR/admin-bypass/log.tsv")" "1"

suite 12; bash "$S" >/dev/null 2>&1; rc=$?
ok "2 a NEW bypass alerts once" "$rc.$(notifies)" "0.1"
ok "2b alert names repo, actor and ref" "$(grep -c 'Org/one: ahmad bypassed on main (abcdef0123)' "$NOTIFY_LOG")" "1"
bash "$S" >/dev/null 2>&1
ok "3 the same bypass never alerts twice" "$(notifies)" "1"
ok "3b ledger holds both ids" "$(wc -l < "$OS_STATE_DIR/admin-bypass/log.tsv" | tr -d ' ')" "2"

echo '[]' > "$FAKE_SUITES"; bash "$S" >/dev/null 2>&1; ok "4 no bypass: quiet" "$(notifies)" "1"

: > "$NOTIFY_LOG"; FAKE_GH_FAIL=1 bash "$S" >/dev/null 2>&1; rc=$?
ok "5 unreadable API: exit 1 and one 'blind' alert" "$rc.$(grep -c 'blind' "$NOTIFY_LOG")" "1.1"
FAKE_GH_FAIL=1 bash "$S" >/dev/null 2>&1; ok "5b blind alert is once a day" "$(grep -c 'blind' "$NOTIFY_LOG")" "1"

# org discovery + alert-first
unset ADMIN_BYPASS_REPOS; rm -rf "$OS_STATE_DIR/admin-bypass"; : > "$NOTIFY_LOG"; suite 21
ADMIN_BYPASS_ALERT_FIRST=1 bash "$S" >/dev/null 2>&1
ok "6 repos come from the org list; ALERT_FIRST alerts on the first run, one batch naming both repos" "$(notifies).$(grep -c "Org/one: " "$NOTIFY_LOG").$(grep -c "Org/two: " "$NOTIFY_LOG")" "1.1.1"
ok "6b wiring: a plist runs it and the Mac-local list installs it" "$(grep -c 'admin-bypass-watch.sh' "$OPS_SRC/launchd/com.ebda.os.admin-bypass-watch.plist")$(grep -c '^admin-bypass-watch	' "$OPS_SRC/../launchd/mac-local.list")" "11"
# review HOLD fix: an id is SEEN only after notify.sh succeeded; a failed alert is retried
rm -rf "$OS_STATE_DIR/admin-bypass"; export ADMIN_BYPASS_REPOS="Org/one"; suite 31; bash "$S" >/dev/null 2>&1   # first run seeds 31 silently
suite 32; : > "$NOTIFY_LOG"; NOTIFY_FAIL=1 bash "$S" >/dev/null 2>&1; rc=$?
ok "7 notify fails: exit 1, the id is NOT marked seen, nothing in the ledger" "$rc.$(grep -c 'Org/one#32' "$OS_STATE_DIR/admin-bypass/seen").$(grep -c '	32	' "$OS_STATE_DIR/admin-bypass/log.tsv")" "1.0.0"
: > "$NOTIFY_LOG"; bash "$S" >/dev/null 2>&1; rc=$?
ok "7b the next run retries and alerts once" "$rc.$(notifies)" "0.1"
ok "7c now it is seen and in the ledger once" "$(grep -c 'Org/one#32' "$OS_STATE_DIR/admin-bypass/seen").$(grep -c '	32	' "$OS_STATE_DIR/admin-bypass/log.tsv")" "1.1"
bash "$S" >/dev/null 2>&1; ok "7d and never again" "$(notifies)" "1"
finish
