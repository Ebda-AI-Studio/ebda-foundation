# Ebda design language v1 (v2.1 section below supersedes where it differs)

How to build any Ebda product (Store, Chat, CRM, ERP, accounts, marketing, help, docs, status). Source of truth is this repo:
tokens in `packages/foundation/src/tokens.ts` + `tokens.css`, guard rules in `src/guards.ts`, component specs in `design/components.md`,
logos in `packages/foundation/assets/brand/`. Products consume it (vendored by `ebda-foundation sync`, ruling FDN-VENDOR-1) and never fork it.
Merchant storefront themes are the one exception: each look keeps its own fonts and colours.

Derived from the 2026-11-11 Store admin audit and the storefront/Chat/shell audit (business/ebda/audits, local). Judged with impeccable
(Operate mode: scanability, consistency, native expectations; brand lives in precise details).

## Palette

Night `#0A0B0C` and Ebda gold `#B08D57` (lift `#CBA873`, cream `#FAF8F3`); brass and moon silver are metals and allowed (METAL-1). No orange, no blue
or violet chrome. Status roles: success, warning (brass, not amber), info, destructive, each as solid + 10% tint + an `-ink` text colour that passes 4.5:1 on its
tint (gold as text on light is `primary-ink`, never the raw gold: 3.1:1). `info` is steel, not blue (UIUX F2): solid `#4A6076`, tint 10% of it, `info-ink` `#33485C` (dark: solid `#8FA5B8`, ink `#C3D0DB`;
`--ebda-info`, `--ebda-info-ink`, `INFO` in `tokens.ts`; ink on the tint measured 7.76:1 on cream, 8.20:1 on white, 11.12:1 dark on night). Info is for messages only: identity and role chrome
(who you are, which store) use neutral surfaces. Deep grounds with a light or metallic accent; never flat SaaS grey.

## Type (DS-FONT-1)

One family, IBM Plex Sans Arabic, for Arabic and Latin. Scale (px): 12 caption · 14 ui · 16 body · 18 title-sm · 20 title · 24 kpi · 30 display. Arabic leading (px):
20 / 24 / 28 / 30 / 32 / 36 / 44. Weights 400-600 in UI. 12px is for counters, badges and timestamps only, never the sole carrier of meaning. Tabular numerals come from
the face. Numbers and Latin runs inside Arabic stay LTR (`<bdi>` / `dir="ltr"`).

## Space, radius, size, elevation, motion

- Space (4px base): 4 · 8 · 12 · 16 · 24 · 32 · 48. Gutter 16 (phones) / 24 (lg). Card padding 16 lists / 24 forms.
- Radius: control 12 (buttons, inputs, selects, nav, tabs, chips) · surface 14 (cards, popovers, modals, sheets) · pill (status pills, avatars, switches).
- Control height: sm 32 · md 40 (44 on phones) · lg 44. Nav: sidebar 44, tab 40 (44 phones), rail 40, bottom bar 56. Every target is 44px on phones (sm gets a hit area).
- Elevation: 0 flat hairline (default) · 1 cards · 2 menus · 3 modals. No coloured shadows; border before shadow.
- Motion (MOTION-1): 150ms colour/press, 200ms menus/tabs/entrances, 250ms sheets and drawers; nothing longer in app chrome. One easing `cubic-bezier(0.2, 0, 0, 1)`; tokens `--ebda-ease`, `--ebda-dur-fast` 150 / `--ebda-dur-base` 200 / `--ebda-dur-slow` 250 (`MOTION` in `tokens.ts`). A product may alias them locally (`--ease`, `--dur-*`) with the same values, never different ones. Transform only for sheets, drawers, menus and entrances. Reduced motion removes every animation and transition. Slides and tab transitions mirror in RTL (drive the sign from `dir`, never hard-code `translateX(100%)`). CSS only; never per-letter or per-word text animation (breaks Arabic joining).

### States and feedback (MOTION-1)

