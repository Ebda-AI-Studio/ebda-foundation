# SNOW-EFFECT-1216

Ruling SNOW-EFFECT-1216 - Ahmad, 2026-12-16 (season): a merchant can switch a falling-snow effect on for their storefront, one switch in the editor (Arabic «تأثير التلج») with density low/medium and show-on-phones yes/no, off by default. Reference: spaceideas.net (falling snowflake SVGs, about 25 px, low density, on mobile). The tiny component lives in ebda-foundation first (`snowfall.ts` + `snow.css`, rules in `design/DESIGN.md` "Snowfall"), then the Store setting, the editor switch and the storefront mount.

Cost if wrong: a seasonal decoration that, if it misbehaved, would sit over a storefront: it never takes a click (`pointer-events: none`), is hidden for reduced motion, excluded from checkout, cart and account pages, off by default and not loaded at all when the switch is off, so the worst case is a merchant switching it off (one switch) or a one-line revert of the mount; no data, money or auth path is touched.
