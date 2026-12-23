import { describe, it, expect } from 'vitest';
import { spawnSync } from 'node:child_process';
import { writeFileSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
// @ts-expect-error plain .mjs without types
import { wordsOnly, allWordsOnly, githubChange } from '../ci/pr-quality/visual-words.mjs';

const page = (over: Record<string, string> = {}) => {
  const p = {
    heading: 'Your plan',
    cls: 'text-sm font-bold',
    ar: 'باقتك الحالية',
    label: 'Close',
    note: 'http://ebda.app for details',
    after: 'mt-2',
    limit: '5',
    variant: 'ghost',
    comment: 'the card',
    ...over,
  };
  return `'use client';
import { cn } from '@/lib/utils';
// ${p.comment}
export function Card({ isAr, on, x, y }: Props) {
  if (x > ${p.limit} && y < 3) return null;
  return (
    <div className={cn('flex gap-2', on && '${p.cls}')}>
      {/* ${p.comment} */}
      <h2 aria-label="${p.label}">${p.heading}</h2>
      <p>{isAr ? '${p.ar}' : 'Current plan'}</p>
      <p>See ${p.note}</p><span className="${p.after}">!</span>
      <Button variant="${p.variant}" onClick={() => toast.success('Saved your changes.')}>
        {on ? 'Upgrade now' : 'Keep it'}
      </Button>
    </div>
  );
}
`;
};
const only = (after: string, before = page(), path = 'a.tsx') => wordsOnly(path, before, after);

describe('visual-words (SHEET-WORDS-1223)', () => {
  it('a change of words needs no sheet: JSX text, message strings, labels, comments', () => {
    expect(only(page({ heading: 'The plan you are on' }))).toBe(true);
    expect(only(page({ ar: 'الباقة التي تستخدمها الآن' }))).toBe(true);
    expect(only(page({ label: 'Close this window' }))).toBe(true);
    expect(only(page({ comment: 'another note' }))).toBe(true);
    expect(only(page().replace('Saved your changes.', 'Your changes are saved.'))).toBe(true);
    expect(only(page().replace("'Upgrade now'", "'Move to a bigger plan'"))).toBe(true);
    // the formatter wrapping a longer line is not a layout change
    expect(
      only(
        page().replace(
          '>Your plan</h2>',
          '>\n        A much longer name for your plan\n      </h2>'
        )
      )
    ).toBe(true);
    expect(
      wordsOnly('i18n/messages/en.json', '{"a":{"b":"Your plan"}}', '{"a":{"b":"The plan"}}')
    ).toBe(true);
  });
  it('a class change hidden among word changes asks for the sheet', () => {
    expect(only(page({ heading: 'The plan', cls: 'text-lg font-bold' }))).toBe(false);
    expect(only(page({ heading: 'The plan', after: 'mt-8' }))).toBe(false);
    expect(only(page({ cls: 'Hidden' }))).toBe(false);
    expect(only(page({ variant: 'primary' }))).toBe(false);
    // `http://` in visible text must not read as a comment that swallows the rest of the line
    expect(only(page({ note: 'http://ebda.app for more', after: 'mt-8' }))).toBe(false);
    expect(wordsOnly('m.json', '{"color":"Gold"}', '{"color":"Silver"}')).toBe(false);
    expect(wordsOnly('m.json', '{"a":"#fff"}', '{"a":"#000"}')).toBe(false);
  });
  it('a new, removed or moved element, a new condition and changed code ask for the sheet', () => {
    expect(only(page().replace('<h2', '<hr />\n      <h2'))).toBe(false);
    expect(only(page().replace('<p>See', '{on && <p>See').replace('!</span>', '!</span>}'))).toBe(
      false
    );
    expect(only(page({ limit: '6' }))).toBe(false);
    expect(only(page().replace('{on ? ', '{x ? '))).toBe(false);
    expect(only(page({ heading: '' }))).toBe(false);
    expect(only(page().replace("'@/lib/utils'", "'@/lib/other'"))).toBe(false);
    const status = "export const paid = (s: string) => s === 'Paid';\n";
    expect(wordsOnly('a.ts', status, status.replace('Paid', 'Pending'))).toBe(false);
  });
  it('a style or setting written as a string is not words, wherever it sits', () => {
    const changed = (code: string, a: string, b: string) =>
      wordsOnly('a.tsx', code.replace('@', a), code.replace('@', b));
    expect(
      changed("const s = <i style={{ border: '@' }} />;", '1px solid red', '3px dashed blue')
    ).toBe(false);
    expect(changed("const s = <i style={{ padding: '@' }} />;", '4px 8px', '12px 8px')).toBe(false);
    expect(changed("const ICON = '@';", 'M5 13l4 4L19 7', 'M6 18L18 6M6 6l12 12')).toBe(false);
    expect(
      changed("const wide = useMediaQuery('@');", '(min-width: 768px)', '(min-width: 1024px)')
    ).toBe(false);
    expect(
      changed("const s = <p>{open && <i data-x={pick('@')} />}</p>;", 'Big Card', 'Small Card')
    ).toBe(false);
    expect(
      wordsOnly('t.json', '{"shadow":"0 1px 2px black"}', '{"shadow":"0 4px 8px black"}')
    ).toBe(false);
    expect(wordsOnly('t.json', '{"heading":"Inter Tight"}', '{"family":"Inter Tight"}')).toBe(
      false
    );
    expect(wordsOnly('design/t.json', '{"sans":"Inter Tight"}', '{"sans":"Space Grotesk"}')).toBe(
      false
    );
    expect(
      wordsOnly('app/i18n/messages/en.json', '{"sub":"Your plan"}', '{"sub":"The plan you are on"}')
    ).toBe(true);
  });
  it('where text is shown, a class, colour or path is still not a word; a setting key is not a message', () => {
    const child = (v: string) => `const s = <p>{on ? '${v}' : null}</p>;`;
    expect(wordsOnly('a.tsx', child('bg-red-500'), child('bg-blue-500'))).toBe(false);
    expect(wordsOnly('a.tsx', child('/img/a.png'), child('/img/b.png'))).toBe(false);
    const msg = 'i18n/messages/en.json';
    expect(wordsOnly(msg, '{"sub":"#fff"}', '{"sub":"#000"}')).toBe(false);
    expect(wordsOnly(msg, '{"color":"Gold"}', '{"color":"Silver"}')).toBe(false);
    expect(wordsOnly(msg, '{"font":"Cairo"}', '{"font":"Tajawal"}')).toBe(false);
  });
  it('fonts, icons, pictures and spacing written as words ask for the sheet (reviewer 4 probes)', () => {
    const code = (tpl: string, a: string, b: string, path = 'a.tsx') =>
      wordsOnly(path, tpl.replace('@', a), tpl.replace('@', b));
    const asks: [string, string, string][] = [
      ["const f = { heading: '@' };", 'Cairo', 'Amiri'],
      ["const f = { body: '@' };", 'Tajawal', 'Lateef'],
      ["const f = { ar: '@' };", 'Cairo', 'Amiri'],
      ["const f = { heading: '@' };", 'Playfair Display, serif', 'Cormorant Garamond, serif'],
      ["const fontPairs = { heading: '@' };", 'Playfair Display', 'Cormorant Garamond'],
      ['const s = <Card heading="@" />;', 'h1', 'h2'],
      ['const s = <Card label="@" />;', 'hidden', 'floating'],
      ['const s = <Card caption="@" />;', 'bottom', 'top'],
      ['const s = <Card title="@" />;', 'text-xl p-4', 'text-sm p-1'],
      ["const i = { success: '@' };", 'Check', 'Star'],
      ["const i = { error: '@' };", 'Ban', 'Flag'],
      ["const c = { text: '@' };", 'Tomato', 'Salmon'],
      ["const c = { colorLabel: '@' };", 'Dusty Rose', 'Deep Ocean'],
      ['const s = <i>@</i>;', '★', '🔥'],
      ['const s = <p>@</p>;', 'Rated ★', 'Rated 🔥'],
      ['const s = <span className="material-icons">@</span>;', 'home', 'star'],
      ["const s = <span className={cn('material-symbols')}>{'@'}</span>;", 'Home', 'Star'],
      ['const s = <p>@</p>;', 'a b', 'a&#160;&#160;&#160;b'],
      ['const s = <p>@</p>;', 'a b', 'a\u00a0\u00a0b'],
    ];
    for (const [tpl, a, b] of asks)
      expect(`${tpl} ${b} ${code(tpl, a, b)}`).toBe(`${tpl} ${b} false`);
    expect(wordsOnly('design/type.json', '{"heading":"Cairo"}', '{"heading":"Amiri"}')).toBe(false);
    expect(
      wordsOnly(
        'design/fonts.json',
        '{"title":"Playfair Display"}',
        '{"title":"Cormorant Garamond"}'
      )
    ).toBe(false);
    expect(code('const s = <Card label="@" />;', 'Your plan', 'The plan you are on')).toBe(true);
    expect(code("const c = { title: '@' };", 'Your plan', 'The plan you are on')).toBe(true);
    expect(code("toast.success('@');", 'Saved', 'Done')).toBe(true);
  });
  it('what cannot be read or is not text asks for the sheet', () => {
    expect(only(page().replace('</h2>', ''))).toBe(false);
    expect(only(page({ heading: 'The plan' }).replace('*/}', '}'))).toBe(false);
    expect(wordsOnly('a.tsx', undefined, page())).toBe(false);
    expect(wordsOnly('a.css', 'a{color:red}', 'a{color:red}')).toBe(false);
    expect(wordsOnly('logo.svg', '<svg/>', '<svg></svg>')).toBe(false);
  });
  const files: Record<string, [string, string]> = {
    'a.tsx': [page(), page({ heading: 'The plan' })],
  };
  const read = async (side: string, f: string) => files[f]![side === 'before' ? 0 : 1];
  it('only modified files can be words-only; an added, renamed or unreadable one asks', async () => {
    const entry = (status: string) => ({ entries: [{ filename: 'a.tsx', status }], read });
    expect(await allWordsOnly(['a.tsx'], entry('modified'))).toBe(true);
    for (const status of ['added', 'removed', 'renamed'])
      expect(await allWordsOnly(['a.tsx'], entry(status))).toBe(false);
    expect(await allWordsOnly(['a.tsx', 'old.tsx'], entry('modified'))).toBe(false);
    await expect(
      allWordsOnly(['a.tsx'], {
        entries: entry('modified').entries,
        read: async () => Promise.reject(new Error('HTTP 500')),
      })
    ).rejects.toThrow('HTTP 500');
  });
  it('the GitHub reader refuses a moved head, a short file list and a failed request', async () => {
    const dir = mkdtempSync(join(tmpdir(), 'vw-'));
    try {
      const event = join(dir, 'event.json');
      writeFileSync(
        event,
        JSON.stringify({ pull_request: { number: 1, base: { sha: 'b' }, head: { sha: 'h' } } })
      );
      const env = { GITHUB_EVENT_PATH: event, GITHUB_REPOSITORY: 'o/r', GITHUB_TOKEN: 't' };
      const api =
        (pull: object, ok = true) =>
        async (url: string) => ({
          ok,
          status: ok ? 200 : 500,
          json: async () =>
            url.includes('/files')
              ? [{ filename: 'a.tsx', status: 'modified' }]
              : url.includes('/compare/')
                ? { merge_base_commit: { sha: 'm' } }
                : pull,
          text: async () => url,
        });
      const good = await githubChange(env, api({ head: { sha: 'h' }, changed_files: 1 }));
      expect(await good.read('before', 'app/[id]/a.tsx')).toMatch(
        /contents\/app\/%5Bid%5D\/a\.tsx\?ref=m$/
      );
      await expect(
        githubChange(env, api({ head: { sha: 'other' }, changed_files: 1 }))
      ).rejects.toThrow('moved');
      await expect(
        githubChange(env, api({ head: { sha: 'h' }, changed_files: 2 }))
      ).rejects.toThrow('incomplete');
      await expect(githubChange(env, api({}, false))).rejects.toThrow('HTTP 500');
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
  it('CLI: a visual PR without the lines still fails when the change cannot be read or is not words only', () => {
    const run = (args: string[]) =>
      spawnSync(
        'node',
        [
          resolve('ci/pr-quality', 'visual-gate.mjs'),
          '--config',
          resolve('ci/pr-quality', 'visual-paths.json'),
          ...args,
        ],
        {
          env: { PATH: process.env.PATH ?? '', PR_BODY: '', CHANGED_FILES: 'apps/marketing/a.tsx' },
          encoding: 'utf8',
        }
      );
    expect(run([]).status).toBe(1);
    expect(run(['--git', 'no-such-ref', 'HEAD']).status).toBe(1);
  });
});