- Focus: one ring on every interactive element, 2px solid `focus` colour (4.4:1 on cream, gold-lift on night grounds), 2px offset; never remove it, never change the element's radius on focus.
- Hover: colour, border or tint only. Pressed: a deeper tint than hover (no translate, no scale). Disabled: 50% opacity, no hover.
- Loading: a skeleton that holds the final layout height replaces any bare "..." or spinner on a region (lists, cards, panels, screens). A spinner is only for an action already in flight on a button. Skeleton pulse is opacity only, respects reduced motion, and the region carries `role="status"` with an `aria-label`. A placeholder has the same blocks, in the same order and columns, as what replaces it. There is one implementation: `@ebda/foundation/loading` with the `.ebda-skeleton` styles; `spinnerIssues` reports a spinner outside a button (a product ratchets the count).
- Layers (LAYER-SCALE-1): z-index is a token ladder, never a literal. `--ebda-layer-*` (`Z` in `tokens.ts`): sticky 10 · header 20 · bottom-bar 30 · drawer 40 · modal 50 · cookie-bar 55 · modal-top 58 · toast 60. Read it as `z-[var(--ebda-layer-modal)]`. `modal-top` is for a dialog that opens from inside another modal (confirm, unsaved-changes "Leave this page?"): it must outrank every `modal` whatever the DOM order. No raw `z-50` / `z-[60]` in a product component.
- Elevation tokens: `--elev-2` menus and popovers, `--elev-3` toasts, drawers and modals; no other literal `box-shadow`.

### Icons (UIUX F1)

Icon set = `lucide-react`, 16px in 32px controls and 20px in 40/44px controls, stroke 1.75. Never a text glyph (`↑ ↓ ◉ ◌ ⧉ ✕ ⋮ ▼ ◀ ▶ ↶ ↷`); guard G7 (`iconGlyphIssues`) fails on them in JSX text, baseline may only shrink.
Icon-only buttons are `IconButton` (components.md) and carry `aria-label`. Only chevrons mirror in RTL (`rtl:-scale-x-100`); back and panel icons are swapped by direction (the table), not mirrored; eye, trash and grip never change. A page has ONE back control (PAGE-HEADER-BACK-1, components.md "Page header"): the breadcrumb parent link when the page has a parent, else one back icon button; the arrow is direction-aware (`ArrowStart`-style: points to the inline-start edge), a real 44px box in its own leading column beside the title block (never an overlay, never over the title), and the header bar uses `min-h`, not a fixed height, so a title + subtitle stack is never clipped. Header rhythm (ADMIN-HEADER-OK-1): title 28, gap 2, subtitle 20, row padding 4px, 58px total (budget 88px); the subtitle stays on phones, clamped to one line with the full text in `title`.

| Action         | Icon                                     |
| -------------- | ---------------------------------------- |
| move up / down | `ArrowUp` / `ArrowDown`                  |
| show / hide    | `Eye` / `EyeOff`                         |
| duplicate      | `Copy`                                   |
| delete         | `Trash2`                                 |
| more           | `MoreVertical`                           |
| drag           | `GripVertical`                           |
| collapse pane  | `PanelRightClose` / `PanelLeftClose`     |
| expand pane    | `PanelRightOpen` / `PanelLeftOpen`       |
| locked         | `Lock`                                   |
| back           | `ArrowRight` in RTL / `ArrowLeft` in LTR |

## Arabic and RTL (non-negotiable)

RTL first, mirrored logically (`ms-/me-/ps-/pe-/start-/end-`, never `ml-/mr-/left-/right-`). Egyptian Arabic in full sentences, neutral short buttons, no emoji. Never negative
or positive letter-spacing on Arabic (breaks joining); never per-letter animation; slide and tab transitions mirror. Line-height from the table above, not the Latin default.
Check every borrowed rule against Arabic before adopting it.

### Signed numbers (SIGN-1, non-negotiable)

Points, money deltas, stock adjustments, refunds, discounts and percentage changes render through ONE formatter per product (ebda-store: `formatSigned` in `@ebda/shared/region`), never a hand-built `'-'`/`'+'` prefix.

- Zero never carries a sign: `-0`, `+0` and a value that rounds to zero (`-0.04` at one decimal) print plain `0`.
- The sign and the number are one unit: wrap in a bidi isolate (`<bdi dir="ltr">` in JSX, Unicode LRI...PDI in strings, emails and CSV) so Arabic never moves the minus to the far side ("N-").
- Minus is U+2212, not a hyphen. Plus shows only where the direction is the meaning (earned, credit).
- Where meaning matters, prefer a word to a sign ("owed", "refunded", "used"); the sign is the fallback, not the label.
- Guard: a product test fails on a hand-built sign prefix in UI source (ebda-store `tests/unit/signed-number-guard.test.ts`).

### Change figures (UIUX F6)

A percentage change is shown only when the previous period's base is at least 10 (orders, visits) and the change is at most 999%; otherwise show the two real numbers in words ("from 1 to 3" / «من 1 لـ 3»).
A rate (conversion) is shown only when its denominator is at least 30; otherwise the raw counts ("3 of 20"). One helper per rule, signs per SIGN-1: `formatChange(prev, curr, locale)` and `formatRate(numerator, denominator, locale)` in `@ebda/foundation/change`;
vectors `vectors/change.json` (1 to 3 words, 100 to 150 +50%, 3 to 66 words).

