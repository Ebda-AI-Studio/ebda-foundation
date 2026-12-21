// `run-batch.mjs --dry-run --open-prs`: the real list of open PRs through the real triage, attempt limits and repo checks, without spending or pushing.
// readOnly() is the only way to GitHub from this module: a call that is not one of the listed READS throws, so a rehearsal cannot label, push, merge or pay.
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join } from 'node:path';
import { PROTECTED, protectedFor } from './diffcheck.mjs';
import { readPr } from './pr-read.mjs';
import { triagePr } from './pr-triage.mjs';
import { decide, MAX_ATTEMPTS_PER_PR } from './waste-guard.mjs';

export function readOnly(exec) {
  return (cmd, args = [], o) => {
    const jqOnly = args.length === 2 || (args.length === 4 && args[2] === '--jq'); // any other flag of `gh api` could turn the call into a write
    const read = cmd === 'gh' && ((args[0] === 'pr' && ['list', 'view'].includes(args[1])) || (args[0] === 'api' && jqOnly && /^repos\/[\w.-]+\/[\w.-]+\/(commits|git\/matching-refs|contents\/\.github\/workflows)(\/|$)/.test(args[1])));
    if (!read) throw new Error(`the rehearsal only reads; refused: ${cmd} ${args.slice(0, 2).join(' ')}`);
    return exec(cmd, args, o);
  };
}

/** A queued PR has a branch of its own (gh-readonly-queue/<base>/pr-<n>-<sha>) while its group is tested. Unreadable = unknown. */
async function queueByRef(ro, slug, number, o) {
  const r = await ro('gh', ['api', `repos/${slug}/git/matching-refs/heads/gh-readonly-queue/main/pr-${number}-`, '--jq', 'length'], o);
  return r.code === 0 && /^\d+$/.test(r.stdout.trim()) ? r.stdout.trim() !== '0' : undefined;
}

/** The check that job.mjs asks before Claude starts, on the default branch's workflows: why every repair in this repo is refused, or null. */
async function repoRefusal(ro, exec, cfg, slug, o) {
  const dir = await mkdtemp(join(tmpdir(), 'hands-rehearse-'));
  try {
    const l = await ro('gh', ['api', `repos/${slug}/contents/.github/workflows`, '--jq', '[.[] | select(.type == "file") | .name]'], o);
    if (l.code !== 0) return 'its workflows cannot be read';
    for (const name of JSON.parse(l.stdout)) {
      const f = await ro('gh', ['api', `repos/${slug}/contents/.github/workflows/${encodeURIComponent(name)}`, '--jq', '.content'], o);
      if (f.code !== 0) return `its workflow ${name} cannot be read`;
      await writeFile(join(dir, basename(name)), Buffer.from(f.stdout, 'base64'));
    }
    const r = await exec('python3', ['-I', join(cfg.osHome, 'ops', 'lib', 'merge_gate.py'), 'secrets-exposure', dir], o);
    const hits = r.code === 0 ? JSON.parse(r.stdout) : null;
    if (!Array.isArray(hits)) return 'the secrets check could not run';
    return hits.length ? `the secrets check says PR code could reach ${hits.join(', ')}` : null;
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

export async function rehearseOpenPrs({ cfg, exec, ledger }) {
  const ro = readOnly(exec);
  const o = { timeoutMs: 60_000 };
  const jobs = [];
  const asks = [];
  const not = [];
  const refused = [];
  for (const slug of Object.keys(cfg.repos)) {
    const name = slug.split('/')[1];
    const r = await ro('gh', ['pr', 'list', '--repo', slug, '--state', 'open', '--limit', '200', '--json', 'number', '--jq', '[.[].number]'], o);
    if (r.code !== 0) throw new Error(`cannot list the open PRs of ${slug}`);
    const stop = await repoRefusal(ro, exec, cfg, slug, o);
    if (stop) refused.push(`  ${name}: ${stop}`);
    const closed = protectedFor(cfg.repos[slug]);
    for (const n of JSON.parse(r.stdout)) {
      const id = `${name}#${n}`;
      const { pr, error } = await readPr(ro, slug, n, o, { queue: queueByRef });
      const t = error ? { job: false, why: error } : triagePr(pr, { logins: cfg.approvalLogins ?? [] });
      if (!t.job) {
        not.push([id, t.why]);
        continue;
      }
      const d = ledger === null ? { ok: false, reason: 'the attempt ledger is unreadable' } : decide(pr, t.failed.join('|'), ledger[`${slug}#${n}`], { requireLabels: cfg.repos[slug].requireLabels ?? [] });
      if (!d.ok) not.push([id, d.reason]);
      else if (pr.files.every((p) => PROTECTED.test(p) || closed.some((re) => re.test(p)))) not.push([id, 'it changes only files the hands never touch']);
      else (t.ask ? asks : jobs).push({ id, at: pr.updatedAt, what: `${t.state === 'conflicting' ? `conflict, ${pr.files.length} files` : `red: ${t.failed.join(', ')}`}${stop ? '  [REFUSED for now, see above]' : ''}`, touches: t.touches });
    }
  }
  const newest = (a, b) => String(b.at).localeCompare(String(a.at));
  const why = new Map();
  for (const [id, w] of not) why.set(w, [...(why.get(w) ?? []), id]);
  return [
    `REHEARSAL on the real open PRs: nothing was spent, pushed or changed. ${jobs.length + asks.length + not.length} open PRs read.`,
    ...(refused.length ? ['repos where every repair is refused before Claude starts ($0):', ...refused] : []),
    `fit for a repair, newest first (${jobs.length}); at most $${cfg.jobBudgetUsd} per attempt, ${MAX_ATTEMPTS_PER_PR} attempts per PR:`,
    ...jobs.sort(newest).map((j) => `  ${j.id}  ${j.what}`),
    `fit for a repair, but only after Ahmad's own answer (${asks.length}):`,
    ...asks.sort(newest).map((j) => `  ${j.id}  ${j.what}  (${j.touches.join(', ')})`),
    `would NOT become a job (${not.length}):`,
    ...[...why].sort((a, b) => b[1].length - a[1].length).map(([w, ids]) => `  ${ids.length}x ${w}: ${ids.join(' ')}`),
  ];
}
