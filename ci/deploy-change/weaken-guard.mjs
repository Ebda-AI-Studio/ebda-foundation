#!/usr/bin/env node
// Weaken guard (canon D07-008 / D07-011): a diff that WEAKENS a deploy workflow needs the `deploy-change` label. Without it the label rule is backwards:
// adding a deploy step is free to review, deleting the safety around the deploy was not caught at all.
// A workflow is weakened when, comparing the base file with the PR's file, a control is gone or switched off:
//   verify        steps/jobs that verify the live deploy (deploy-verify, headers-live, "verify")
//   rollback      steps/jobs that roll back (`rollback`)
//   health-commit steps that wait on /health or on the deployed commit
//   smoke         smoke steps/jobs
//   needs         a job's `needs:` lost an entry (ordering) or the job that others depend on was removed
//   workflow      the deploy workflow file is deleted
// "Gone" = fewer units of that control than before; "switched off" = more units that are `if: false` (false, 0, ${{ false }}) or `continue-on-error: true`
// than before (a step, or the job that holds it). A job counts as a unit when its id or `name:` names the control; a step counts when its name/uses/run does.
// The YAML subset parsed here is the one workflows use (no anchors): jobs at indent 2, job keys at 4, steps `- ` at 6. No YAML dependency.
// CLI: node weaken-guard.mjs --base <sha> --labels '<json array>' [--config <weaken-paths.json>]   exit 0 ok / not applicable, 1 weakened and the label is missing, 2 unreadable.
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

export const CONTROLS = {
  verify: /deploy-verify|verify[-_ ]?(prod|deploy|live)|headers-live|\bverify\b/i,
  rollback: /\brollback\b/i,
  'health-commit': /\/health\b|wait[-_ ]for[-_ ](the[-_ ])?(deploy|commit|health)/i,
  smoke: /\bsmoke\b/i,
};

