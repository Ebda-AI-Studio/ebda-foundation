#!/usr/bin/env bash
# pr-chain.sh (FLOW-OPT-1 parts 3-4): fails CLOSED before any review (red, pending, zero checks, gh error); one chain per
# PR; an APPROVE is reused only for the same head. Stub gh + stub review/gate; nothing touches GitHub.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; CH="$ROOT/os/ops/pr-chain.sh"
p=0; f=0; ok(){ echo "PASS: $1"; p=$((p+1)); }; no(){ echo "FAIL: $1"; f=$((f+1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT; mkdir -p "$T/bin" "$T/repo" "$T/out"
cat > "$T/bin/gh" <<'STUB'
#!/bin/bash
case "$1 $2" in
  "pr view") case " $* " in *headRefOid*) cat "$T/head";; *state*) echo MERGED;; esac ;;
  "pr checks") case " $* " in *--watch*) exit 0;; esac
    [ -f "$T/gherr" ] && exit 1
    [ -s "$T/ci" ] && printf 'unit\t%s\n' "$(cat "$T/ci")"; printf 'AI review\tfail\n' ;;
esac
exit 0
STUB
chmod +x "$T/bin/gh"
printf '#!/bin/sh\necho reviewed >> "%s/review.calls"; echo "posted APPROVE"\n' "$T" > "$T/bin/rev"; chmod +x "$T/bin/rev"
printf '#!/bin/sh\necho "$@" >> "%s/gate.calls"\n' "$T" > "$T/bin/gate"; chmod +x "$T/bin/gate"
run() {
  env T="$T" PATH="$T/bin:/usr/bin:/bin" HOME="$T" CHAIN_REPO=o/r CHAIN_DIR="$T/repo" CHAIN_OUT="$T/out" \
    REVIEW_CMD="$T/bin/rev" GATE_CMD="$T/bin/gate" CHAIN_POLL_SECONDS=0 bash "$CH" 7 "$@" 2>&1
}
reset() { : > "$T/review.calls"; : > "$T/gate.calls"; }
echo aaa > "$T/head"
reset; echo fail > "$T/ci"; out="$(run)"; rc=$?
grep -q "STOP: checks not green" <<<"$out" && [ ! -s "$T/review.calls" ] && [ "$rc" = 3 ] && ok "red CI stops before any review (exit 3)" || no "red: rc=$rc $out"
reset; echo pending > "$T/ci"; out="$(run)"
grep -q "STOP: checks not green" <<<"$out" && [ ! -s "$T/review.calls" ] && ok "a still-pending check stops (fails closed)" || no "pending: $out"
reset; touch "$T/gherr"; out="$(run)"; rm -f "$T/gherr"
grep -q "could not read the checks" <<<"$out" && [ ! -s "$T/review.calls" ] && ok "a gh error stops (fails closed)" || no "gh error: $out"
reset; echo pass > "$T/ci"; out="$(run)"; rc=$?
grep -q "final=MERGED" <<<"$out" && [ -s "$T/review.calls" ] && grep -q "7 aaa" "$T/gate.calls" && [ "$rc" = 0 ] && ok "green CI (AI review row ignored): review then gate at the same head" || no "green: rc=$rc $out"
reset; out="$(run --reuse-review)"
grep -q "reusing APPROVE" <<<"$out" && [ ! -s "$T/review.calls" ] && ok "--reuse-review reuses an APPROVE recorded for the same head" || no "reuse: $out"
reset; echo bbb > "$T/head"; out="$(run --reuse-review)"
[ -s "$T/review.calls" ] && ok "--reuse-review on a NEW head runs a fresh review" || no "stale approve reused: $out"
reset; mkdir "$T/out/chain-7.lock"; out="$(run)"; rc=$?; rmdir "$T/out/chain-7.lock"
grep -q "another chain is running" <<<"$out" && [ "$rc" = 3 ] && ok "one chain per PR (lock, exit 3)" || no "second chain ran: $out"
out="$(env PATH="$T/bin:/usr/bin:/bin" bash "$CH" 7 2>&1)"; rc=$?
[ "$rc" = 2 ] && grep -q "set CHAIN_REPO and CHAIN_DIR" <<<"$out" && ok "no wiring = exit 2 (no built-in repo identity)" || no "wiring: rc=$rc $out"
echo "pr-chain: $p passed, $f failed"; [ "$f" -eq 0 ]