## Design language v2.1 (2026-11-30)

Direction for every Ebda surface (marketing, company site, status/help/docs, accounts/orders/crm, Chat). Sources: marketing direction v2 + the v2.1 amendment (where they differ, v2.1 wins),
the design-lead verdicts and the subdomains audit (all business/ebda, local); Rulings BRAND-TECH-1, LOGO-KEEP-1, MKT-1130, DESIGN-LEAD-1..6, DESIGN-FDN-FIRST-1 (a design decision lands here first, then the sites consume it).
Colour VALUES do not change; this adds roles and rules. Status: DRAFT until Ahmad marks v2.1 final.

### Grounds

- Reading canvas = brand cream (`--ebda-cream-app`) with ink `--ebda-cream-ink`, hairline `--ebda-cream-line`, muted `--ebda-cream-muted` (5.5:1). Neutral grey canvases (`#FAFAFA`) are retired.
- Night bands (`--ebda-night`, surface `--ebda-night-surface`, line `--ebda-night-line`, text `--ebda-night-text`, muted `--ebda-night-muted`) carry the product UI: one or two per page, and auth pages. Never a full black page.
- The header takes the ground of the section under it (cream on cream, night on night) with a hairline bottom border; never a white bar over a dark hero. Footer = night, hairline top, no ornament strip.

### Type

IBM Plex Sans Arabic + IBM Plex Sans as ONE exported stack and ONE `@font-face` block (`FONT.stack`, `fontFaceCss(baseUrl)`, `--ebda-font-ui`), self-hosted, `font-display: swap`. No second family, no mono (v2.1 deletes mono eyebrows).
No eyebrow / kicker label above a heading. Section numbers (01/02/03) only on the three sign-up steps. Headlines at most 2 lines on desktop (display 44-56 desktop, 32-36 phone, weight 600); Arabic leading 1.25-1.35 for display, 1.7+ for body;
never negative or positive letter-spacing on Arabic (guard `arabicSpacingIssues`); numbers use Plex tabular numerals.

### Colour roles

Gold is the accent only (CTA, active state, one rule line), never a fill for large areas. At most ONE gold CTA per viewport; silver is the secondary state; everything else is outline. Text is ink on cream, cream on night. Forms: control height 44, radius 12 (`--ebda-control-height`, `--ebda-control-radius`); `control-sm` and `control-md` are 44 px since Decision 40, `control-lg` is 48 px. Native tick boxes and radios take the gold accent colour (`components.css`), never the browser blue; on a merchant storefront they take the merchant's colour.

### Product visuals

Marketing and company pages NEVER use raster screenshots of demo stores (Ahmad, 2026-11-30). Product visuals are built in HTML/CSS and crisp at any DPR: the System journey pattern, product cards built from the template's own tokens, and HTML admin fragments (a real-looking order row, an InstaPay confirmation, a product editor crop) with hairline frames, the surface radius and no device bezels. One hero visual, not a collage.
**Exception (Ruling STORE-IPHONE-1, Ahmad 2026-11-30): the /store iPhone template showcase.** The Ebda Store landing keeps its iPhone: the hero phone and the scroll story (the Dahab store assembling frame by frame in an iPhone) and the template picker's phone previews. Those frames are captured at 2x-3x of their rendered size (AVIF/WebP, srcset), crossfade on scroll with transform and opacity only, are fully visible without JS and under reduced motion, and are marked `design-allow: demo-raster - STORE-IPHONE-1` where a guard sees them. Every other page (home, /for/_, /compare/_, /whatsapp, the company site) still follows the rule above.
**Exception (COMPANY-PHOTOS-1, Ahmad via the coordinator, 2026-12-07): product photos inside a store built in HTML.** A company page may show the demo store's own merchandise photos inside the HTML-built store (the product grid, a product page), by exact file name from a fixed allowlist, and the band must say that the shop is a demo and that the photos are AI-generated. A screenshot of a store, a photo outside the allowlist, or unlabelled photos still fail. Guard `storePhotoIssues(band, allowed, label)`: the product's build test passes the band's HTML, its own allowlist and the label text. This is the ONLY place a photo or a generated picture may appear on a marketing or company page: the "Tech language" rules below (no stock photos, no AI-made pictures, no photo in the hero) stay as written for everything else.
Guard `demoRasterIssues`: fails on an `<img>`, `<source>` or `url()` raster (png/jpg/webp/avif/gif) whose path names a demo store or screenshot folder (`storedemo`, `demo-store`, `demo/`, `shots/`). Partner and payment logos are fine (vector preferred).
Where a raster is legitimately needed (help/docs articles, a changelog), ship it at 2x-3x its displayed width (srcset), never upscaled, with a mobile crop on phones (`SCREENSHOT`); mark it `design-allow: demo-raster - <why>`.

