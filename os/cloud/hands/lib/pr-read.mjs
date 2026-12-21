// Reads one open PR with gh, in the shape lib/pr-triage.mjs judges. READ ONLY: every call here is `gh pr view`, `gh run view` or a reading `gh api`.
// Every --json field below exists in gh (test/gh-fields.mjs holds gh's own list): a field gh does not know makes the whole call fail, and a guard that
// fails closed then refuses EVERY PR (isInMergeQueue did exactly that until 2026-12-08).
export const PR_FIELDS = ['number', 'url', 'headRefName', 'headRefOid', 'isCrossRepository', 'isDraft', 'mergeable', 'author', 'labels', 'files', 'changedFiles', 'statusCheckRollup', 'updatedAt'];
const QUEUE_QUERY = 'query($o:String!,$n:String!,$p:Int!){repository(owner:$o,name:$n){pullRequest(number:$p){isInMergeQueue}}}';

/** true | false | undefined (unknown counts as queued for the triage) */
export async function inMergeQueue(exec, slug, number, o) {
  const [owner, name] = slug.split('/');
  const r = await exec('gh', ['api', 'graphql', '-f', `query=${QUEUE_QUERY}`, '-f', `o=${owner}`, '-f', `n=${name}`, '-F', `p=${number}`, '--jq', '.data.repository.pullRequest.isInMergeQueue'], o);
  const v = r.code === 0 ? r.stdout.trim() : '';
  return v === 'true' ? true : v === 'false' ? false : undefined;
}

/** Returns { pr } (triage shape) or { error }. `queue` answers the merge-queue question (the rehearsal passes its own). */
export async function readPr(exec, slug, ref, o, { queue = inMergeQueue } = {}) {
  const r = await exec('gh', ['pr', 'view', String(ref), '--repo', slug, '--json', PR_FIELDS.join(',')], o);
  if (r.code !== 0) return { error: `cannot read the PR (${String(r.stderr || r.stdout).replace(/\s+/g, ' ').slice(0, 120)})` };
  let v;
  try {
    v = JSON.parse(r.stdout);
  } catch {
    return { error: 'PR state is not JSON (fail closed)' };
  }
  if (!v || !Number.isInteger(v.number)) return { error: 'PR state unreadable (fail closed)' };
  if (!/^[0-9a-f]{40}$/.test(String(v.headRefOid ?? ''))) return { error: 'PR head unreadable (fail closed)' };
  // a review status belongs to one sha: only the head's own are read. A lookup that fails counts as no status, never as approval
  const s = await exec('gh', ['api', `repos/${slug}/commits/${v.headRefOid}/statuses?per_page=100`, '--jq', '[.[] | {context, state, description, createdAt: .created_at, creator: {login: .creator.login, type: .creator.type}}]'], o);
  let statuses = [];
  if (s.code === 0) {
    try {
      statuses = JSON.parse(s.stdout);
    } catch {
      statuses = [];
    }
  }
  const rollup = Array.isArray(v.statusCheckRollup) ? v.statusCheckRollup : [];
  return {
    pr: {
      number: v.number,
      url: v.url,
      head: v.headRefName,
      headSha: v.headRefOid,
      sameRepo: v.isCrossRepository === false,
      isDraft: v.isDraft,
      inQueue: await queue(exec, slug, v.number, o),
      author: { login: v.author?.login, bot: v.author?.is_bot === undefined ? true : v.author.is_bot },
      labels: (v.labels ?? []).map((l) => l.name),
      files: (v.files ?? []).map((f) => f.path),
      filesTotal: v.changedFiles,
      mergeable: v.mergeable,
      checks: rollup.map((c) => ({ ...c, at: c.startedAt })),
      statuses,
      updatedAt: v.updatedAt,
    },
  };
}

/** The end of the failing jobs' own logs (at most 3 jobs), so the repair starts from the error instead of guessing at it. Untrusted text. */
export async function failedLogs(exec, slug, checks, failed, o, max = 6000) {
  const out = [];
  for (const name of failed.slice(0, 3)) {
    const url = checks.filter((c) => (c.name ?? c.context) === name).map((c) => String(c.detailsUrl ?? '')).filter(Boolean).at(-1) ?? '';
    const id = /\/actions\/runs\/\d+\/job\/(\d+)/.exec(url)?.[1];
    if (!id) continue;
    const r = await exec('gh', ['run', 'view', '--repo', slug, '--job', id, '--log-failed'], o);
    if (r.code !== 0 || !r.stdout.trim()) continue;
    // gh prints "<job>\t<step>\t<timestamp> <text>": only the text is worth its tokens
    const text = r.stdout.replace(/\u001b\[[0-9;]*m/g, '').split('\n').map((l) => l.replace(/^[^\t]*\t[^\t]*\t\S*\s?/, '')).join('\n');
    out.push({ check: name, logEnd: text.slice(-max) });
  }
  return out;
}
