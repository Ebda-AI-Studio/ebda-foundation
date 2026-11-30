import { createHash } from 'node:crypto';
import { BRAND_ASSET_SHA256 } from './brand-assets';

/**
 * Design language v2.1 guards (docs: design/DESIGN.md "Banned" + "Guards"). Pure functions over source text; a product's unit test walks its CSS / TS / HTML
 * and fails on any issue. Escape hatch (reason REQUIRED): `/* design-allow: <rule> - <why> *\/` on the same line or the line above.
 *
 *   bg-grid / bg-glow / glass / orb / gradient-text   banned AI-tell backgrounds (cssIssues)
 *   ar-letter-spacing                                 letter-spacing on Arabic (arabicSpacingIssues)
 *   ornament                                          Arabic-Islamic ornament assets (ornamentIssues, BRAND-TECH-1)
 *   logo-parity                                       product logo/favicon bytes differ from assets/brand (logoParityIssues, LOGO-KEEP-1)
 *   link                                              dead "#", admin hosts, coming-soon linked as live (linkIssues)
 */
export interface Issue { rule: string; line: number; text: string }

const allowed = (lines: string[], i: number, rule: string): boolean => {
  const re = new RegExp(`design-allow:\\s*${rule}\\s*-\\s*\\S`);
  return re.test(lines[i] ?? '') || re.test(lines[i - 1] ?? '');
};

