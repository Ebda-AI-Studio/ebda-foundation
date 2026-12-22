#!/usr/bin/env bash
# token-scope-audit.sh - does any agent-reachable place hold a production WRITE credential? (canon D02-013, constitution rule 10: no agent or script
# holds a production write key; production changes only via the merge gate + deploy job.) Read-only: it never writes to Cloudflare, Paymob or Meta.
#
# Scans, for credential NAMES (values are never printed, logged or put in argv):
#   - ~/Library/LaunchAgents/*.plist  EnvironmentVariables        (TSA_LAUNCHAGENTS_DIR)
#   - ~/.claude/settings.json         env  (+ permissions.allow for wrangler)   (TSA_CLAUDE_SETTINGS)
#   - shell profiles ~/.zshrc ~/.zprofile ~/.zshenv ~/.bash_profile ~/.bashrc ~/.profile and the agent env files
#     ~/.hermes/.env ~/.ebda-os.local.env                                                        (TSA_PROFILES, colon separated)
#   - this process's own environment
# Providers: Cloudflare (CLOUDFLARE_*/CF_* token or key), Paymob, Kashier/Fawry/InstaPay/Stripe, Meta/WhatsApp (*TOKEN / *SECRET).
# A Cloudflare token is classified by a READ-ONLY API call (GET /user/tokens/verify, then GET /user/tokens/<id> for its policies; set
# CF_TOKEN_AUDIT_TOKEN to a separate token holding "API Tokens: Read" when the audited tokens cannot read their own policies). Any permission group
# named *Write* or *Edit* is a WRITE finding. Other providers have no read-only probe: any non-public key/secret/token there is a WRITE finding
# (names with PUBLIC / PUBLISHABLE are not credentials). A name is a claim, not evidence: a token that cannot be classified is UNVERIFIED, not OK.
# The wrangler OAuth login is read with `wrangler whoami` (TSA_WRANGLER, default the wrangler on PATH, never npx): a `(write)` scope is a WRITE finding.
#
# Usage: token-scope-audit.sh [--notify]
#   exit 0 = nothing agent-reachable can write   exit 1 = at least one WRITE finding   exit 2 = no WRITE but something could not be classified
#   --notify sends ONE Telegram per day per distinct finding set (notify.sh; names only).
# Env: TSA_CF_API (default https://api.cloudflare.com/client/v4), OS_STATE_DIR.
set -uo pipefail
NOTIFY=0
for a in "$@"; do case "$a" in --notify) NOTIFY=1 ;; *) echo "token-scope-audit: unknown argument $a" >&2; exit 2 ;; esac; done
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$(mktemp)"; trap 'rm -f "$OUT"' EXIT
python3 -I - > "$OUT" <<'PY'
import glob, hashlib, json, os, plistlib, re, shlex, subprocess, sys

home = os.path.expanduser("~")
CF_API = os.environ.get("TSA_CF_API", "https://api.cloudflare.com/client/v4").rstrip("/")
PROVIDERS = [
    ("cloudflare", re.compile(r"^(CLOUDFLARE|CF)_[A-Z0-9_]*(TOKEN|KEY)[A-Z0-9_]*$")),
    ("paymob", re.compile(r"^PAYMOB_[A-Z0-9_]*(KEY|SECRET|TOKEN|HMAC)[A-Z0-9_]*$")),
    ("payment", re.compile(r"^(KASHIER|FAWRY|INSTAPAY|STRIPE)_[A-Z0-9_]*(KEY|SECRET|TOKEN)[A-Z0-9_]*$")),
    ("meta", re.compile(r"^(META|WHATSAPP|WA|FB|FACEBOOK|GRAPH|INSTAGRAM)_[A-Z0-9_]*(TOKEN|SECRET)[A-Z0-9_]*$")),
]
PUBLIC = re.compile(r"PUBLIC|PUBLISHABLE")
findings = []  # (level, text)
def add(level, text):
    findings.append((level, text))

def provider_of(name):
    for p, rx in PROVIDERS:
        if rx.match(name):
            return p
    return None

