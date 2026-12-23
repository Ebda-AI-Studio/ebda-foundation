/**
 * Where a streamed answer may be cut: the longest start of the text that ends on a whole sentence of the output rails' own splitter,
 * so the rails judge each shown sentence exactly as they judge it in the finished answer. A cut is never inside a marker, a link or a
 * quoted label, a list line is one unit, and a numbered list waits for its end (a dropped step renumbers the others).
 */
import { LIST_ITEM, sentences } from './binding-claims';

const NUMBERED_LINE = /^\s*(?:\d+|[\u0660-\u0669]+)[.)]\s/;
const count = (s: string, c: string): number => s.split(c).length - 1;

function safeCut(text: string, at: number): boolean {
  const head = text.slice(0, at);
  if (count(head, '[') !== count(head, ']') || count(head, '«') !== count(head, '»') || count(head, '“') !== count(head, '”') || count(head, '"') % 2) return false;
  const start = head.lastIndexOf('\n', head.length - 2) + 1;
  const end = text.indexOf('\n', start);
  if (!head.endsWith('\n') && LIST_ITEM.test(text.slice(start, end < 0 ? text.length : end))) return false;
  const last = head.trimEnd();
  if (!NUMBERED_LINE.test(last.slice(last.lastIndexOf('\n') + 1))) return true;
  const next = text.slice(at).trimStart();
  return next !== '' && !/^[\d\u0660-\u0669]/.test(next);
}

export function releasableLength(text: string): number {
  const pieces = sentences(text);
  let at = 0;
  let best = 0;
  for (let i = 0; i < pieces.length; i++) {
    const piece = pieces[i]!;
    at += piece.length;
    if (i === pieces.length - 1 && !piece.endsWith('\n')) break; // still being written
    if (safeCut(text, at)) best = at;
  }
  return best;
}
