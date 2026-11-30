# Live headers per host class (`ops/headers-live.mjs`)

Canon D09-045 (strict CSP everywhere, never break a third party we use), D07-011 (verify the LIVE system on every host class after a deploy), Decision 45.

```
node scripts/foundation/headers-live.mjs \
  --url slug-host=https://<slug>.myebda.com/ --url custom-domain=https://<merchant-domain>/ \
  --url myebda=https://myebda.com/ --url admin=https://admin.ebda.app/ --url accounts=https://accounts.ebda.app/ \
  [--schedules live-schedules.json]
```

Per URL (final response, up to 3 redirects): an ENFORCED strict CSP, HSTS with the class's max-age (and includeSubDomains where the class needs it), `frame-ancestors` inside the class allowlist, `X-Content-Type-Options: nosniff`, a `Referrer-Policy`, and a CSP that admits every third party the class uses. Report-only passes only for a class marked `report-only-ok` (embeds; Decision 45 "report-only first for embeds"). Exit 1 on any FAIL.

"Strict" = `default-src` or `script-src`; no `'unsafe-eval'`; no `'unsafe-inline'` in script-src without a nonce/hash/`'strict-dynamic'`; no `*`/`https:`/`http:`/`data:` in script-src; `object-src 'none'`; `base-uri` and `frame-ancestors` present. A header with several policies must pass every one.

The classes and the third-party allowlist (PostHog, Meta Pixel, Sentry, Cloudflare Insights, fonts, maps, 3D viewer, payments) live in `ops/headers-live.policy.json`, vendored beside the script. Every third party is `verified:false` until its origins are confirmed against the live product; a consumer overrides the file with `--policy`. Adding a third party to a page = add it to `uses` and to the allowlist, so a tightened CSP can never silently break it: the check fails naming the blocked directive.

`checkCronSchedules(live, expected)` (same file): the live Cloudflare schedule list must be non-empty, lint-clean (weekday 1 = SUNDAY, 0 rejected, so weekdays are names; see `cron-lint.mjs`), duplicate-free and equal to the config. Tests use a stub fetch and fixtures only (`test/headers-live.test.ts`), no live calls.
