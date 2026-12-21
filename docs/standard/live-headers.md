# Live headers per host class (`ops/headers-live.mjs`)

Canon D09-045 (strict CSP everywhere, never break a third party we use), D07-011 (verify the LIVE system on every host class after a deploy), Decision 45.

```
node scripts/foundation/headers-live.mjs \
  --url slug-host=https://<slug>.myebda.com/ --url custom-domain=https://<merchant-domain>/ \
  --url myebda=https://myebda.com/ --url admin=https://store.ebda.app/ --url accounts=https://accounts.ebda.app/ \
  --url api=https://api.ebda.app/health \
  [--schedules live-schedules.json]
```

Per URL (final response, up to 3 redirects): an ENFORCED strict CSP, HSTS with the class's max-age (and includeSubDomains where the class needs it), `frame-ancestors` inside the class allowlist, `X-Content-Type-Options: nosniff`, a `Referrer-Policy`, and a CSP that admits every third party the class uses. Report-only passes only for a class marked `report-only-ok` (embeds; Decision 45 "report-only first for embeds"). Exit 1 on any FAIL.

The Store JSON API (`api`) is first-party-only: no browser third parties, no framing, and at least one year of HSTS with `includeSubDomains`. Use `/health` as the header probe target; this does not check deploy commit or cron state.

"Strict" = `default-src` or `script-src`; no `'unsafe-eval'`; no `'unsafe-inline'` in script-src without a nonce/hash/`'strict-dynamic'`; no `*`/`https:`/`http:`/`data:` in script-src; `object-src 'none'`; `base-uri` and `frame-ancestors` present. A header with several policies must pass every one.

The classes and the third-party allowlist (PostHog, Meta Pixel, Sentry, Cloudflare Insights, fonts, maps, 3D viewer, and `payments-embed` for a page that embeds a gateway frame) live in `ops/headers-live.policy.json`, vendored beside the script. Every third party is `verified:false` until its origins are confirmed against the live product; a consumer overrides the file with `--policy`. Adding a third party to a page = add it to `uses` and to the allowlist, so a tightened CSP can never silently break it: the check fails naming the blocked directive.

`checkCronSchedules(live, expected)` (same file): the live Cloudflare schedule list must be non-empty, lint-clean (weekday 1 = SUNDAY, 0 rejected, so weekdays are names; see `cron-lint.mjs`), duplicate-free and equal to the config. Tests use a stub fetch and fixtures only (`test/headers-live.test.ts`), no live calls.

## What this check can and cannot prove (TODO: the live Playwright probe)

A header check proves a policy is SENT and ADMITS the listed origins on the URL fetched. It cannot prove a third party WORKS, and it can wrongly pass. Needs the live Playwright probe (not built yet):

- [ ] a CSP delivered by a `<meta http-equiv>` tag (not a header) is invisible here
- [ ] other routes than the URL fetched (checkout, the 3D product page, the cart, a payment redirect) carry their own CSP
- [ ] the third party really loads and reports (PostHog capture 200, Pixel `fbq` fires, Sentry event accepted, Insights beacon, map tiles paint, 3D model renders, a payment frame opens) with zero CSP violations in the console
- [ ] `'strict-dynamic'` + nonce: the nonce is actually on the page's script tags and changes per response
- [ ] a path-restricted source (`https://www.facebook.com/tr`) is counted as its origin here; the probe proves the path is the one the pixel calls
- [ ] each third party's origins in `headers-live.policy.json` are `verified:false` until confirmed against the live product

Rules the check applies that are easy to miss: a concrete host satisfies a wildcard need (a Sentry ingest host satisfies `https://*.ingest.sentry.io`); `payments-embed` (frame-src of a gateway) is claimed by no class today because the Store checkout leaves the page with a top-level redirect, which `frame-src` does not govern (measured 2026-11-30: the live storefront CSP has no gateway in `frame-src` and nothing breaks); a class that really embeds a payment frame lists it, and one gateway (Paymob / Kashier / Fawry) satisfies it; the `accounts` class is `firstPartyOnly` (no `uses`; the check resolves script, script-elem, connect, font, frame, child, img, style, worker, manifest and form-action through their CSP fallbacks and fails on any source that is not first party: explicit `ebda.app` / `<name>.ebda.app` hosts, keywords and `data:`/`blob:` pass; `*`, a wildcard such as `*.ebda.app`, a bare scheme (`https:`, `wss:`), `localhost:3000`, an IP or any other host fails); with `'strict-dynamic'` browsers ignore host sources, so a script need is met only by nonce/hash + `'strict-dynamic'`; `'nonce-..' 'strict-dynamic' https: 'unsafe-inline'` is the accepted CSP3 fallback pattern; `frameAncestorsAllow` is per host class (storefront classes may be framed by the builder at https://store.ebda.app (source: ebda-store apps/web/src/lib/csp.ts frameAncestors(), env STOREFRONT_FRAME_ANCESTORS; verified:false TODO)); a class with an empty or missing `uses` is an error unless it is `firstPartyOnly`.
