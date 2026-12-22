# Token scope audit (canon D02-013, constitution rule 10)

No agent or script holds a production write key; production changes go through the merge gate and the deploy job. `os/ops/token-scope-audit.sh` measures it, read-only.

- Scans credential NAMES in `~/Library/LaunchAgents/*.plist` (EnvironmentVariables), `~/.claude/settings.json` (`env`, and `permissions.allow` for wrangler), the shell profiles, the agent env files (`~/.hermes/.env`, `~/.ebda-os.local.env`) and this process's environment. Values are never printed, logged or placed in argv; a Cloudflare token reaches `curl` on stdin.
- Cloudflare tokens: `GET /user/tokens/verify`, then `GET /user/tokens/<id>` for the policies. A permission group named `*Write*` or `*Edit*` = WRITE. Tokens that cannot read their own policies need `CF_TOKEN_AUDIT_TOKEN` (a separate token with "API Tokens: Read"), otherwise they stay UNVERIFIED.
- Paymob, Kashier, Fawry, InstaPay, Stripe, Meta/WhatsApp: no read-only probe exists, so any key/secret/token there (not `*PUBLIC*` / `*PUBLISHABLE*`) is a WRITE finding.
- wrangler: `wrangler whoami` (the binary on PATH, never npx) listing a `(write)` scope = WRITE; `Bash(npx wrangler:*)` allow-listed with no measurable login = UNVERIFIED. This settles the audit's open question about `settings.json` allowing `npx wrangler`.
- Exit 0 = nothing agent-reachable can write, 1 = at least one WRITE finding, 2 = nothing proven WRITE but something could not be classified (a name is a claim, not evidence).
- Weekly job: `os/ops/launchd/com.ebda.os.token-scope-audit.plist` (Sunday 09:00, `--notify` = one Telegram per day per finding set, names only). It is in `os/launchd/mac-local.list` as opt-in (`optin=OS_TOKEN_SCOPE_AUDIT`), so `os/install.sh` does not load it until `OS_TOKEN_SCOPE_AUDIT=1` is set (Ruling INSTALL-1 mechanism).
- Test: `os/ops/tests/token-scope-audit.test.sh`.
