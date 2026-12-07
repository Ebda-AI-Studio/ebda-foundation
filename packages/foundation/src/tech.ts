/** Tech language (rulings HERO-OK-1, SITES-TECH-ROLLOUT-1): values lifted unchanged from the approved ebda.app home. `tech.css` is the CSS; a test pins both. */
export const TECH = {
  canvas: '#0A0B0C',
  panel: '#121415',
  raise: '#181B1C',
  line: '#2F3435',
  lineStrong: '#6F7775',
  fg: '#F3F5F4',
  muted: '#A9B1AF',
  lift: '#CBA873',
  /** motion language, seconds (CSS custom properties --ebda-tech-*) */
  motion: { step: 0.4, lineDur: 0.25, delay: 0.5, stagger: 0.8, snapPx: 8 },
  /** hero chips: 152px wide, 14px from the product, 3 of 4 on phones */
  events: { widthPx: 152, gapPx: 14, phoneCount: 3, total: 4 },
  /** brass light: closest-side radial, alpha at 0 / 58% / 74% */
  light: { rgb: '203 168 115', alpha: [0.22, 0.07, 0] as const, stops: [0, 58, 74] as const },
} as const;
