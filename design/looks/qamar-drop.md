# Qamar look 4: Drop (streetwear)

Ruling STREETWEAR-DIRECTION-1216 (Ahmad, 2026-12-16): streetwear is the FOURTH Qamar look, id `qamar.drop`, built as data in the Store's look registry. This is the foundation-first design step (rule M07): the direction, its tokens and what it must never do. The Store pins this version, then builds the look; Ahmad sees the side-by-side at 390 and 1280 px before anything merges (rule M06).

A merchant storefront look keeps its own fonts and colours (design/DESIGN.md, first paragraph): nothing here changes an Ebda product's tokens. This file is the single description of the direction so the registry, the setup preview, the demo store and the marketing copy all read the same thing.

## Who and when

A shop that sells sneakers, hoodies and limited drops, to shoppers on a phone, usually in the evening, scrolling a feed for the next release. The first screen is the new drop, not the brand story. It reads as a street label, not a department store: loud type, hard edges, one colour that means "look here".

## Tokens

| Role                 | Value                                                                             | Why                                                                                                           |
| -------------------- | --------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| page                 | `#0F0F10`                                                                         | near-black ground, the photo carries the colour                                                               |
| surface              | `#18181A`                                                                         | cards, the footer, the band behind a product photo                                                            |
| ink                  | `#F2EFE8`                                                                         | bone, not pure white: softer than `#FFF` on black, 16:1 on the page                                           |
| muted                | `#9A978F`                                                                         | 6.6:1 on the page, 6.0:1 on the surface (AA for small text)                                                   |
| line                 | `#2C2C2F`                                                                         | hairlines, one step above the surface                                                                         |
| primary / accent     | `#C6F432`                                                                         | acid lime: the price drop, the badge, the primary button, the wordmark's Latin line. ONE accent, never orange |
| onPrimary / onAccent | `#0F0F10`                                                                         | ink on lime 15:1, lime on the page 15:1                                                                       |
| radius               | `none`                                                                            | square corners everywhere                                                                                     |
| density              | `compact`                                                                         | a tight grid: 4 columns on desktop, 2 on a phone                                                              |
| imageRatio           | `4/5`                                                                             | portrait product photos                                                                                       |
| motion               | `expressive`                                                                      | the card lifts on hover; reduced motion forces none                                                           |
| display              | Anton (Latin, one heavy condensed weight) over Lalezar (Arabic poster face)       | heavy condensed caps; Lalezar already ships for the Lookbook, so only Anton is new                            |
| body                 | IBM Plex Sans Arabic                                                              | the same Arabic body as the other Qamar looks                                                                 |
| wordmark             | `xl` stack: display name over a tracked Latin line in lime                        | a street label, not a boutique script                                                                         |
| card                 | `cardCta: quiet`, `cardHover: lift`, `overPhotoChrome: bare`, `cardBadge: accent` | the card is the link; no "View" slab; the heart is a bare glyph; sale and new chips are lime with ink         |

## The home (section registry only, no new section type)

1. Hero, full-bleed, copy at the bottom-start corner (the merchant's slider or single choice stays their content).
2. "New drop" / «الدروب الجديد»: featured collection of the 8 newest, 4 columns, 2 on a phone.
3. Categories as chips, tight above, none below.
4. "Restock" / «رجع تاني»: product carousel of 12.
5. Editorial collage, then the brand story.

Copy (Egyptian, short): for whom «لمحل ستريت وير: سنيكرز وهوديز ودروب.» / "For a streetwear shop: sneakers, hoodies, drops."; idea «الدروب الجديد في الأول.» / "The new drop comes first."

## Must never

- Orange, or a lime that drifts yellow-orange on a phone (`#C6F432` is the fixed value; check on a real phone render).
- Lime as body text or as a background for long copy: it marks one thing per screen.
- Rounded corners, soft shadows, glass or gradient text (hard edges are the look).
- A system display face as the headline voice: Anton and Lalezar are loaded, never faked with the platform sans.
- Tracking tighter than -0.02em on Anton (it is already dense); Arabic headings are never letter-spaced.
- A lime button on a white photo: the product photo sits on the surface band (`#18181A`), the lime stays on dark ground.

## Risks to look at in the side-by-side

1. White-background product photos on a near-black page: they read as bright tiles; the card keeps the photo on its own surface band and the grid gap is tight so the tiles form one rhythm.
2. Heavy condensed Latin next to the heavy Arabic poster face: the mixed-script heading (Latin brand name inside an Arabic line) must sit on one baseline and weight; Anton has no Arabic cut, so Arabic always falls to Lalezar.
3. Lime on white: only on the dark ground; any lime element placed over a light photo area gets the ink outline (`onAccent`), checked at 390 and 1280.
