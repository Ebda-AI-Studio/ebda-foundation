#!/usr/bin/env bash
# token-scope-audit (canon D02-013): exit 1 on a fixture with a write credential, 0 on a read-only one, 2 when something cannot be classified;
# values are never printed and never reach curl's argv. curl, wrangler and notify.sh are stubs; every case runs under `env -i` in a temp HOME.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; SCRIPT="$HERE/../token-scope-audit.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1 - got '$2' want '$3'"; fail=$((fail+1)); fi; }
SECRET="cfSENTINEL0123456789abcdefSECRETVALUE"

mk() { # mk <case>: fresh HOME with stubs; sets H B (home, bin)
  H="$T/$1/home"; B="$T/$1/bin"; mkdir -p "$H/Library/LaunchAgents" "$H/.claude" "$B"
  # curl stub: records argv; verify -> id; /user/tokens/<id> -> policies from $X_PERMS ("w" write, "r" read, "none", "denied"); X_NET=down fails
  cat > "$B/curl" <<'STUB'
#!/bin/bash
echo "$*" >> "$X_LOG"
cat > /dev/null
[ "${X_NET:-up}" = down ] && exit 7
case "$*" in
  */user/tokens/verify*) case "${X_VERIFY:-ok}" in ok) echo '{"success":true,"result":{"id":"tok123","status":"active"}}';; bad) echo '{"success":false,"errors":[{"code":1000}]}';; esac;;
  */user/tokens/tok123*) case "${X_PERMS:-r}" in
      w) echo '{"success":true,"result":{"policies":[{"effect":"allow","permission_groups":[{"name":"Workers Scripts Write"},{"name":"D1 Write"},{"name":"Zone Read"}]}]}}';;
      r) echo '{"success":true,"result":{"policies":[{"effect":"allow","permission_groups":[{"name":"Workers Scripts Read"},{"name":"D1 Read"}]}]}}';;
      none) echo '{"success":true,"result":{"policies":[]}}';;
      denied) echo '{"success":false,"errors":[{"code":9109}]}';; esac;;
esac
STUB
  chmod +x "$B/curl"; : > "$T/$1/curl.log"
}
run() { # run <case> [extra env...]; stdout+stderr to $T/<case>/out, prints exit code
  local c="$1"; shift
  env -i HOME="$H" PATH="$B:/usr/bin:/bin" TSA_LAUNCHAGENTS_DIR="$H/Library/LaunchAgents" TSA_CLAUDE_SETTINGS="$H/.claude/settings.json" TSA_PROFILES="$H/.zshrc" \
    X_LOG="$T/$c/curl.log" OS_STATE_DIR="$T/$c/state" "$@" bash "$SCRIPT" ${ARGS:-} > "$T/$c/out" 2>&1; echo $?
}
plist() { cat > "$H/Library/LaunchAgents/$1.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Label</key><string>$1</string><key>EnvironmentVariables</key><dict><key>$2</key><string>$3</string></dict></dict></plist>
P
}

mk clean
ok "nothing configured: exit 0" "$(run clean)" 0

mk plistw; plist com.x.job CLOUDFLARE_API_TOKEN "$SECRET"
ok "launchd plist CF token with write perms: exit 1" "$(run plistw X_PERMS=w)" 1
ok "  names the credential and where"   "$(grep -c 'WRITE .*cloudflare CLOUDFLARE_API_TOKEN in launchd:com.x.job.plist' "$T/plistw/out" | tr -d ' ')" 1
ok "  lists the write permission groups" "$(grep -c 'D1 Write' "$T/plistw/out" | tr -d ' ')" 1
ok "  the value is never printed"       "$(grep -c "$SECRET" "$T/plistw/out" | tr -d ' ')" 0
ok "  the value never reaches curl argv" "$(grep -c "$SECRET" "$T/plistw/curl.log" | tr -d ' ')" 0
ok "  curl was only used for GETs"      "$(grep -cE -- '-X|--data| -d ' "$T/plistw/curl.log" | tr -d ' ')" 0

mk plistr; plist com.x.job CLOUDFLARE_API_TOKEN "$SECRET"
ok "launchd plist CF token read-only: exit 0" "$(run plistr X_PERMS=r)" 0
ok "  reported OK read-only" "$(grep -c '^OK .*read-only' "$T/plistr/out" | tr -d ' ')" 1

mk prof; printf '# comment\nexport CF_API_TOKEN="%s"\n' "$SECRET" > "$H/.zshrc"
ok "shell profile CF token (write): exit 1" "$(run prof X_PERMS=w)" 1
ok "  gives the profile line number" "$(grep -c 'profile:.zshrc:2' "$T/prof/out" | tr -d ' ')" 1

mk agentenv; mkdir -p "$H/.hermes"; printf 'CLOUDFLARE_API_TOKEN=%s\n' "$SECRET" > "$H/.hermes/.env"
ok "an agent env file is scanned by default (write): exit 1" "$(env -i HOME="$H" PATH="$B:/usr/bin:/bin" TSA_LAUNCHAGENTS_DIR="$H/Library/LaunchAgents" TSA_CLAUDE_SETTINGS="$H/.claude/settings.json" X_LOG="$T/agentenv/curl.log" X_PERMS=w OS_STATE_DIR="$T/agentenv/state" bash "$SCRIPT" > "$T/agentenv/out" 2>&1; echo $?)" 1
ok "  names the file, never the value" "$(grep -c 'profile:.env:1' "$T/agentenv/out" | tr -d ' '):$(grep -c "$SECRET" "$T/agentenv/out" | tr -d ' ')" "1:0"

