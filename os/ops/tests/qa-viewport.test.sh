#!/usr/bin/env bash
# qa-viewport tests (PHONE-WIDTH-TOOL-1216): the host allow-list refuses, the args parse, --out / --state stay in their roots, nothing
# is ever opened by --check-only. The real browser run is skipped unless QA_VIEWPORT_BROWSER=1 (CI has no Chromium).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1; OPS="$(pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
_pass=0; _fail=0
pass() { echo "PASS: $1"; _pass=$((_pass+1)); }
fail() { echo "FAIL: $1"; _fail=$((_fail+1)); }
mkdir -p "$T/out" "$T/state"
echo '{"cookies":[],"origins":[]}' > "$T/state/login.json"
echo '{}' > "$T/elsewhere.json"
export QA_VIEWPORT_OUT_ROOTS="$T/out" QA_VIEWPORT_STATE_ROOT="$T/state"
Q="$OPS/qa-viewport.sh"

ok()      { local label="$1"; shift; local o; o="$(bash "$Q" "$@" --check-only 2>&1)"; rc=$?; [ "$rc" = 0 ] && pass "$label" || { fail "$label (rc=$rc: $o)"; }; }
refused() { local label="$1"; shift; local o; o="$(bash "$Q" "$@" --check-only 2>&1)"; rc=$?; { [ "$rc" = 2 ] && grep -q 'refused' <<<"$o"; } && pass "$label" || fail "$label (rc=$rc: $o)"; }

# --- host allow-list: allowed
ok "ebda.app"                  --url https://ebda.app/ --out "$T/out"
ok "a subdomain of ebda.app"   --url https://admin.ebda.app/stores --out "$T/out"
ok "a storefront on myebda.com" --url https://amelia.myebda.com/products/x?y=1 --out "$T/out"
ok "ameliaaurum.com"           --url https://ameliaaurum.com/ --out "$T/out"
# --- host allow-list: refused
refused "another site"                 --url https://example.com/ --out "$T/out"
refused "a look-alike suffix"          --url https://evilebda.app/ --out "$T/out"
refused "the allowed name as a prefix" --url https://ebda.app.evil.com/ --out "$T/out"
refused "the allowed name in the path" --url https://evil.com/ebda.app --out "$T/out"
refused "credentials in the URL"       --url https://user:pw@ebda.app/ --out "$T/out"
refused "a port"                       --url https://ebda.app:8443/ --out "$T/out"
refused "http"                         --url http://ebda.app/ --out "$T/out"
refused "a file URL"                   --url file:///etc/passwd --out "$T/out"
refused "localhost"                    --url https://localhost/ --out "$T/out"
refused "a bare IP"                    --url https://127.0.0.1/ --out "$T/out"
refused "not a URL"                    --url nonsense --out "$T/out"