### Motion

Explain-only: timeline steps, a screenshot sliding into its frame, a number counting once. 200-400 ms, transform and opacity only, no parallax, nothing pinned taller than 200vh, reduced-motion = static final state, never per-letter or per-word text.

### Signature pattern: "Ebda AI at work" timeline

Real HTML/CSS Ebda admin UI (not an image), RTL-native, AI actions as steps with metallic states: silver = working, gold = done («كتبنا وصف المنتج» → «ترجمناه للإنجليزي» → «أكدنا تحويل إنستاباي من الصورة» → «الطلب اتأكد»). It sits in a night band, plays in one viewport, animates step by step on scroll, repeats subtly on /store and /whatsapp.

### System journey hero (company site; ruling: the hero is never a demo-store screenshot)

v2.2 (DESIGN-V22-1) replaces the cards: 4-5 steps of plain text on ONE thin gold line (`#B08D57`, 1px), no border, fill or shadow around a step. Each step is a status dot, an icon, ONE line of Egyptian Arabic copy and one small state label. The dots light up in sequence: silver = in progress, gold = done.
The line and the dots belong to this piece only: a page in the Tech language (below) has no connector lines and no dots, so it does not carry the journey. The other half of v2.2 (hero and product bands on night with brass and silver detail, cream for reading) is the Tech language: `.ebda-tech`, `.ebda-hero-night`, `.ebda-band-cream`.
Order is RTL-native (right to left in ar, left to right in en: it follows `dir`, no hard-coded sides). Transform and opacity only, 250-350 ms per step (`--step: 300ms`), plays once on load or when in view (`data-paused` on the `<ol>` until visible); under `prefers-reduced-motion` it is static and fully lit.
No glow, no gradient, no device frame, no photo, no screenshot. At 390 px it stacks vertically with a vertical gold line. Accessible: an `<ol aria-label>` with real text; the connecting lines are `aria-hidden`. Component: `journeyHtml(steps, label)` + `.ebda-journey` in `components.css` (guarded by the same `cssIssues` test).

### Marketing sections (lifted from ebda-store #1159 / #1160 / #1162, generalised)

- **Fact strip** (`factStripHtml`, `.ebda-facts`): exactly 3 facts, hairline top and inline dividers, a numeral in Plex tabular figures plus one muted label; a fact without a numeral is plain text (never a currency code as a "number"). Replaces pill clusters.
- **Hairline rows** (`listRowsHtml`, `.ebda-rows`): products, steps, looks. Rows of at least 56px, links with a 44px target, a coming-soon row has no link. No cards, no icon circles.
- **Comparison verdict + table** (`verdictHtml`, `compareTableHtml`): the verdict first, the Ebda card ruled in gold on top (no fill, no shadow); the table highlights the Ebda column (gold rule on its header only, weight 500 ink), topic column muted 14px, and EVERY row shows a "last updated" date (`<time>`) and its source link when one exists (no source = date only, never a fake source). Stacks on phones.
- **Sticky mobile CTA** (`stickyCtaHtml`, `.ebda-sticky-cta`): phones only (<= 768px), a 56px cream bar with a hairline top, safe-area inset and ONE full-width gold button; shown after the hero CTA leaves the view, hidden while the footer or pricing buttons show. Single fixed bottom bar: the cookie bar owns the bottom edge, the page sets `--ebda-cookie-bar-h` to its measured height and the CTA sits directly above it, never overlapping. Reserve the bar's height as page bottom padding.

### Cookie bar

`cookieBarHtml` + `.ebda-cookie-bar` (`components.css`). Docked to the bottom edge, full width, one line on desktop and at most two on phones; NEVER a card mid-screen, never over a CTA or form control (sign-up consent box and submit included): the page reserves the bar's height at the bottom while it shows and a sticky mobile CTA sits above it. Accept and reject are equal 44px buttons, `white-space: nowrap`. The policy link is a real page. Rule (UIUX F5): at most 2 lines and 2 buttons at 390, one line at >= 768; it reserves its own height (`padding-bottom` on the page) so it never covers content; it is never shown on auth and onboarding routes (`/login`, `/signup`, `/forgot-password`, `/reset-password`, `/onboarding`: no optional cookies are set there; if one is, the bar docks and reserves its space). Product e2e: at 390 on `/signup` the submit button's box does not intersect the bar's box.
Measurable (guard `cookieBarIssues(boundingBox, viewport)`, run in a browser test at 390 and 1440): the bar's bounding-box bottom equals the viewport height, it spans the full width, its top is in the lower half (never centered or floating), and at >= 768px wide it is at most 72px tall (`COOKIE_BAR.maxHeightDesktop`; measured 69px in the reference render, 98px at 390 with two buttons).

