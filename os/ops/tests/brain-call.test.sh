#!/usr/bin/env bash
# brain_call with stubbed dig and curl, under `set -u`. No network. Run: bash os/ops/tests/brain-call.test.sh
# Linux bash 5 cannot show the empty-array failure; the static gate in lib/__tests__/empty-array-guard.test.sh holds that line.
set -uo pipefail
OPS="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { echo "PASS: $1"; pass=$((pass+1)); }
no() { echo "FAIL: $1"; fail=$((fail+1)); }
mkdir -p "$T/bin"
printf '#!/bin/sh\n[ -n "${DIG_ANSWER:-}" ] && echo "$DIG_ANSWER"\nexit 0\n' > "$T/bin/dig"
printf '#!/bin/sh\necho "$*"\n' > "$T/bin/curl"
chmod +x "$T/bin/dig" "$T/bin/curl"
printf 'OS_BRAIN_URL=https://brain.example.test\nINGEST_TOKEN=fake-token\n' > "$T/services.env"
call() { # call <dig answer>
  env -u OS_BRAIN_URL -u INGEST_TOKEN PATH="$T/bin:$PATH" DIG_ANSWER="$1" OS_SERVICES_ENV="$T/services.env" \
    bash -uc '. "$1"; brain_call GET /health' _ "$OPS/lib/brain-call.sh" 2>&1
}
out="$(call "")"; rc=$?
[ "$rc" = 0 ] && grep -qF 'https://brain.example.test/health' <<< "$out" && ! grep -qF -- '--resolve' <<< "$out" \
  && ok "no dig answer: the call is made without --resolve" || no "no dig answer (rc=$rc): $out"
out="$(call "192.0.2.1")"; rc=$?
[ "$rc" = 0 ] && grep -qF -- '--resolve brain.example.test:443:192.0.2.1' <<< "$out" && ok "a dig answer pins the address" || no "dig answer (rc=$rc): $out"
grep -qF 'fake-token' <<< "$out" && no "the token is in curl's arguments" || ok "the token never reaches curl's arguments"
echo "brain-call.test: $pass passed, $fail failed"; [ "$fail" = 0 ]
