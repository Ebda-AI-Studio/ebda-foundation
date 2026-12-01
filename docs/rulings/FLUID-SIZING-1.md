# Ruling FLUID-SIZING-1 - fluid type, space and page widths

Date: 2026-12-01. Ahmad: "when i resize the chrome page the content inside the admin are fixed as sizes not dynamic ... make it all dynamic to screen size and window size" ("go").

Ruling FLUID-SIZING-1 - Ebda surfaces size from the window and the container: `clamp()` type and space tokens with rem bounds (never pure vw, zoom works),
page widths by page type (`page-full`, `page-reading`), container queries for components. Tap targets 44/48 px, sidebar width, icons, radii, brand and RTL stay fixed.
Evidence (Chromium, 2026-12-01): ameliaaurum.com content is capped at 1280 px from 1280 to 2560 px (50% empty at 2560) and h1 / paragraph sizes are identical at every width; the admin carries 81 page caps (`max-w-2xl..7xl`).
Foundation ships tokens + guards G9/G10 first; each consumer lands its own PR after a release, with before/after contact sheets and Ahmad's visual OK (M06). The marketing site is excluded (designer branch).
Cost if wrong: tokens are additive (fixed tokens untouched), so a consumer reverts by restoring its caps; the fluid maximum is 1.7x the fixed size, so a layout regression is wider text, not breakage.