### Social icons

`socialLinksHtml(EBDA.social.accounts, ground)` + `.ebda-social-link`: the real brand mark (Simple Icons paths, CC0, current release) as a BARE glyph in its official colour (`SOCIAL_ICONS`): no chip, no white or black frame, no background shape. 22px glyph on a 44px invisible tap target, first glyph on the text grid, hover = opacity only, `aria-label` naming the network, `rel="me noopener"`. On a night ground a mark with weak contrast uses the brand's white version (`onNight`: TikTok). Each network once per page: ONE row, in the footer (a contact page does not repeat it). Only accounts that exist in `EBDA.social`. No recoloured grey or gold marks.

### Product panel

`productPanelsHtml([store, chat])` + `.ebda-product-panel`: two hairline panels side by side (stacked at 390 px) on a night band, replacing any product screenshot. Each: name + one-line promise, exactly 3 capability lines with a small line icon (`PANEL_ICONS`, no emoji, no icon-in-circle), ONE live micro-element built in HTML (Store: `orderTicketHtml`, a tiny order ticket whose state is the only gold; Chat: `chatExchangeHtml`, a customer question then the AI answer in the Ebda palette, never WhatsApp green) and a text-link CTA to the product page. HTML/CSS only, Western digits, no raster, no gradient, gold is the accent.

### Links on public sites

No `href="#"` or empty href, no admin / API link, no coming-soon product linked as live (guard `linkIssues`). The company site links only to pages that exist and make sense to a visitor.

### Banned (AI tells; the review fails on any of them)

Grid, dot, mesh, glow or radial-gradient backgrounds; blurred orbs; a fake phone mockup with a stock grid; clusters of pills; 3+ line display headlines; icon-in-circle grids; centered-everything layouts; glassmorphism (`backdrop-filter`); gradient text; emoji as icons; generic copy («حلول متكاملة», «تجربة فريدة»); Arabic-Islamic ornament (girih, medallion, arabesque, mashrabiya, tess strips; BRAND-TECH-1).

### Guards (`@ebda/foundation/design-guards`; a product test walks its CSS / TS / HTML)

`cssIssues` (grid, glow, glass, orb, gradient text) · `demoRasterIssues` · `storePhotoIssues` (COMPANY-PHOTOS-1) · `cookieBarIssues` · `arabicSpacingIssues` · `ornamentIssues` · `logoParityIssues` (product logo and favicon bytes equal `assets/brand`, LOGO-KEEP-1; the 32px favicon file is never a header mark; hashes in `BRAND_ASSET_SHA256`) · `linkIssues` · `targetSizeIssues` (44 px floor, 48 px on a `merchant-flow`; Decision 40, D12-016) · `fontFamilyIssues` (the Plex pair only; D12-002) · `orangeIssues` (no orange hue in hex/rgb/hsl; D12-002) · `tokenCopyIssues` (a foundation colour is read from its variable, never typed again) · `surfaceSourceIssues` (the surface loads `tokens.css` and the Plex files) · `infoIssues` (`info` is steel, never a saturated blue) (SURFACE-TOKENS-1).
Escape hatch, reason required: `/* design-allow: <rule> - <why> */` on the same line or the line above. Consumer test template: `design/design-guard.test.template.ts`.

**Consuming the guards (steps).** 1) `ebda-foundation sync` vendors `design-guards.ts` (with `brand-assets.ts` and `tokens.ts` beside it). 2) Copy `design/design-guard.test.template.ts` to `tests/design-guard.test.ts` and replace `<vendored-path>` with the vendored folder. 3) Set `LOGOS` to your product's logo/favicon files and put one-handed merchant screens under a `merchant-flow/` directory (or add the `merchant-flow` class to the element or rule) so they get the 48 px floor. 4) Run it in CI with the product's other unit tests; it must be green before a visual PR merges. Exceptions need `/* design-allow: <rule> - <why> */` (rules: `target-size`, `font-family`, `orange`, ...; merchant storefront looks keep their own fonts and colours and carry a reasoned allow). The template is itself tested end to end against a clean and a dirty fixture product (`test/design-guard-template.test.ts`).

## Tech language (HERO-OK-1, SITES-TECH-ROLLOUT-1, 2026-12-07)

