#!/usr/bin/env bash
# Fails when a tracked file outside docs/history/ still carries a predecessor-business string.
# Exempt: docs/history/, the plan that lists the strings by necessity, git-ignored scratch (.superpowers/), this test.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RE='ForceAI-KW|force-ai-foundation|Force-AI/internal-projects|forceai\.|com\.forceai|ff6e01|#ff6e01|Kuwait|KWD|MyFatoorah|aladiyat|rayanah|om-hassan|da-gusto|fca-kuwait|salam-hydraulic'
if git rev-parse --git-dir >/dev/null 2>&1; then
  files=$( { git ls-files; git ls-files --others --exclude-standard; } | sort -u )
else
  files=$(find . -type f -not -path './.git/*' -not -path './node_modules/*' | sed 's|^\./||')
fi
RE2='forceai[-_.]|\b(fwb|wbs)\b|force-website-builder|whatsapp-bulk-sender|gcc-horse-market|horse-market|work-wise|legende|olounge|beethoven|al[-_]?assriya|wady|pecan+bee|forcemedia|force_app|force-ai\.co'
RE_CI='\bforce[-_ ]?ai'
RE_NEON='neon'  # F-I11: Ebda has no Neon; Force/client database targets never ship in os/ (covers neonctl, neondb_owner, OS_NEON_ORG)
hits=$(printf '%s\n' "$files" \
  | grep -vE '^(docs/history/|\.superpowers/|node_modules/|\.git/|docs/plans/done/2026-11-05-foundation-takeover\.md$|os/tests/no-force-strings\.test\.sh$|os/ops/force-purge-check\.sh$|os/tests/force-purge-check\.test\.sh$)' \
  | while IFS= read -r f; do
    [ -f "$f" ] || continue
    # A lock file's integrity hash is random base64 and can contain a guarded word by chance: blank those lines only (line numbers stay).
    # Every other line of a lock file (names, resolved urls) and every integrity-shaped line in any other file is still scanned.
    src="$f"; tmp=""
    case "$f" in package-lock.json|*/package-lock.json)
      tmp=$(mktemp); sed -E 's/^[[:space:]]*"integrity": "sha[0-9]+-[A-Za-z0-9+\/]+=*",?$//' < "$f" > "$tmp"; src="$tmp" ;; esac
    { grep -InE "$RE" -- "$src" 2>/dev/null; grep -InEi "$RE2|$RE_CI" -- "$src" 2>/dev/null; if [ "${f#os/}" != "$f" ]; then grep -InEi "$RE_NEON" -- "$src" 2>/dev/null; fi; } | sort -u | sed "s|^|$f:|"
    [ -z "$tmp" ] || rm -f "$tmp"
  done)
if [ -n "$hits" ]; then
  echo "FAIL: predecessor strings found outside docs/history/:"
  printf '%s\n' "$hits"
  echo "($(printf '%s\n' "$hits" | wc -l | tr -d ' ') hits)"
  exit 1
fi
# .superpowers/ is the controller's scratch (reviews, reports, diffs, the SDD ledger) and is exempt above ONLY because it is not part of the repo:
# nothing under it may be tracked, or the exemption becomes a hole that carries predecessor names into main.
if git rev-parse --git-dir >/dev/null 2>&1 && [ -n "$(git ls-files .superpowers)" ]; then
  echo "FAIL: tracked files under .superpowers/ (scratch must stay untracked and git-ignored):"
  git ls-files .superpowers
  exit 1
fi
echo "PASS: no predecessor strings outside docs/history/ (and nothing tracked under .superpowers/)"
