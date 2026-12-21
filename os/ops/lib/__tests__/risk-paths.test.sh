#!/usr/bin/env bash
# Test for lib/risk-paths.sh. Run: bash os/ops/lib/__tests__/risk-paths.test.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
. "$HERE/risk-paths.sh"
fail=0; n=0
must_hit() { n=$((n + 1)); risk_path_hit "$1" || { echo "FAIL (should be risky): $1"; fail=$((fail + 1)); }; }
must_miss() { n=$((n + 1)); risk_path_hit "$1" && { echo "FAIL (should be plain): $1"; fail=$((fail + 1)); }; }

# money
must_hit apps/api/src/services/billing/sweep.ts
must_hit apps/api/src/lib/order-refunds.ts
must_hit apps/api/src/routes/payment.routes.ts
must_hit packages/shared/src/money-format.ts
must_hit packages/repo/src/do/payments-do.ts
# auth
must_hit apps/accounts/src/login.tsx
must_hit apps/api/src/middleware/rbac.ts
must_hit apps/api/src/mcp/store-auth.ts
# migrations
must_hit apps/api/migrations/0042_add_col.sql
must_hit packages/repo/migration/x.sql
must_hit db/schema.sql
# workflows / CI / deploy config
must_hit .github/workflows/ci.yml
must_hit apps/web/wrangler.jsonc
must_hit scripts/ci/merge-gate.sh
must_hit .github/CODEOWNERS
must_hit os/config/action-table.json
# real store files the first list missed (review of 2026-12-22)
must_hit apps/api/src/services/order-pricing.ts
must_hit apps/api/src/services/order-tax.ts
must_hit apps/api/src/services/cart-pricing.ts
must_hit apps/api/src/lib/sellable-price.ts
must_hit apps/api/src/services/coupon-usage.ts
must_hit apps/api/src/lib/accounting/x.ts
must_hit apps/api/src/services/accounting/reports.ts
must_hit apps/api/src/routes/order.routes.ts
must_hit apps/api/src/routes/coupon.routes.ts
must_hit apps/api/src/routes/tax.routes.ts
must_hit apps/api/src/routes/return.routes.ts
must_hit packages/repo/src/do/cod-settlement.ts
# the gate and approval tooling itself (foundation)
must_hit os/ops/merge-gate.sh
must_hit os/ops/lib/merge_gate.py
must_hit os/ops/stamp-carry.sh
must_hit os/ops/lib/risk-paths.list
must_hit ops/merge-gate.sh
must_hit ci/ai-review/review.mjs
# what the assistant may do, and the tests and settings that hold the guards' floors
must_hit capabilities/catalog.json
must_hit packages/x/capabilities/store.json
must_hit tests/unit/guard-floor.txt
must_hit test/ai-review.test.ts
must_hit apps/api/src/__tests__/x.ts
must_hit apps/web/src/Button.test.tsx
must_hit e2e/first-shop.spec.ts
must_hit vitest.config.ts
must_hit rules.yaml
must_hit .gitleaks.toml
# dependencies: a delta there ships code nobody read
must_hit package.json
must_hit apps/api/package.json
must_hit package-lock.json
# plain files stay plain
must_miss apps/web/src/components/Button.tsx
must_miss docs/plans/2026-12-22-x.md
must_miss README.md
must_miss apps/api/src/services/catalog.service.ts
must_miss apps/web/src/i18n/ar.json
must_miss apps/api/src/lib/order-refunds-copy.txt.md.bak.keep   # not the money file (no .ts suffix match)
# empty input is not a hit
n=$((n + 1)); risk_path_hit "" && { echo "FAIL (empty)"; fail=$((fail + 1)); }
# a missing list fails closed
n=$((n + 1)); RISK_PATHS_LIST=/nonexistent risk_path_hit README.md || { echo "FAIL (missing list must fail closed)"; fail=$((fail + 1)); }
# an empty list and a list with a broken regex fail closed too
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
printf '# only a comment\n' > "$T/empty.list"; printf '(\n' > "$T/broken.list"
n=$((n + 1)); RISK_PATHS_LIST="$T/empty.list" risk_path_hit README.md || { echo "FAIL (empty list must fail closed)"; fail=$((fail + 1)); }
n=$((n + 1)); RISK_PATHS_LIST="$T/broken.list" risk_path_hit README.md 2>/dev/null || { echo "FAIL (broken regex must fail closed)"; fail=$((fail + 1)); }
# CLI exit codes
n=$((n + 1)); bash "$HERE/risk-paths.sh" README.md >/dev/null || { echo "FAIL (cli plain exit)"; fail=$((fail + 1)); }
n=$((n + 1)); bash "$HERE/risk-paths.sh" README.md .github/x.yml >/dev/null && { echo "FAIL (cli risky exit)"; fail=$((fail + 1)); }

if [ "$fail" -eq 0 ]; then echo "risk-paths.test: PASS ($n checks)"; else echo "risk-paths.test: FAIL ($fail of $n)"; exit 1; fi
