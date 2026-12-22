#!/usr/bin/env node
// Performance habits guard (standard: docs/standard/performance-habits.md; constitution rule 2). Five habits that cost money or
// seconds and that review keeps missing. A RATCHET: what a repo already has is written down once per file, and only a NEW case fails.
//   node perf-habits-guard.mjs [--root .] [--baseline perf-habits.baseline.json]   check
//   node perf-habits-guard.mjs --init      write the baseline (refused when one exists)
//   node perf-habits-guard.mjs --lower     lower the baseline to what is there now (never raises or adds an entry)
// Exit 0 clean, 1 findings, 2 bad usage. A scan that finds no source file is a failure, never green. Plain Node >= 20.
// These are text checks: they see the usual spelling of each habit, not every way to write it.
import { existsSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

const SKIP_DIRS = new Set(['node_modules', '.git', 'dist', 'build', 'out', '.next', '.open-next', '.wrangler', '.turbo', 'coverage', 'vendor']);
const SOURCE = /\.[cm]?[jt]sx?$/;
const TEST = /(^|\/)(__tests__|tests?|e2e|fixtures)\/|\.(test|spec)\.[cm]?[jt]sx?$/;
const TEXT = /\.([cm]?[jt]sx?|json|jsonc|css|scss|html|astro|vue|svelte|toml|sh)$/;
const NOT_A_USE = /(^|\/)(package(-lock)?\.json|pnpm-lock\.yaml|yarn\.lock)$/;

const count = (text, re) => (text.match(re) ?? []).length;
const stripComments = (s) => s.replace(/\/\*[\s\S]*?\*\//g, '').replace(/(^|[^:'"\\])\/\/.*$/gm, '$1');

/** 1. A spinner where the content is loading (a skeleton belongs there). A spinner inside a button is fine. */
export function spinnerForLoading(src) {
  const cond = /\b\w*(?:[Ll]oading|[Pp]ending)\w*\s*\)?\s*(?:&&|\?|\)\s*(?:\{\s*)?return\b)\s*\(?/g;
  const spinner = /^(?:\s*<(?![Bb]utton\b)[A-Za-z][\w.]*(?:\s[^<>]*)?>){0,3}?\s*<(?!button\b|\w*Button\b)(?:[\w.]*(?:Spinner|Loader2?)\b|[A-Za-z][\w.]*\s[^<>]*animate-spin)/;
  let n = 0;
  for (const m of src.matchAll(cond)) {
    const before = src.slice(0, m.index);
    const last = (re) => [...before.matchAll(re)].at(-1)?.index ?? -1;
    const inButton = last(/<(?:button|\w*Button)\b/g) > last(/<\/(?:button|\w*Button)\b/g);
    if (!inButton && spinner.test(src.slice(m.index + m[0].length, m.index + m[0].length + 300))) n++;
  }
  return n;
}

/** 2. A search box that fetches without cancelling the older request. */
export function searchWithoutCancel(src) {
  const searches = /const\s*\[\s*(?:\w*(?:[Ss]earch|[Qq]uery)\w*|q)\s*,/.test(src);
  const fetches = /useEffect\s*\(/.test(src) && /\b(?:fetch|apiGet|api\.get)\s*(?:<[^()]*>)?\(/.test(src);
  return searches && fetches && !/\bAbortController\b|\bsignal\b|\buseQuery\b|\buseSWR\b|\buseInfiniteQuery\b/.test(src) ? 1 : 0;
}

/** 3. An order list paged by offset (every page reads all the rows before it). Only files with "order" in their path. */
export function offsetOrderList(src, path) {
  // "order" as a word of the path: not "reorder" or "border".
  if (!/(?:^|[/._[-])[Oo]rders?|[a-z]Order/.test(path)) return 0;
  return count(src, /\.offset\s*\(|\bOFFSET\s+(?:\?|\$|\d|:)|\bskip\s*:/g);
}

/** 5. A stale cache refreshed in the background with nothing that shares one refresh between the requests waiting for it. */
export function unsharedStaleRefresh(src) {
  const stale = /\bwaitUntil\s*\(/.test(src) && /\bstale\b|\bisStale\b|staleWhileRevalidate/i.test(src);
  return stale && !/in[_-]?flight|single[_-]?flight|refreshing\.(?:get|has)\b|pending\.(?:get|has)\b/i.test(src) ? 1 : 0;
}

function walk(root) {
  const out = [];
  const rec = (dir) => {
    for (const e of readdirSync(dir, { withFileTypes: true })) {
      const abs = join(dir, e.name);
      if (e.isDirectory()) {
        if (!SKIP_DIRS.has(e.name)) rec(abs);
      } else if (e.isFile() && TEXT.test(e.name)) out.push(relative(root, abs).split('\\').join('/'));
    }
  };
  rec(root);
  return out;
}

/** 4. A runtime dependency that nothing in its package names. */
function unusedPackages(root, files) {
  const out = {};
  const manifests = files.filter((f) => /(^|\/)package\.json$/.test(f));
  const read = new Map();
  const text = (f) => read.get(f) ?? read.set(f, readFileSync(join(root, f), 'utf8')).get(f);
  for (const manifest of manifests) {
    const dir = manifest.slice(0, -'package.json'.length);
    const pkg = JSON.parse(text(manifest));
    const deps = Object.keys(pkg.dependencies ?? {}).filter((d) => !d.startsWith('@types/'));
    if (!deps.length) continue;
    const own = files.filter((f) => f.startsWith(dir) && !NOT_A_USE.test(f));
    const scripts = Object.values(pkg.scripts ?? {}).join('\n');
    const unused = deps.filter((dep) => {
      // Needed as a peer, never imported by the app's own code.
      if (dep === 'react-dom' && deps.includes('next')) return false;
      const name = dep.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
      const use = new RegExp(`['"\`]${name}(?:/[^'"\`]*)?['"\`]`);
      return !new RegExp(`(^|\\s)${name}(\\s|$)`).test(scripts) && !own.some((f) => use.test(text(f)));
    });
    if (unused.length) out[manifest] = unused;
  }
  return out;
}

/** Returns { scanned, found: { rule: { file: count } }, names: { manifest: [unused] } }. */
export function scan(root) {
  const files = walk(root);
  const found = { 'spinner-for-loading': {}, 'search-without-cancel': {}, 'offset-order-list': {}, 'unused-package': {}, 'unshared-stale-refresh': {} };
  let scanned = 0;
  for (const f of files) {
    if (!SOURCE.test(f) || TEST.test(f) || f.endsWith('.d.ts')) continue;
    scanned++;
    const src = stripComments(readFileSync(join(root, f), 'utf8'));
    const add = (rule, n) => n && (found[rule][f] = n);
    add('spinner-for-loading', spinnerForLoading(src));
    add('search-without-cancel', searchWithoutCancel(src));
    add('offset-order-list', offsetOrderList(src, f));
    add('unshared-stale-refresh', unsharedStaleRefresh(src));
  }
  const names = unusedPackages(root, files);
  for (const [manifest, deps] of Object.entries(names)) found['unused-package'][manifest] = deps.length;
  return { scanned, found, names };
}

/** New cases (above the baseline) and baseline entries that are now higher than needed. */
export function compare(found, baseline) {
  const problems = [];
  const slack = [];
  for (const [rule, files] of Object.entries(found)) {
    for (const [file, n] of Object.entries(files)) {
      const allowed = baseline[rule]?.[file] ?? 0;
      if (n > allowed) problems.push({ rule, file, n, allowed });
    }
    for (const [file, allowed] of Object.entries(baseline[rule] ?? {})) {
      if ((files[file] ?? 0) < allowed) slack.push({ rule, file, n: files[file] ?? 0, allowed });
    }
  }
  return { problems, slack };
}

export function lowered(found, baseline) {
  const out = {};
  for (const [rule, files] of Object.entries(baseline)) {
    out[rule] = {};
    for (const [file, allowed] of Object.entries(files)) {
      const n = Math.min(allowed, found[rule]?.[file] ?? 0);
      if (n) out[rule][file] = n;
    }
  }
  return out;
}

export function main(argv, log = console.log) {
  const opts = { root: '.', baseline: null, mode: 'check' };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--root' && argv[i + 1]) opts.root = argv[++i];
    else if (argv[i] === '--baseline' && argv[i + 1]) opts.baseline = argv[++i];
    else if (argv[i] === '--init' || argv[i] === '--lower') opts.mode = argv[i].slice(2);
    else {
      log(`perf-habits: bad argument ${argv[i]}`);
      return 2;
    }
  }
  const path = opts.baseline ?? join(opts.root, 'perf-habits.baseline.json');
  if (!existsSync(opts.root)) {
    log(`perf-habits: no such folder ${opts.root}`);
    return 2;
  }
  const { scanned, found, names } = scan(opts.root);
  if (!scanned) {
    log('perf-habits: FAIL, no source file was scanned');
    return 1;
  }
  const save = (data) => writeFileSync(path, `${JSON.stringify(data, null, 2)}\n`);
  if (opts.mode === 'init') {
    if (existsSync(path)) {
      log(`perf-habits: ${path} exists; --init never replaces it`);
      return 2;
    }
    save(found);
    log(`perf-habits: baseline written from ${scanned} files`);
    return 0;
  }
  if (!existsSync(path)) {
    log(`perf-habits: FAIL, no baseline at ${path} (first adoption: --init)`);
    return 1;
  }
  const baseline = JSON.parse(readFileSync(path, 'utf8'));
  if (opts.mode === 'lower') {
    save(lowered(found, baseline));
    log('perf-habits: baseline lowered');
    return 0;
  }
  const { problems, slack } = compare(found, baseline);
  for (const p of problems) {
    const which = p.rule === 'unused-package' ? ` (${names[p.file].join(', ')})` : '';
    log(`FAIL ${p.rule}: ${p.file} has ${p.n}, allowed ${p.allowed}${which}`);
  }
  if (slack.length) log(`note: ${slack.length} baseline entries can go down (--lower)`);
  if (!problems.length) log(`perf-habits: clean, ${scanned} files`);
  return problems.length ? 1 : 0;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) process.exit(main(process.argv.slice(2)));
