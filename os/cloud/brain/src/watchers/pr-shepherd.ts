// pr-shepherd watcher (cron, hourly; also right before an API-key claim): open PRs in the Ebda orgs (OS_ORGS) that need a human-free nudge: CONFLICTING
// with the base, a failing required-checks rollup, or waiting without any update for more than PR_SHEPHERD_STALE_HOURS (24). Deduped per
// PR and state: `pr:<repo>#<n>:<state>`. What the hands may do about it:
//   - Ruling F-I5: CONFLICTING or failing checks on a SAME-REPO branch that is the OS's own (os/fix-*, ebda-os/*) or bot-authored: a `pr-stuck`
//     finding (nightly lane). The hands check out that PR's head branch and push a fix to it; they never merge it.
//   - Ruling HANDS-REPAIR-1, only while `/fallback on --hands` is live: every open PR also goes through the shared triage (hands/lib/pr-triage.mjs). An
//     approved PR of an approval login that an edit can repair is a `pr-stuck` finding with detail.approved, the only kind the API-key Mac may claim.
//   - everything else (waiting >24 h, a human's branch, a fork): `pr-needs-you`, digest lane. No job, no Claude run, no message.
// GraphQL search per org (read-only token). GraphQL 200 + errors is a watcher-error, never "no PRs".
import { triagePr, type TriagePr, type TriageStatus } from '../../../hands/lib/pr-triage.mjs';
import type { Finding } from '../findings';
import { orgsFrom } from './advisories';
import { finding, graphql, isSet, numVar, reportError, reportUnconfigured, clearError, WATCHER_SOURCE, type WatchCtx } from './common';

export const ID = 'pr-shepherd';
/** finding keys use the short prefix the brief fixed: pr:<repo>#<n>:<state> */
const KEY = 'pr';
export const INTERVAL_MS = 60 * 60 * 1000;
/** the detailed reading: small pages (a big one is a 502 on ebda-store), newest PRs first */
const PAGE = 20;
const MAX_PAGES = 8;

const BASIC = 'number title url isDraft updatedAt mergeable headRefName isCrossRepository author{login __typename} repository{nameWithOwner} commits(last:1){nodes{commit{statusCheckRollup{state}}}}';
const DETAIL = `headRefOid isInMergeQueue labels(first:50){nodes{name}} files(first:100){totalCount nodes{path}} tip:commits(last:1){nodes{commit{oid status{contexts{context state description createdAt creator{login __typename}}} statusCheckRollup{contexts(first:100){nodes{__typename ... on CheckRun{name status conclusion startedAt} ... on StatusContext{context state createdAt}}}}}}}`;
const query = (detailed: boolean) => `query($q:String!,$after:String){search(query:$q,type:ISSUE,first:${detailed ? PAGE : 100},after:$after){pageInfo{hasNextPage endCursor} nodes{... on PullRequest{${BASIC}${detailed ? ` ${DETAIL}` : ''}}}}}`;

interface Nodes<T> { nodes?: Array<T | null> | null }
interface PrNode {
  number: number;
  title: string;
  url: string;
  isDraft: boolean;
  updatedAt: string;
  mergeable: string;
  headRefName?: string;
  isCrossRepository?: boolean;
  author?: { login?: string; __typename?: string } | null;
  repository: { nameWithOwner: string };
  commits?: Nodes<{ commit?: { statusCheckRollup?: { state?: string } | null } }>;
  headRefOid?: string;
  isInMergeQueue?: boolean;
  labels?: Nodes<{ name: string }> | null;
  files?: ({ totalCount: number } & Nodes<{ path: string }>) | null;
  tip?: Nodes<{ commit?: { oid?: string; status?: { contexts?: Array<{ context?: string; state?: string; description?: string | null; createdAt?: string; creator?: { login?: string; __typename?: string } | null }> } | null; statusCheckRollup?: { contexts?: Nodes<{ name?: string; context?: string; status?: string; conclusion?: string | null; state?: string; startedAt?: string; createdAt?: string }> } | null } }>;
}

const list = <T>(n: Nodes<T> | null | undefined): T[] => (n?.nodes ?? []).filter((x): x is T => !!x);

function toTriage(n: PrNode): TriagePr {
  const tip = list(n.tip)[0]?.commit;
  return {
    number: n.number,
    head: n.headRefName ?? '',
    headSha: n.headRefOid ?? '',
    sameRepo: n.isCrossRepository === false,
    isDraft: n.isDraft,
    inQueue: n.isInMergeQueue,
    author: { login: n.author?.login, bot: n.author?.__typename !== 'User' },
    labels: list(n.labels).map((l) => l.name),
    files: list(n.files).map((f) => f.path),
    filesTotal: n.files?.totalCount ?? Number.NaN,
    mergeable: n.mergeable,
    checks: list(tip?.statusCheckRollup?.contexts).map((c) => ({ ...c, at: c.startedAt ?? c.createdAt })),
    statuses: tip?.oid === n.headRefOid ? (tip?.status?.contexts ?? []).map((c): TriageStatus => ({ ...c, creator: c.creator ? { login: c.creator.login, type: c.creator.__typename } : null })) : [], // a status of any other commit approves nothing
  };
}

