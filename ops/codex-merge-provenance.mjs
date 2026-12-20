// Evaluate trusted GitHub API evidence only. This module never posts a status or merges.
const FULL_SHA = /^[0-9a-f]{40}$/;
const SUMMARY = '<!-- codex-pull-request-review-summary -->';
const STATE = /^<!-- codex-review-state:v1 (\{.+\}) -->$/;
const AUTHOR = /^Assisted-by: Codex$/;
const numericId = n => Number.isSafeInteger(n) && n > 0;
const block = reason => ({ ok: false, reason });

export function checkCodexProvenance({ expectedHead, pullHead, commit, comments, ownerId, reviewerAppUserId } = {}) {
  if (!FULL_SHA.test(expectedHead ?? '') || pullHead !== expectedHead || commit?.oid !== expectedHead)
    return block('head mismatch');
  if (!numericId(ownerId) || !numericId(reviewerAppUserId) || ownerId === reviewerAppUserId)
    return block('invalid or non-independent identity pins');

  const signature = commit.signature;
  if (commit.author?.user?.databaseId !== ownerId || signature?.signer?.databaseId !== ownerId ||
      signature.isValid !== true || signature.state !== 'VALID')
    return block('no matching verified author signature');

  const lines = (typeof commit.message === 'string' ? commit.message.trimEnd() : '').split(/\r?\n/);
  const trailers = lines.slice(lines.lastIndexOf('') + 1);
  if (trailers.filter(line => /^Assisted-by:/i.test(line)).length !== 1 || !trailers.some(line => AUTHOR.test(line)))
    return block('no signed Codex attribution trailer');

  if (!Array.isArray(comments)) return block('review metadata unavailable');
  const summaries = comments.filter(comment =>
    comment?.user?.id === reviewerAppUserId && comment.user.type === 'Bot' &&
    typeof comment.body === 'string' && comment.body.split(/\r?\n/, 1)[0] === SUMMARY);
  if (summaries.length !== 1) return block('no unique trusted App review summary');
  const match = STATE.exec(summaries[0].body.split(/\r?\n/, 2)[1] ?? '');
  if (!match) return block('unrecognized App review metadata');
  let review;
  try { review = JSON.parse(match[1])?.code_review; } catch { return block('malformed App review metadata'); }
  if (review?.commit_sha !== expectedHead || review.status !== 'completed' ||
      review.has_any_findings !== false || review.has_unresolved_findings !== false)
    return block('no clear completed App review for this head');
  return { ok: true, reason: 'signed author and separate exact-head App review verified' };
}