const indentOf = (l) => l.length - l.trimStart().length;
const strip = (v) => v.replace(/\s+#.*$/, '').trim().replace(/^["']|["']$/g, '');
const isOff = (ifv, coe) => (ifv !== null && /^(?:\$\{\{\s*)?(?:false|0)(?:\s*\}\})?$/i.test(ifv)) || (coe !== null && /^(?:\$\{\{\s*)?true(?:\s*\}\})?$/i.test(coe));

/** parse the jobs of a workflow: [{ id, name, needs:[...], off, steps:[{ text, off }] }] */
export function parseJobs(text) {
  const lines = text.split('\n');
  const ji = lines.findIndex((l) => /^jobs:\s*$/.test(l));
  if (ji < 0) return [];
  const jobs = [];
  let cur = null;
  for (let i = ji + 1; i < lines.length; i++) {
    const l = lines[i];
    if (l.trim() === '' || l.trim().startsWith('#')) { if (cur) cur.lines.push(l); continue; }
    if (indentOf(l) === 0) break;
    const m = /^ {2}([\w-]+):\s*$/.exec(l);
    if (m) { cur = { id: m[1], lines: [] }; jobs.push(cur); continue; }
    cur?.lines.push(l);
  }
  return jobs.map((j) => {
    const key = (k, ind) => { for (const l of j.lines) { const m = new RegExp(`^ {${ind}}${k}:\\s*(.*)$`).exec(l); if (m) return strip(m[1]); } return null; };
    const needs = [];
    const nl = j.lines.findIndex((l) => /^ {4}needs:/.test(l));
    if (nl >= 0) {
      const inline = strip(/^ {4}needs:\s*(.*)$/.exec(j.lines[nl])[1]);
      if (inline) needs.push(...inline.replace(/[[\]]/g, '').split(',').map((x) => x.trim().replace(/^["']|["']$/g, '')).filter(Boolean));
      else for (let k = nl + 1; k < j.lines.length && (j.lines[k].trim() === '' || indentOf(j.lines[k]) > 4); k++) { const m = /^\s*-\s*(\S+)/.exec(j.lines[k]); if (m) needs.push(strip(m[1])); }
    }
    const steps = [];
    const si = j.lines.findIndex((l) => /^ {4}steps:\s*$/.test(l));
    if (si >= 0) {
      let step = null;
      for (let k = si + 1; k < j.lines.length; k++) {
        const l = j.lines[k];
        if (l.trim() !== '' && indentOf(l) <= 4) break;
        if (/^ {6}-\s/.test(l)) { step = { lines: [l] }; steps.push(step); } else step?.lines.push(l);
      }
    }
    return {
      id: j.id,
      name: key('name', 4) ?? '',
      needs,
      off: isOff(key('if', 4), key('continue-on-error', 4)),
      steps: steps.map((s) => {
        const first = s.lines[0].replace(/^ {6}-\s/, '        ');
        const own = [first, ...s.lines.slice(1)];
        const k = (n) => { for (const l of own) { const m = new RegExp(`^ {8}${n}:\\s*(.*)$`).exec(l); if (m) return strip(m[1]); } return null; };
        return { text: s.lines.join('\n'), off: isOff(k('if'), k('continue-on-error')) };
      }),
    };
  });
}

/** per control: how many units exist and how many of them are switched off */
export function tally(jobs) {
  const t = Object.fromEntries(Object.keys(CONTROLS).map((c) => [c, { n: 0, off: 0 }]));
  for (const j of jobs) {
    for (const [c, re] of Object.entries(CONTROLS)) {
      if (re.test(`${j.id} ${j.name}`)) { t[c].n++; if (j.off) t[c].off++; }
      for (const s of j.steps) if (re.test(s.text)) { t[c].n++; if (s.off || j.off) t[c].off++; }
    }
  }
  return t;
}

/** the controls a deploy workflow lost or switched off between `before` and `after` ('' after = the file was deleted) */
export function weakened(before, after) {
  if (before.trim() === '') return [];
  if (after.trim() === '') return ['workflow (the deploy workflow was deleted)'];
  const out = [];
  const b = parseJobs(before), a = parseJobs(after);
  const tb = tally(b), ta = tally(a);
  for (const c of Object.keys(CONTROLS)) {
    if (ta[c].n < tb[c].n) out.push(`${c} (removed: ${tb[c].n} -> ${ta[c].n})`);
    else if (ta[c].off > tb[c].off) out.push(`${c} (switched off with if: false / continue-on-error)`);
  }
  for (const jb of b) {
    if (jb.needs.length === 0) continue;
    const ja = a.find((x) => x.id === jb.id);
    if (!ja) continue; // a removed job is judged by the control tally above and by the jobs that needed it
    const lost = jb.needs.filter((n) => !ja.needs.includes(n));
    if (lost.length) out.push(`needs (job ${jb.id} no longer needs ${lost.join(', ')})`);
  }
  for (const jb of b) {
    if (a.some((x) => x.id === jb.id)) continue;
    const dependents = b.filter((x) => x.needs.includes(jb.id) && a.some((y) => y.id === x.id));
    if (dependents.length) out.push(`needs (job ${jb.id} was removed; ${dependents.map((d) => d.id).join(', ')} depended on it)`);
  }
  return out;
}

const cleanEnv = () => Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_')));
const git = (...a) => execFileSync('git', a, { encoding: 'utf8', env: cleanEnv(), maxBuffer: 64 * 1024 * 1024 });

export function check({ files, labels, config }) {
  const label = config.label ?? 'deploy-change';
  const res = files.map(({ file, before, after }) => ({ file, reasons: weakened(before, after) })).filter((r) => r.reasons.length);
  return { ok: res.length === 0 || labels.includes(label), weakened: res, label };
}

function main() {
  const arg = (k) => { const i = process.argv.indexOf(k); return i > 0 ? process.argv[i + 1] : undefined; };
  try {
    const base = arg('--base'); if (!base) throw new Error('--base <sha> is required');
    const labels = JSON.parse(arg('--labels') ?? '[]');
    const config = JSON.parse(readFileSync(arg('--config') ?? new URL('./weaken-paths.json', import.meta.url).pathname, 'utf8'));
    const res = config.workflowPaths.map((p) => new RegExp(p));
    const names = git('diff', '--no-renames', '--name-status', `${base}...HEAD`).split('\n').filter(Boolean).map((l) => { const [s, f] = l.split('\t'); return { s, f }; }).filter(({ f }) => res.some((r) => r.test(f)));
    const files = names.map(({ s, f }) => ({
      file: f,
      before: s === 'A' ? '' : git('show', `${base}:${f}`),
      after: s === 'D' ? '' : readFileSync(f, 'utf8'),
    }));
    const r = check({ files, labels, config });
    if (!r.ok) {
      for (const w of r.weakened) console.error(`weaken-guard: ${w.file} weakens: ${w.reasons.join('; ')}`);
      console.error(`weaken-guard: add the "${r.label}" label (Ahmad reviews it) or restore the control`);
      process.exit(1);
    }
    console.log(r.weakened.length ? `weaken-guard: weakened but labelled ${r.label}` : 'weaken-guard: ok');
  } catch (e) { console.error(`weaken-guard: ${e.message}`); process.exit(2); }
}
if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) main();