const CSS_RULES: Array<{ rule: string; re: RegExp }> = [
  { rule: 'bg-grid', re: /repeating-(?:linear|radial|conic)-gradient\(/ },
  { rule: 'bg-glow', re: /(?<![\w-])radial-gradient\(/ },
  { rule: 'glass', re: /(?<![\w-])(?:-webkit-)?backdrop-filter\s*:/ },
  { rule: 'orb', re: /(?<![\w-])filter\s*:[^;]*blur\(/ },
  { rule: 'gradient-text', re: /background-clip\s*:\s*text|-webkit-background-clip\s*:\s*text|-webkit-text-fill-color\s*:\s*transparent/ },
];

/** Banned backgrounds and effects in consumer CSS (also works on CSS inside a TS template string). A two-layer linear-gradient grid is caught via `background-size`. */
export function cssIssues(src: string): Issue[] {
  const lines = src.split('\n');
  const out: Issue[] = [];
  lines.forEach((text, i) => {
    for (const { rule, re } of CSS_RULES) if (re.test(text) && !allowed(lines, i, rule)) out.push({ rule, line: i + 1, text: text.trim().slice(0, 120) });
    // grid made of two linear-gradients tiled with background-size
    if (/linear-gradient\([^)]*\)\s*,\s*linear-gradient\(/.test(text) && /background-size/.test(lines.slice(i, i + 3).join(' ')) && !allowed(lines, i, 'bg-grid'))
      out.push({ rule: 'bg-grid', line: i + 1, text: text.trim().slice(0, 120) });
  });
  return out;
}

const AR_SCOPE = /:lang\(\s*ar\s*\)|\[lang\s*[|^]?=\s*["']?ar|\[dir\s*=\s*["']?rtl/;
const LATIN_SCOPE = /:lang\(\s*en\s*\)|\[lang\s*[|^]?=\s*["']?en/;

/**
 * No letter-spacing on Arabic (it breaks joining). Fails when (a) a rule scoped to :lang(ar)/[dir=rtl] sets a non-zero letter-spacing, or
 * (b) an unscoped rule sets a NEGATIVE letter-spacing and the file has no ar-scoped `letter-spacing: 0|normal` reset (the accounts h1 bug, -0.256px).
 */
export function arabicSpacingIssues(css: string): Issue[] {
  const out: Issue[] = [];
  const hasReset = /(?:\:lang\(\s*ar\s*\)|\[lang\s*[|^]?=\s*["']?ar)[^{}]*\{[^{}]*letter-spacing\s*:\s*(?:0(?:px|em|rem)?|normal)\s*[;}]/.test(css);
  const re = /([^{}]+)\{([^{}]*)\}/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(css))) {
    const selector = m[1]!.trim();
    const ls = /letter-spacing\s*:\s*([^;}]+)/.exec(m[2]!);
    if (!ls) continue;
    const v = ls[1]!.trim();
    const zero = /^(?:0(?:\.0+)?(?:px|em|rem)?|normal)$/.test(v);
    const negative = /^-/.test(v);
    const line = css.slice(0, m.index + m[0].indexOf('letter-spacing')).split('\n').length;
    const lines = css.split('\n');
    if (allowed(lines, line - 1, 'ar-letter-spacing')) continue;
    if (AR_SCOPE.test(selector) && !zero) out.push({ rule: 'ar-letter-spacing', line, text: `${selector} { letter-spacing: ${v} }` });
    else if (!AR_SCOPE.test(selector) && !LATIN_SCOPE.test(selector) && negative && !hasReset) out.push({ rule: 'ar-letter-spacing', line, text: `${selector} { letter-spacing: ${v} } (applies to Arabic; scope to :lang(en) or add html:lang(ar) { letter-spacing: 0 })` });
  }
  return out;
}

/** Arabic-Islamic ornament (BRAND-TECH-1): a file name or a reference to girih / medallion / arabesque / mashrabiya / muqarnas / tessellation / tess / medal. `files` = path -> text (assets: path only, empty text). */
export const ORNAMENT_RE = /girih|medallion|arabesque|mashrabiya|muqarnas|tessellat|islamic[-_ ]?(?:pattern|ornament|geometr)|\.(?:tess|medal)\b|[-_/](?:tess|medal)[-_.]/i;
export function ornamentIssues(files: Record<string, string>): Issue[] {
  const out: Issue[] = [];
  for (const [path, text] of Object.entries(files)) {
    if (ORNAMENT_RE.test(path)) out.push({ rule: 'ornament', line: 0, text: path });
    const lines = text.split('\n');
    lines.forEach((l, i) => {
      if (ORNAMENT_RE.test(l) && !allowed(lines, i, 'ornament')) out.push({ rule: 'ornament', line: i + 1, text: `${path}: ${l.trim().slice(0, 100)}` });
    });
  }
  return out;
}

/** Hash of a file as stored in `BRAND_ASSET_SHA256`. */
export const sha256 = (bytes: Uint8Array | string): string => createHash('sha256').update(bytes).digest('hex');

/**
 * Logo parity (LOGO-KEEP-1): `product` maps a product file path to the assets/brand file it must equal, e.g. `{ 'public/logo.svg': '03d-symbol-gold.svg' }`;
 * `read` returns the product file's bytes (undefined = missing). The favicon file `05d-favicon-32.svg` is for the favicon only, never a header mark.
 */
export function logoParityIssues(product: Record<string, string>, read: (path: string) => Uint8Array | undefined): Issue[] {
  const out: Issue[] = [];
  for (const [path, brandFile] of Object.entries(product)) {
    const want = (BRAND_ASSET_SHA256 as Record<string, string>)[brandFile];
    const bytes = read(path);
    if (!want) out.push({ rule: 'logo-parity', line: 0, text: `${path}: unknown brand file ${brandFile}` });
    else if (!bytes) out.push({ rule: 'logo-parity', line: 0, text: `${path}: missing` });
    else if (sha256(bytes) !== want) out.push({ rule: 'logo-parity', line: 0, text: `${path}: differs from assets/brand/${brandFile}` });
  }
  return out;
}

/** Marketing / company-site links: no empty or "#" href, no admin or API host, no coming-soon product linked as live (`comingSoon` = hrefs or substrings that are not live yet). */
export function linkIssues(html: string, comingSoon: readonly string[] = []): Issue[] {
  const out: Issue[] = [];
  const lines = html.split('\n');
  lines.forEach((l, i) => {
    for (const m of l.matchAll(/<a\b[^>]*\bhref=(?:"([^"]*)"|'([^']*)')/g)) {
      const href = (m[1] ?? m[2] ?? '').trim();
      const bad = href === '' || href === '#' || /^javascript:/i.test(href) ? 'dead link'
        : /(?:^|\/\/)(?:admin|api)\.ebda\.app|\/admin(?:\/|$)/i.test(href) ? 'admin/app link on a public page'
        : comingSoon.some((c) => href.includes(c)) ? 'coming-soon linked as live' : '';
      if (bad && !allowed(lines, i, 'link')) out.push({ rule: 'link', line: i + 1, text: `${bad}: ${href}` });
    }
  });
  return out;
}
