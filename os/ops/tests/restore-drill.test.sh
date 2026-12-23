#!/usr/bin/env bash
# restore-drill.sh (ruling F-I6): not configured = exit 3 (never a pass); PASS only on exit 0 + "PASS" + no "FAIL"; the result is
# POSTed to the brain /drill with the bearer token; an unreachable brain exits 10; DRY_RUN posts nothing. curl is faked.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1; OPS="$(pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
_pass=0; _fail=0
pass() { echo "PASS: $1"; _pass=$((_pass+1)); }
fail() { echo "FAIL: $1"; _fail=$((_fail+1)); }
mkdir -p "$T/bin" "$T/home"
cat > "$T/bin/curl" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$T/curl.args"
[ -n "\${FAKE_CURL_FAIL:-}" ] && exit 22
for a in "\$@"; do case "\$a" in @*) cat "\${a#@}" >> "$T/curl.args";; esac; done
SH
chmod +x "$T/bin/curl"
run() { # cmd [extra env...]
  local cmd="$1"; shift
  : > "$T/curl.args"; : > "$T/curl.args"
  env HOME="$T/home" PATH="$T/bin:$PATH" EBDA_OS_LOCAL_ENV="$T/none.env" OS_SERVICES_ENV="$T/none" OS_BRAIN_URL=https://brain.test INGEST_TOKEN=tok OS_RESTORE_DRILL_CMD="$cmd" "$@" bash "$OPS/restore-drill.sh" >"$T/out" 2>&1
}
run "" ; rc=$?; env -u OS_RESTORE_DRILL_CMD HOME="$T/home" EBDA_OS_LOCAL_ENV="$T/none.env" OS_SERVICES_ENV="$T/none" bash "$OPS/restore-drill.sh" >"$T/out" 2>&1; rc=$?
{ [ "$rc" = 3 ] && grep -q "NOT CONFIGURED" "$T/out"; } && pass "no command configured -> exit 3, loud" || fail "unconfigured rc=$rc"
run 'echo restore ok; echo PASS'; rc=$?
{ [ "$rc" = 0 ] && grep -q '"result": "pass"' "$T/curl.args" && grep -q 'brain.test/drill' "$T/curl.args" && grep -q 'Authorization: Bearer tok' "$T/curl.args"; } && pass "PASS output -> posted as pass with the bearer token" || { fail "pass path rc=$rc"; cat "$T/out" "$T/curl.args" "$T/curl.args"; }
run 'echo restore ok'; rc=$?
{ [ "$rc" = 0 ] && grep -q '"result": "fail"' "$T/curl.args"; } && pass "exit 0 without the word PASS is a FAIL" || fail "no-PASS word"
run 'echo PASS; echo FAIL table x'; 
grep -q '"result": "fail"' "$T/curl.args" && pass "PASS and FAIL together is a FAIL" || fail "mixed output"
run 'echo PASS; exit 3'
grep -q '"result": "fail"' "$T/curl.args" && pass "non-zero exit is a FAIL even with PASS printed" || fail "exit code ignored"
run 'echo PASS' FAKE_CURL_FAIL=1; rc=$?
[ "$rc" = 10 ] && pass "unreachable brain -> exit 10 (result printed, not lost)" || fail "post failure rc=$rc"
run 'echo PASS' DRY_RUN=1; rc=$?
{ [ "$rc" = 0 ] && [ ! -s "$T/curl.args" ]; } && pass "DRY_RUN posts nothing" || fail "dry run posted"
# The last output survives in a private log, without customer data, so the next failure explains itself.
cat > "$T/bin/fake-drill" <<'SH'
#!/usr/bin/env bash
echo '[boot] start: wrangler dev'
echo '{"level":"info","msg":"order for buyer@example.test 01012345678"}'
echo 'FAIL  restore D1 locally (local D1 load failed: INSERT INTO customers VALUES (7, "Jane Buyer"))'
echo "FAIL  store 1111: foreign-key violations ([{\"phone\":\"+201012345678\",\"name\":\"Jane Buyer\"}])"
echo 'FAIL  products list (HTTP 500 for buyer@example.test 01012345678 منى)'
echo '  Jane Buyer, 12 Example Street'
echo 'Error: keychain item ebda-db-backup-age-key not found'
echo 'DRILL FAIL  backup day 2026-01-01'
exit 1
SH
chmod +x "$T/bin/fake-drill"
LOG="$T/home/Library/Logs/ebda-os-restore-drill.last.log"
run fake-drill
{ [ -f "$LOG" ] && grep -q 'FAIL  restore D1 locally' "$LOG" && grep -q 'keychain item ebda-db-backup-age-key not found' "$LOG" && grep -q 'DRILL FAIL' "$LOG" && grep -q 'exit 1' "$LOG"; } \
  && pass "last output kept in the log: check names, error line, exit code" || { fail "no useful log"; cat "$LOG" 2>/dev/null; }
[ "$(ls -l "$LOG" 2>/dev/null | cut -c1-10)" = "-rw-------" ] && pass "log is private (0600)" || fail "log mode"
{ [ -f "$LOG" ] && ! grep -qE 'buyer@|01012345678|201012345678|Jane|Example Street|منى' "$LOG"; } && pass "log holds no customer data" || { fail "customer data in the log"; cat "$LOG" 2>/dev/null; }
{ grep -q 'DRILL FAIL' "$T/curl.args" && ! grep -qE 'buyer@|01012345678|201012345678|Jane|Example Street' "$T/curl.args"; } && pass "note posted to the brain holds no customer data" || fail "customer data in the posted note"
run 'echo "[boot] FAILED: wrangler dev logged a fatal boot error: \"Build failed\"; wrangler log tail: Jane Buyer"; exit 1'
{ grep -q 'fatal boot error: Build failed' "$LOG" && ! grep -q 'Jane' "$LOG"; } && pass "the fixed boot-failure reasons stay readable" || { fail "boot reason masked"; cat "$LOG"; }
run 'no-such-program-xyz'
grep -q 'no-such-program-xyz: command not found' "$LOG" && pass "a shell failure leaves its reason" || { fail "shell failure reason lost"; cat "$LOG"; }
run 'echo "PASS  all tables"'
{ grep -q '^PASS' "$LOG" && ! grep -q 'DRILL FAIL' "$LOG"; } && pass "log holds only the last run" || fail "log not replaced"
run 'echo nothing the filter keeps' >"$T/out" 2>&1
{ grep -q '^exit 0' "$LOG" && ! grep -q 'could not write' "$T/out"; } && pass "no line to keep is not a write error" || { fail "empty filter reported as a write error"; cat "$T/out"; }
echo "── $_pass passed, $_fail failed ──"
[ "$_fail" -eq 0 ]