# --- args
refused "no --url"            --out "$T/out"
refused "no --out"            --url https://ebda.app/
refused "unknown option"      --url https://ebda.app/ --out "$T/out" --evil 1
# --- --cart-product: the QA store only, a plain product path only
ok      "cart product on the QA store"       --url https://ameliaaurum.com/ --out "$T/out" --cart-product /products/gold-ring
ok      "cart product on the QA myebda host" --url https://ameliaaurum.myebda.com/ --out "$T/out" --cart-product /products/gold-ring
ok      "cart product with a language prefix and an Arabic slug" --url https://ameliaaurum.com/ --out "$T/out" --cart-product "/ar/products/qa-منتج-اختبار"
refused "cart product with an encoded .."    --url https://ameliaaurum.com/ --out "$T/out" --cart-product "/ar/products/%2e%2e/x"
refused "cart product on another storefront" --url https://amelia.myebda.com/ --out "$T/out" --cart-product /products/x
refused "cart product on ebda.app"           --url https://ebda.app/ --out "$T/out" --cart-product /products/x
refused "cart product with a full URL"       --url https://ameliaaurum.com/ --out "$T/out" --cart-product https://ameliaaurum.com/products/x
refused "cart product with a query"          --url https://ameliaaurum.com/ --out "$T/out" --cart-product "/products/x?a=1"
refused "cart product with .."               --url https://ameliaaurum.com/ --out "$T/out" --cart-product /../checkout
refused "stray positional"    --url https://ebda.app/ --out "$T/out" extra
refused "option twice"        --url https://ebda.app/ --url https://ebda.app/x --out "$T/out"
refused "missing value"       --url https://ebda.app/ --out
refused "width too small"     --url https://ebda.app/ --out "$T/out" --width 100
refused "width not a number"  --url https://ebda.app/ --out "$T/out" --width wide
refused "bad language"        --url https://ebda.app/ --out "$T/out" --lang fr
j="$(bash "$Q" --url https://amelia.myebda.com/ --out "$T/out" --check-only 2>&1)"
{ grep -q '"width":390' <<<"$j" && grep -q '"lang":"en"' <<<"$j" && grep -q '"host":"amelia.myebda.com"' <<<"$j"; } && pass "defaults: width 390, lang en" || fail "defaults ($j)"
j="$(bash "$Q" --url https://amelia.myebda.com/ --out "$T/out" --width 360 --lang ar --check-only 2>&1)"
{ grep -q '"width":360' <<<"$j" && grep -q '"lang":"ar"' <<<"$j"; } && pass "--width and --lang are read" || fail "width/lang ($j)"

# --- --out and --state stay in their roots
refused "--out outside the scratchpad"   --url https://ebda.app/ --out /etc
refused "--out in the home directory"    --url https://ebda.app/ --out "$HOME/qa"
refused "--out that climbs out"          --url https://ebda.app/ --out "$T/out/../.."
ok "--out in a new subdirectory"         --url https://ebda.app/ --out "$T/out/new/sub"
ok "--state under the state root"        --url https://ebda.app/ --out "$T/out" --state "$T/state/login.json"
refused "--state elsewhere"              --url https://ebda.app/ --out "$T/out" --state "$T/elsewhere.json"
refused "--state that climbs out"        --url https://ebda.app/ --out "$T/out" --state "$T/state/../elsewhere.json"
refused "--state that does not exist"    --url https://ebda.app/ --out "$T/out" --state "$T/state/none.json"

# --- --check-only opens nothing and writes nothing
[ -z "$(ls -A "$T/out" | grep -v '^new$')" ] && pass "--check-only wrote no report" || fail "--check-only wrote files"

# --- the measuring function, on a fake DOM-free call: exported and a function
node --input-type=module -e "import('$OPS/qa-viewport.mjs').then(m=>{if(typeof m.measurePage!=='function'||!m.hostAllowed('x.ebda.app')||m.hostAllowed('ebda.app.evil.com'))process.exit(1)})" && pass "module exports measurePage and hostAllowed" || fail "module exports"

# --- the redirect rule (no browser) and, with QA_VIEWPORT_BROWSER=1, the overflow self-check on a fixture wider than 390
o="$(node "$OPS/tests/qa-viewport.test.mjs" 2>&1)"; rc=$?
[ "$rc" = 0 ] && pass "qa-viewport.test.mjs (redirect rule; overflow fixture when the browser is on)" || fail "qa-viewport.test.mjs (rc=$rc: $o)"

# --- the real browser run (needs Chromium + network): skipped in CI
if [ "${QA_VIEWPORT_BROWSER:-0}" = 1 ]; then
  o="$(bash "$Q" --url https://ebda.app/ --out "$T/out" --width 390 2>&1)"; rc=$?
  { [ "$rc" = 0 ] && ls "$T"/out/qa-viewport-ebda.app-390-en-*.png >/dev/null 2>&1 && ls "$T"/out/qa-viewport-ebda.app-390-en-*.json >/dev/null 2>&1; } && pass "browser run wrote a PNG and a JSON report" || fail "browser run (rc=$rc: $o)"
else
  echo "SKIP: browser run (set QA_VIEWPORT_BROWSER=1 with Chromium and network)"
fi

echo "---"; echo "pass=$_pass fail=$_fail"
[ "$_fail" = 0 ]
