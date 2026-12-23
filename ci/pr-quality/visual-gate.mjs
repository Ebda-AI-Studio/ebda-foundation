#!/usr/bin/env node
// Visual-direction gate (canon M06, DECISIONS UI-TRUST-1223: the controller approves a design direction once, then side-by-side vs references; never merge visual work unreviewed).
// A PR whose changed files match `paths` (minus `exclude`) in visual-paths.json needs, in the PR body:
//   Direction: <id>                 the approved direction id (e.g. D-GOLD-2), not a placeholder
//   Side-by-side: <https://...>     link to the side-by-side sheet vs the references
// SHEET-WORDS-1223: a PR whose visual files differ only in visible words needs neither line. That is read from the changed files themselves
// (visual-words.mjs), never from the PR text; anything that cannot be fetched or read asks for the lines.
// CLI: node visual-gate.mjs [--config <visual-paths.json>] [--directions <directions.json: {"ids":[...]}>]  (with --directions the id must be in the list; without it the id is only format-checked); env PR_BODY, CHANGED_FILES (newline list). Words-only reads the files through the GitHub API (GITHUB_EVENT_PATH, GITHUB_TOKEN) or, for a local
// check, `--git <base> <head>` in the repository.
// Exit 1 + one line per problem. An unreadable/invalid config FAILS (unknown is not pass: a guard that silently loads no paths passes everything).
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { githubChange, gitChange, allWordsOnly } from './visual-words.mjs';

const PLACEHOLDER = /^(?:n\/?a|none|tbd|todo|id|<[^>]*>|\.\.\.|-)$/i;

/** glob -> RegExp: ** any depth, * within a segment, {a,b} alternation */
export function globToRegex(glob) {
  let re = '';
  for (let i = 0; i < glob.length; i++) {
    const c = glob[i];
    if (c === '*') {
      if (glob[i + 1] === '*') {
        if (glob[i + 2] === '/') { re += '(?:.*/)?'; i += 2; } else { re += '.*'; i += 1; }
      } else re += '[^/]*';
    } else if (c === '{') { re += '(?:'; }
    else if (c === '}') { re += ')'; }
    else if (c === ',' && /\{[^}]*$/.test(glob.slice(0, i + 1))) { re += '|'; }
    else if (/[.+?^$()|[\]\\]/.test(c)) re += '\\' + c;
    else re += c;
  }
  return new RegExp(`^${re}$`);
}

export function loadConfig(path) {
  const cfg = JSON.parse(readFileSync(path, 'utf8'));
  if (!Array.isArray(cfg.paths) || cfg.paths.length === 0 || !cfg.paths.every((p) => typeof p === 'string')) throw new Error('"paths" must be a non-empty string array');
  if (cfg.exclude !== undefined && !(Array.isArray(cfg.exclude) && cfg.exclude.every((p) => typeof p === 'string'))) throw new Error('"exclude" must be a string array');
  return { paths: cfg.paths, exclude: cfg.exclude ?? [] };
}

export function visualFiles(files, { paths, exclude = [] }) {
  const inc = paths.map(globToRegex); const exc = exclude.map(globToRegex);
  return files.filter((f) => inc.some((r) => r.test(f)) && !exc.some((r) => r.test(f)));
}

// strip fenced code and HTML comments until stable (a single pass leaves `<!<!-- -->--` behind); an unterminated `<!--` hides the rest of the body
export const prose = (b) => {
  let prev;
  let out = b;
  do { prev = out; out = out.replace(/```[\s\S]*?```/g, '').replace(/<!--[\s\S]*?-->/g, ''); } while (out !== prev);
  return out.replace(/<!--[\s\S]*$/, '');
};

export function checkVisualPr({ body = '', files = [], config, directions = null }) {
  const hit = visualFiles(files, config);
  if (hit.length === 0) return [];
  const problems = [];
  const b = prose(body);
  const d = /^\s*(?:[-*]\s*)?Direction:\s*(\S.*?)\s*$/im.exec(b);
  if (!d || PLACEHOLDER.test(d[1])) problems.push(`visual PR (${hit.slice(0, 3).join(', ')}${hit.length > 3 ? ', ...' : ''}): missing "Direction: <approved direction id>" in the PR body`);
  else if (directions && !directions.includes(d[1].trim())) problems.push(`visual PR: Direction "${d[1].trim()}" is not in the approved list (${directions.join(', ') || 'empty'})`);
  const s = /^\s*(?:[-*]\s*)?Side-by-side:\s*<?(https:\/\/[^\s>]+)>?\s*$/im.exec(b);
  if (!s) problems.push('visual PR: missing "Side-by-side: https://<link to the side-by-side sheet vs the references>" in the PR body');
  return problems;
}

async function main() {
  const i = process.argv.indexOf('--config');
  const cfgPath = i > 0 ? process.argv[i + 1] : new URL('./visual-paths.json', import.meta.url).pathname;
  let config;
  try { config = loadConfig(cfgPath); } catch (e) { console.error(`visual-gate: cannot load ${cfgPath}: ${e.message}`); process.exit(1); }
  let directions = null;
  const di = process.argv.indexOf('--directions');
  if (di > 0) {
    try {
      const j = JSON.parse(readFileSync(process.argv[di + 1], 'utf8'));
      if (!Array.isArray(j.ids) || !j.ids.every((x) => typeof x === 'string')) throw new Error('"ids" must be a string array');
      directions = j.ids;
    } catch (e) { console.error(`visual-gate: cannot load ${process.argv[di + 1]}: ${e.message}`); process.exit(1); }
  }
  const files = (process.env.CHANGED_FILES ?? '').split('\n').map((x) => x.trim()).filter(Boolean);
  const problems = checkVisualPr({ body: process.env.PR_BODY ?? '', files, config, directions });
  // the API is read only by the workflow step, which sets PR; anywhere else `--git` is the way in
  if (problems.length && (process.env.PR || process.argv.includes('--git'))) {
    const g = process.argv.indexOf('--git');
    try {
      const change = g > 0 ? gitChange(process.argv[g + 1], process.argv[g + 2]) : await githubChange(process.env);
      if (await allWordsOnly(visualFiles(files, config), change)) {
        console.log('visual-gate: ok (words only)');
        return;
      }
    } catch (e) {
      console.log(`visual-gate: could not tell whether only words changed (${e.message})`);
    }
  }
  if (problems.length) { for (const p of problems) console.error(`visual-gate: ${p}`); process.exit(1); }
  console.log('visual-gate: ok');
}
if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) await main();