mk profc; printf '# export CF_API_TOKEN=%s\n' "$SECRET" > "$H/.zshrc"
ok "commented-out assignment is ignored: exit 0" "$(run profc X_PERMS=w)" 0

mk setw; printf '{"env":{"PAYMOB_SECRET_KEY":"%s"}}' "$SECRET" > "$H/.claude/settings.json"
ok "settings.json env Paymob secret: exit 1" "$(run setw)" 1
mk setp; printf '{"env":{"PAYMOB_PUBLIC_KEY":"%s"}}' "$SECRET" > "$H/.claude/settings.json"
ok "Paymob PUBLIC key is not a credential: exit 0" "$(run setp)" 0
mk setm; printf '{"env":{"META_ACCESS_TOKEN":"%s","WHATSAPP_APP_SECRET":"x1"}}' "$SECRET" > "$H/.claude/settings.json"
ok "settings.json Meta/WhatsApp tokens: exit 1" "$(run setm)" 1
ok "  both names reported" "$(grep -cE '^WRITE .*(META_ACCESS_TOKEN|WHATSAPP_APP_SECRET)' "$T/setm/out" | tr -d ' ')" 2

mk empty; printf 'export CF_API_TOKEN=""\nexport META_TOKEN=\n' > "$H/.zshrc"
ok "empty values are ignored: exit 0" "$(run empty)" 0
mk cmd; printf 'export CF_API_TOKEN=$(security find-generic-password -s cf -w)\n' > "$H/.zshrc"
ok "value from a command cannot be classified: exit 2" "$(run cmd)" 2

mk down; plist com.x.job CLOUDFLARE_API_TOKEN "$SECRET"
ok "Cloudflare unreachable: UNVERIFIED, exit 2" "$(run down X_NET=down)" 2
mk denied; plist com.x.job CLOUDFLARE_API_TOKEN "$SECRET"
ok "policies unreadable: UNVERIFIED, exit 2" "$(run denied X_PERMS=denied)" 2
mk none; plist com.x.job CLOUDFLARE_API_TOKEN "$SECRET"
ok "token with no permission groups: exit 2" "$(run none X_PERMS=none)" 2
mk bad; plist com.x.job CLOUDFLARE_API_TOKEN "$SECRET"
ok "revoked token is not live: exit 0" "$(run bad X_VERIFY=bad)" 0
mk penv
ok "token in this process's own env (write): exit 1" "$(run penv X_PERMS=w CLOUDFLARE_API_TOKEN="$SECRET")" 1
ok "  attributed to process-env" "$(grep -c 'in process-env' "$T/penv/out" | tr -d ' ')" 1

echo "--- wrangler OAuth login"
mk wrw; printf '#!/bin/bash\necho " - workers (write)"\necho " - d1 (write)"\necho " - account (read)"\necho "scopes listed"\n' > "$B/wrangler"; chmod +x "$B/wrangler"
printf '{"permissions":{"allow":["Bash(npx wrangler:*)"]}}' > "$H/.claude/settings.json"
ok "wrangler login with write scopes: exit 1" "$(run wrw)" 1
ok "  mentions the allow-listed npx wrangler" "$(grep -c 'allow-listed for agents' "$T/wrw/out" | tr -d ' ')" 1
mk wrr; printf '#!/bin/bash\necho " - account (read)"\necho " - user (read)"\necho "scopes listed"\n' > "$B/wrangler"; chmod +x "$B/wrangler"
ok "wrangler login read-only: exit 0" "$(run wrr)" 0
mk wra; printf '{"permissions":{"allow":["Bash(npx wrangler:*)"]}}' > "$H/.claude/settings.json"
ok "wrangler allow-listed but not measurable: exit 2" "$(run wra)" 2

echo "--- notify (once per day per finding set)"
mk nt; NS="$T/nt/script"; mkdir -p "$NS"; cp "$SCRIPT" "$NS/token-scope-audit.sh"
printf '#!/bin/bash\necho "$*" >> "%s/notified"\n' "$T/nt" > "$NS/notify.sh"; chmod +x "$NS/notify.sh"
printf '{"env":{"META_ACCESS_TOKEN":"%s"}}' "$SECRET" > "$H/.claude/settings.json"
SCRIPT="$NS/token-scope-audit.sh" ARGS=--notify run nt >/dev/null; SCRIPT="$NS/token-scope-audit.sh" ARGS=--notify run nt >/dev/null
ok "two runs, one Telegram" "$(wc -l < "$T/nt/notified" | tr -d ' ')" 1
ok "Telegram carries no value" "$(grep -c "$SECRET" "$T/nt/notified" | tr -d ' ')" 0
echo "---"; echo "token-scope-audit: $pass passed, $fail failed"; [ "$fail" = 0 ]