/** approvalLogins of the hands config; unreadable or unset = nobody, so nothing becomes a paid repair */
function approvalLogins(json: string | undefined): string[] {
  try {
    const l = (JSON.parse(json ?? '{}') as { approvalLogins?: unknown }).approvalLogins;
    return Array.isArray(l) ? l.filter((x): x is string => typeof x === 'string') : [];
  } catch {
    return [];
  }
}

export async function watchPrShepherd(ctx: WatchCtx): Promise<{ prs: number; flagged: number }> {
  const orgs = orgsFrom(ctx.env);
  if (!orgs.length) {
    await reportUnconfigured(ctx, ID, 'OS_ORGS');
    return { prs: 0, flagged: 0 };
  }
  if (!isSet(ctx.env.GITHUB_TOKEN)) {
    await reportUnconfigured(ctx, ID, 'GITHUB_TOKEN secret');
    return { prs: 0, flagged: 0 };
  }
  const staleMs = numVar(ctx.env.PR_SHEPHERD_STALE_HOURS, 24) * 3600000;
  const released = (await ctx.sink.handsReleased?.(ctx.now)) === true;
  const logins = approvalLogins(ctx.env.HANDS_CONFIG_JSON);
  const current: Finding[] = [];
  const undecided: string[] = []; // GitHub is still working it out: what is open stays open
  let prs = 0;
  let complete = true;
  for (const org of orgs) {
    try {
      const nodes: PrNode[] = [];
      let after: string | null = null;
      for (let page = 0; page < (released ? MAX_PAGES : 1); page++) {
        const d: Record<string, any> = await graphql(ctx, 'https://api.github.com/graphql', ctx.env.GITHUB_TOKEN, query(released), { q: `org:${org} is:pr is:open archived:false sort:updated-desc`, after });
        nodes.push(...((d.search?.nodes ?? []) as PrNode[]).filter((n) => n && typeof n.number === 'number' && n.repository?.nameWithOwner));
        after = d.search?.pageInfo?.hasNextPage ? (d.search.pageInfo.endCursor ?? null) : null;
        if (!after) {
          if (d.search?.pageInfo?.hasNextPage) complete = false;
          break;
        }
      }
      if (after) complete = false;
      await clearError(ctx, ID, org);
      for (const n of nodes) {
        prs++;
        const repo = n.repository.nameWithOwner;
        const id = `${repo}#${n.number}`;
        const base = { repo, url: n.url, severity: 'P3' as const };
        const head = n.headRefName ?? '';
        const waiting = !n.isDraft && ctx.now - Date.parse(n.updatedAt) > staleMs;
        // waiting alone is never a hands job: it is a note for Ahmad
        if (waiting) current.push(finding(KEY, 'pr-needs-you', id, 'waiting', `PR ${id} has waited over ${Math.round(staleMs / 3600000)} h: ${n.title}`, base));
        if (released) {
          const t = triagePr(toTriage(n), { logins });
          if (t.job) {
            current.push(finding(KEY, 'pr-stuck', id, t.state, `PR ${id} ${t.state === 'conflicting' ? 'conflicts with its base' : 'has failing checks'}: ${n.title}`, { ...base, touches: t.touches, rankAt: Date.parse(n.updatedAt), detail: { pr: n.number, head, state: t.state, headSha: n.headRefOid, approved: true } }));
            continue;
          }
          if (t.wait) undecided.push(`${KEY}:${id}:conflicting`, `${KEY}:${id}:failed-checks`);
        }
        const fixable = n.isCrossRepository === false && /^[\w][\w./-]{0,200}$/.test(head) && (head.startsWith('os/fix-') || head.startsWith('ebda-os/') || n.author?.__typename === 'Bot');
        const kind = fixable ? 'pr-stuck' : 'pr-needs-you';
        const withHead = (state: string) => (fixable ? { ...base, detail: { pr: n.number, head, state } } : base);
        if (n.mergeable === 'CONFLICTING') current.push(finding(KEY, kind, id, 'conflicting', `PR ${id} conflicts with its base: ${n.title}`, withHead('conflicting')));
        const rollup = list(n.commits)[0]?.commit?.statusCheckRollup?.state;
        if (rollup === 'FAILURE' || rollup === 'ERROR') current.push(finding(KEY, kind, id, 'failed-checks', `PR ${id} has failing checks: ${n.title}`, withHead('failed-checks')));
      }
    } catch (e) {
      complete = false;
      await reportError(ctx, ID, org, e);
    }
  }
  if (current.length) await ctx.sink.ingestMany(current, ctx.now);
  if (complete) for (const k of ['pr-stuck', 'pr-needs-you']) await ctx.sink.reconcile(WATCHER_SOURCE, k, `${KEY}:`, [...current.filter((f) => f.kind === k).map((f) => f.key), ...undecided], ctx.now);
  return { prs, flagged: current.length };
}