entries = []  # (where, name, value or None)
def take(where, name, value):
    if provider_of(name) is None:
        return
    v = (value or "").strip().strip("\"\x27")
    if v == "":
        return
    entries.append((where, name, None if v.startswith(("$(", "`")) or v.startswith("$") else v))

for f in sorted(glob.glob(os.path.join(os.environ.get("TSA_LAUNCHAGENTS_DIR", os.path.join(home, "Library/LaunchAgents")), "*.plist"))):
    try:
        env = (plistlib.load(open(f, "rb")).get("EnvironmentVariables") or {})
    except Exception:
        add("UNVERIFIED", "plist unreadable: %s" % f)
        continue
    for k, v in env.items():
        take("launchd:%s" % os.path.basename(f), k, str(v))

settings = os.environ.get("TSA_CLAUDE_SETTINGS", os.path.join(home, ".claude/settings.json"))
allow_wrangler = False
try:
    s = json.load(open(settings))
    for k, v in (s.get("env") or {}).items():
        take("claude-settings:env", k, str(v))
    allow = (s.get("permissions") or {}).get("allow") or []
    allow_wrangler = any(re.match(r"^Bash\((npx )?wrangler\b", a) for a in allow if isinstance(a, str))
except FileNotFoundError:
    pass
except Exception:
    add("UNVERIFIED", "settings.json unreadable: %s" % settings)

profiles = os.environ.get("TSA_PROFILES")
# the shell profiles, plus the env files a long-running agent loads (the Telegram agent's and the OS's own)
profiles = profiles.split(":") if profiles is not None else [os.path.join(home, n) for n in (".zshrc", ".zprofile", ".zshenv", ".bash_profile", ".bashrc", ".profile", ".hermes/.env", ".ebda-os.local.env")]
for pf in profiles:
    try:
        lines = open(pf, errors="replace").read().splitlines()
    except OSError:
        continue
    for i, line in enumerate(lines, 1):
        m = re.match(r"^\s*(?:export\s+)?([A-Z][A-Z0-9_]*)=(.*)$", line)
        if m and not line.lstrip().startswith("#"):
            take("profile:%s:%d" % (os.path.basename(pf), i), m.group(1), m.group(2))

for k, v in os.environ.items():
    take("process-env", k, v)

def cf_get(token, path):
    """Read-only GET; the token goes to curl on stdin, never argv. Returns parsed JSON or None."""
    cfg = 'header = "Authorization: Bearer %s"\n' % token
    try:
        r = subprocess.run(["curl", "-sS", "-m", "20", "-K", "-", CF_API + path], input=cfg, capture_output=True, text=True, timeout=30)
        return json.loads(r.stdout) if r.returncode == 0 else None
    except Exception:
        return None

audit_token = os.environ.get("CF_TOKEN_AUDIT_TOKEN")
cache = {}
def classify_cf(value):
    key = hashlib.sha256(value.encode()).hexdigest()
    if key in cache:
        return cache[key]
    res = ("UNVERIFIED", "Cloudflare API unreachable or answer unparsable")
    ver = cf_get(value, "/user/tokens/verify")
    if ver is not None:
        if not ver.get("success"):
            res = ("OK", "token not accepted by Cloudflare (invalid or revoked): not a live credential")
        else:
            r = ver.get("result") or {}
            if r.get("status") not in (None, "active"):
                res = ("OK", "token status %s: not live" % r.get("status"))
            else:
                pol = cf_get(audit_token or value, "/user/tokens/%s" % r.get("id", ""))
                if not pol or not pol.get("success"):
                    res = ("UNVERIFIED", "live token whose policies cannot be read (give the audit a token with API Tokens: Read in CF_TOKEN_AUDIT_TOKEN, or check the dashboard)")
                else:
                    groups = [g.get("name", "") for p in (pol.get("result") or {}).get("policies", []) if p.get("effect", "allow") == "allow" for g in p.get("permission_groups", [])]
                    writes = [g for g in groups if re.search(r"\b(write|edit)\b", g, re.I)]
                    if not groups:
                        res = ("UNVERIFIED", "live token with no readable permission groups")
                    elif writes:
                        res = ("WRITE", "live token can write: %s" % ", ".join(sorted(set(writes))[:6]))
                    else:
                        res = ("OK", "live token, read-only: %s" % ", ".join(sorted(set(groups))[:6]))
    cache[key] = res
    return res