The look of the two approved pages, as foundation pieces: the ebda.app home (ebda-store #1323) and the company site (#1345). Source: `packages/foundation/src/tech.css` (`@ebda/foundation/tech.css`, load after `tokens.css`) and `tech.ts` (`TECH`, the values); `tech.test.ts` pins both. One language at different strength: the ebda.app home and Chat full, the company site the boldest (very large type), docs medium (dark, MCP and agents first), help and status light (shared header, footer, type, colours; calm reading). The product is always the hero: real UI, never a mock-up; anything illustrative says so ("example").

**Rules in plain words.** Show type or the real product, nothing else. No drawn or generated scenes, no stock look (no stock photos, no AI-made pictures, no illustrations of people or places; the one exception is COMPANY-PHOTOS-1: the demo store's own merchandise photos inside a store built in HTML, labelled as a demo with AI-generated photos). No cards, no pills, no icons as decoration, no glow except the one brass light, no rings, no connector lines, no dots. Gold is for one button, strike lines and one link. Two night bands per page at most, the rest cream. One family. Everything finished without JavaScript.

- **Night ground** (`.ebda-tech`): flat `#0A0B0C`; panel `#121415`, raise `#181B1C`, line `#2F3435`, strong line `#6F7775`, text `#F3F5F4`, muted `#A9B1AF`, secondary text on night `#D5DAD8`, gold lift `#CBA873` (`--ebda-tech-*`). Measured: text 18:1, muted 9:1, lift 8.8:1. No gradient on the ground itself.
- **Bands**: night (`.ebda-tech`), cream (`.ebda-band-cream`, page cream) and tint (`.ebda-band-tint`, `#F2EEE5`); day ink `#0A0B0C`, day muted `#57534B`, hairline `rgb(10 11 12 / .14)`. Cream and night alternate with a hairline between.
- **Hero** (`.ebda-hero-night`, the home): padding-block `clamp(40px,6vw,88px)` top, hairline below; h1 `clamp(2.25rem,6vw,3.75rem)`, Arabic `5.4vw/3.5rem` leading 1.3, tracking `-0.025em` Latin only. The product sits in `.ebda-hero-visual` with ONE very soft brass light behind it (closest-side radial, alpha .12 / .04 at 58% / 0 at 74%, `design-allow: bg-glow`, once per page). No ring, no neon, no blue, no particles.
- **Very large type hero** (`.ebda-hero-type`, the company site): flat night, no picture; the headline fills the content width: h1 `clamp(3rem,9.3vw,10rem)` leading 1.04, Arabic `10.4vw/11rem` leading 1.24 (measured: dots, tails and hamzas of two lines stay at least 3 px apart from 801 to 1920 px; 1.20 touches), phones `clamp(2.75rem,12.5vw,4.25rem)` (Arabic leading 1.3); the next section's heading shows in the first screen.
- **Notifications** (`.ebda-notice`, ruling NOTICE-ONE-LOOK-1): ONE look on every site, the banner of a phone: light material, solid `#FAFAFA` (nothing shows through), radius 18, ink `#141414`, muted `#5B6160`; the real app icon 36px (never redrawn, never a dot), a top line with the app name and "now", a bold title, one line of text. All the same size. No connector, no glow, no blur.
  - Around the hero (`.ebda-events`): THREE, 232px wide, 18px from the product, tops 16 / 44 / 70%. Phones: a short stack under the product (320px max). Sequence: delay .5s, then each every .8s (.4s, translateY 8px and opacity); once.
  - On the phone's own screen (`.ebda-notices`): one after the other. A new one slides down from under the top edge of the list (the list clips there) and covers the last one, which stays where it is until it is fully covered. Movement only: no fade, no scale, never two readable texts over each other. One is readable at a time, 3.2s each; it ends on the last one and does not loop. The page's script only sets `data-play` (`wait`, `run`, `hold` when out of view). Without script or with reduced motion: the last one, still.
- **The product's own screen** (`.ebda-screen`): the admin is a LIGHT product, so on a night band it sits as a light, sharp surface: white card, radius 10, 14px text, one hairline per card, no shadow, no glow, 760px at most; nothing in it is a control. Pieces: card, title, bar, hint, button, group, label, field, tag, value, meta, count, chip (`.ebda-screen-*`).
- **Ruled list** (`.ebda-rules`, the company site): a rule above, one hairline under each row; the name (h3 `clamp(1.5rem,2.6vw,2.25rem)`) beside the RESULT in plain words (56ch), the EXAMPLE under it in muted (`.ebda-rules-ex`); rows 5fr / 7fr, one column on phones. On a night band the lines and text switch to the night values.
- **Section rhythm** (`.ebda-sec`, the home): padding `clamp(48px,6vw,84px)`; h2 `clamp(2rem,5.2vw,3.4rem)`, max 24ch, balanced. Variant `.ebda-sec-large` (the company site): padding `clamp(72px,9vw,136px)`, h2 `clamp(2.25rem,5.4vw,4.75rem)`, leading 1.35 Arabic and 1.1 Latin, tracking `-0.03em` Latin. One idea and about 40 words per section.
- **Header night state** (`.ebda-header`): night while over a `.ebda-hero-night`, page header after it; `data-hero-over="false"` on `<html>` (one IntersectionObserver, rootMargin = header height) flips it, 0.25s. Without script the header stays night on a page that has a hero.
- **Strip of logos** (`.ebda-strip`): two quiet rows, 6rem label then monochrome official logos (88x26, 68 on phones, `brightness(0) invert(1)`, opacity .8) or hairline text chips. Never moves. Only providers that are really switched on.
- **Motion language**: 8px snap (`--ebda-tech-snap`), step .4s, delay .5s, stagger .8s; transform and opacity only; runs once; CSS only; everything sits under `prefers-reduced-motion: no-preference`, so reduced motion shows the finished state. Two named easings: `--ebda-tech-ease` `cubic-bezier(.22,1,.36,1)` (the home) and `--ebda-tech-ease-calm` `cubic-bezier(.2,0,0,1)` (the company site, same as `--ebda-ease`); one per page. Never on the LCP element, never per letter, nothing loops.
- **Where the two sites differ (both kept)**: hero size (home `6vw/3.75rem`, company `9.3vw/10rem`), section heading and band depth (`.ebda-sec` vs `.ebda-sec-large`), easing (above), day muted (`#57534B`, the company's, vs `--ebda-cream-muted` `#6B645A`), header re-points its neutrals on the home and only background, text and line on the company site.
- **RTL and targets**: logical properties throughout; notifications are placed by `data-side` (`l`/`r`), which markup mirrors in Arabic. Any link or button inside these pieces keeps the 44 px floor.

## Fluid sizing (FLUID-SIZING-1, 2026-12-01)

Problem measured 2026-12-01: storefront content stops at a 1280 px cap and type is identical from 900 to 2560 px; the admin has 81 page-level `max-w-2xl..7xl` caps (content stops growing at 672-1280 px while the window keeps growing). Fix: size from the container and the window, not from frozen steps.

- **Fluid type and space** (`--ebda-fluid-text-*`, `--ebda-fluid-gutter|gap|section|card-pad`; `FLUID` in `tokens.ts`). Every value is `clamp(<rem min>, <rem> + <vw>, <rem max>)`: the minimum equals the fixed token (phones are unchanged), the maximum is reached near 1920 px, and the rem terms keep browser zoom and the user's font size working. Never pure `vw`. Caption stays 12 px (a floor, not a step). Leading stays unitless / the existing Arabic leading.
- **Page widths by page type** (`--ebda-page-full` = no cap, `--ebda-page-reading` = 56rem; classes `.ebda-page-full`, `.ebda-page-reading`, add `.ebda-page-center` to centre a reading page). `page-full`: lists, tables, dashboards, editors, orders. `page-reading`: long forms, settings, legal. A page picks one of the two; ad-hoc `max-w-*` caps on pages are gone.
- **Container queries** for components (`.ebda-cq` sets `container-type: inline-size`; `.ebda-cq-grid` auto-fits columns of `--ebda-cq-min`; `.ebda-cq-split` goes two columns at 40rem of the container). Cards, tables and editor panels adapt to their container, so the same component works in a narrow column and a wide page.
- **Wide tables** (TABLE-PINNED-ACTIONS-1222): every column stays at every desktop width; long text is cut with the full text on hover and focus. If the table still does not fit, its own box scrolls sideways, never the page, and the actions column stays pinned to the end edge on a solid ground, with a hairline only while columns are hidden behind it and keyboard-focused controls scrolled clear of it (`.ebda-table-scroll`, `.ebda-pin-end`, `watchPinnedTable`). On phones the pinned column's content takes at most 40vw. Inside the scrolling box the table header cannot stick below the page header; it sticks only to the box, when the box has a height limit.
- **Fixed on purpose**: tap targets 44 / 48 px (D12-016), sidebar width, icon sizes, radii, borders. Brand, RTL mirroring (logical properties only) and the one type family are untouched. Merchant storefront theme fonts and colours stay the merchant's.
- **Guards** (`src/guards.ts`): G9 counts raw page caps (`max-w-2xl..7xl`, `max-w-screen-*`, `max-w-[Npx|Nrem]`), G10 counts fixed px widths of 3+ digits (`w-[480px]`, `min-w-[320px]`). A consumer runs them with a per-file baseline that may only shrink (`baselineViolations`), so no new raw cap or fixed width can land while the old ones are removed. Reference implementation: the consumer's `admin-design-tokens` test.
- **Verification**: contact sheets at 390 / 820 / 1280 / 1440 / 1920 before vs after, impeccable pass and the controller's visual OK before a consumer merges (M06, UI-TRUST-1223).

## Do

- One filled gold primary action per view, at the inline-end of the page header; secondary beside it; destructive never first.
- One active-state language in navigation: soft gold tint + `-ink` text (+ a 3px start bar in the sidebar).
- A plan-gated feature shows an upgrade card (what it unlocks, which plan, an upgrade button), a lock badge in the nav, never an error and never a retry.
- Every empty / loading / error / locked state is designed; a real crash keeps the shell and never prints a JS message.
- Icon-only buttons carry `aria-label` and the icon set (no glyph characters); every switch and input has a programmatic label.
- An empty state the owner sees teaches the next step; a visitor never sees an empty section.
- A hidden thing looks muted, never struck through.

## Don't

- No raw Tailwind palette colours, hex literals, `text-[Npx]`, bare `rounded`, `tracking-*`, hover translate on buttons.
- No second font family, no Latin-only face beside Arabic text.
- No stacked cards of chrome before content; no three navigation systems on one screen.

## References adopted

| Reference | Take                                                                                                                        | Reject                                                                 | Why                                                            |
| --------- | --------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------- | -------------------------------------------------------------- |
| Shopify   | admin page shape (header, one primary action, resource list in a card), 8/12/16/24 density, status pill at the end of a row | cinematic black marketing track, thin display weights, black-pill CTAs | merchant-admin patterns fit; weight 330 is illegible in Arabic |
| Vercel    | hairline before shadow, flat default, square app controls vs pills on marketing, grey-text ladder, 12/16/24/32 rhythm       | negative tracking, mono eyebrows, mesh gradient                        | negative tracking breaks Arabic joining                        |
| Cursor    | warm neutral canvas, hierarchy by weight, 8/12/16 radii restraint                                                           | orange voltage, tight display tracking                                 | orange banned; tracking breaks Arabic                          |
| Apple     | few sizes with real jumps, 44px targets, 150-300ms motion with reduced-motion fallback, no chrome shadows                   | photography-first tiles, Action Blue, optical negative tracking        | blue and tracking conflict with brand and Arabic               |
| Claude    | cream + dark navy surfaces, generous reading leading                                                                        | coral CTA, slab serif display                                          | coral is orange-adjacent; no Arabic serif of equal quality     |
| Meta      | primary filled + outlined secondary pairing, tight radii for dense data                                                     | cobalt purchase blue, 100px app pills                                  | off brand                                                      |

## Guard rules

`src/guards.ts` exports G1-G7 and G9-G10 (raw palette, one-off sizes, hex, bare `rounded`, letter-spacing, self-styled nav items, text-glyph icons via `iconGlyphIssues`; `baselineViolations` checks a shrink-only baseline). A product runs them over its UI source in a unit test with a per-file
baseline that may only shrink; an empty baseline is the exit gate. Reference implementation: ebda-store `tests/unit/admin-design-tokens.test.ts`.

`src/glossary.ts` exports G8 (`glossaryIssues`): the banned-variant list of `design/copy-glossary.md` (Arabic auth and onboarding vocabulary) checked over each product's `messages/*.json` inside `GLOSSARY_SCOPES`; the product test lists any hit, no baseline (the namespaces start clean after the B1/B2 copy changes, or carry a shrink-only baseline until then).

## Snowfall (SNOW-EFFECT-1216)

A merchant may switch a seasonal falling-snow layer on for their storefront (default OFF). The component is `@ebda/foundation/snowfall` (pure: flake count, sizes and positions are deterministic, plus the `snowGate` decision) and `@ebda/foundation/snow.css` (CSS transforms only, a fixed layer). Rules: never on checkout, cart, account, auth or order pages; nothing when `prefers-reduced-motion: reduce`; paused while the tab is hidden; 18 flakes (low) or 32 (medium), never more than 40; flakes 14-25 px; the layer is `aria-hidden`, `pointer-events: none`, above the page (z 40) and below dialogs; the start edge is logical (`inset-inline-start`) and the drift symmetric, so RTL and LTR match; the host loads it after idle and not at all when the switch is off (zero bytes). Colour is a pale ice blue with a hairline dark edge so it reads on a white page too; it is not an accent and never orange.