for where, name, value in entries:
    prov = provider_of(name)
    tag = "%s %s in %s" % (prov, name, where)
    if PUBLIC.search(name):
        add("OK", "%s (public/publishable, not a credential)" % tag)
    elif prov == "cloudflare":
        if value is None:
            add("UNVERIFIED", "%s (value comes from a command or reference: cannot classify)" % tag)
        else:
            lvl, why = classify_cf(value)
            add(lvl, "%s (%s)" % (tag, why))
    else:
        add("WRITE", "%s (no read-only probe for %s: a key/secret/token here is treated as write-capable)" % (tag, prov))

wr = os.environ.get("TSA_WRANGLER") or ""
if not wr:
    for d in os.environ.get("PATH", "").split(":"):
        if d and os.access(os.path.join(d, "wrangler"), os.X_OK):
            wr = os.path.join(d, "wrangler")
            break
if wr:
    try:
        r = subprocess.run(shlex.split(wr) + ["whoami"], capture_output=True, text=True, timeout=30)
        scopes = re.findall(r"^\W*([A-Za-z0-9_ .:-]+?)\s*\((write|edit)\)", r.stdout, re.M | re.I)
        if scopes:
            add("WRITE", "wrangler OAuth login holds write scopes: %s%s" % (", ".join(sorted({s[0].strip() for s in scopes})[:8]), " (and `Bash(npx wrangler:*)` is allow-listed for agents)" if allow_wrangler else ""))
        elif r.returncode != 0 or not re.search(r"scope|permission", r.stdout, re.I):
            add("OK", "wrangler: no readable OAuth login")
        else:
            add("OK", "wrangler OAuth login: no write scopes listed")
    except Exception:
        add("UNVERIFIED", "wrangler whoami failed to run")
elif allow_wrangler:
    add("UNVERIFIED", "`Bash(npx wrangler:*)` is allow-listed for agents but no wrangler binary was found to read its login scopes")
else:
    add("OK", "wrangler not installed: OAuth scopes not applicable")

for lvl, text in findings:
    print("%s\t%s" % (lvl, text))
PY
rc=$?
if [ "$rc" != 0 ]; then echo "token-scope-audit: scanner crashed (exit $rc)" >&2; exit 2; fi
W=0; U=0
while IFS=$'\t' read -r lvl text; do
  printf '%-10s %s\n' "$lvl" "$text"
  case "$lvl" in WRITE) W=$((W + 1)) ;; UNVERIFIED) U=$((U + 1)) ;; esac
done < "$OUT"
echo "token-scope-audit: $W write finding(s), $U unverified"
code=0; [ "$U" -gt 0 ] && code=2; [ "$W" -gt 0 ] && code=1
if [ "$NOTIFY" = 1 ] && [ "$code" != 0 ]; then
  STATE="${OS_STATE_DIR:-$HOME/.whisky-os-state}/token-scope-audit"; mkdir -p "$STATE" 2>/dev/null
  sig="$(grep -E '^(WRITE|UNVERIFIED)' "$OUT" | cksum | cut -d' ' -f1)"; stamp="$STATE/notified-$(date +%Y-%m-%d)-$sig"
  if [ ! -e "$stamp" ]; then
    msg="$(grep -E '^(WRITE|UNVERIFIED)' "$OUT" | cut -c1-160 | head -8)"
    if "$HERE/notify.sh" "Agent-reachable production credential" "$msg" "Canon D02-013: no agent holds a prod write key. Values are never printed; names and files only."; then : > "$stamp"; fi
  fi
fi
exit "$code"
