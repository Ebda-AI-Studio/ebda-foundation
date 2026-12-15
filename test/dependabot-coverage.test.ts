import { describe, it, expect } from 'vitest';
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { dirname } from 'node:path';

type Entry = { eco: string; dirs: string[]; interval: string; grouped: boolean };

/** tiny parser for the dependabot.yml subset we write (no yaml dependency): one entry per `- package-ecosystem:` */
export function parse(text: string): Entry[] {
  const clean = text.split('\n').filter((l) => !l.trim().startsWith('#')).join('\n');
  return clean
    .split(/^\s*- package-ecosystem:/m)
    .slice(1)
    .map((blk) => {
      const eco = /^\s*['"]?([\w-]+)['"]?/.exec(blk)?.[1] ?? '';
      const dirs: string[] = [];
      const one = /^\s*directory:\s*['"]?([^'"\s]+)/m.exec(blk);
      if (one?.[1]) dirs.push(one[1]);
      const many = /^\s*directories:\s*\n((?:\s+- .+\n?)+)/m.exec(blk);
      for (const m of (many?.[1] ?? '').matchAll(/-\s*['"]?([^'"\s]+)/g)) if (m[1]) dirs.push(m[1]);
      return { eco, dirs, interval: /interval:\s*['"]?(\w+)/.exec(blk)?.[1] ?? '', grouped: /^\s*groups:/m.test(blk) };
    });
}

const tracked = () => execFileSync('git', ['ls-files'], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 }).split('\n').filter(Boolean);
const dirOf = (p: string) => '/' + (dirname(p) === '.' ? '' : dirname(p));

/** ecosystems actually present in the repo, from tracked files: [ecosystem, directory] */
export function present(files: string[]): Array<[string, string]> {
  const out: Array<[string, string]> = [];
  for (const f of files) {
    if (/(^|\/)package\.json$/.test(f)) out.push(['npm', dirOf(f)]);
    else if (/(^|\/)Dockerfile(\.[\w-]+)?$/.test(f)) out.push(['docker', dirOf(f)]);
    else if (/(^|\/)(requirements[\w-]*\.txt|pyproject\.toml)$/.test(f)) out.push(['pip', dirOf(f)]);
    else if (/(^|\/)go\.mod$/.test(f)) out.push(['gomod', dirOf(f)]);
    else if (/(^|\/)Cargo\.toml$/.test(f)) out.push(['cargo', dirOf(f)]);
  }
  if (files.some((f) => /^\.github\/workflows\/.+\.ya?ml$/.test(f))) out.push(['github-actions', '/']);
  return out;
}
export const missing = (entries: Entry[], files: string[]) =>
  present(files).filter(([eco, dir]) => !entries.some((e) => e.eco === eco && e.dirs.includes(dir))).map(([e, d]) => `${e} ${d}`);

describe('dependabot coverage (canon D07-014, D09-058)', () => {
  const entries = parse(readFileSync('.github/dependabot.yml', 'utf8'));
  it('the config exists and has an npm and a github-actions entry', () => {
    expect(entries.map((e) => e.eco)).toEqual(expect.arrayContaining(['npm', 'github-actions']));
  });
  it('every ecosystem and directory present in the repo is covered', () => {
    expect(missing(entries, tracked())).toEqual([]);
  });
  it('every entry is weekly, and npm + actions are grouped', () => {
    for (const e of entries) expect(e.interval, e.eco).toBe('weekly');
    for (const e of entries.filter((x) => ['npm', 'github-actions'].includes(x.eco))) expect(e.grouped, e.eco).toBe(true);
  });
  it('the checker can say no: an uncovered manifest or Dockerfile is reported', () => {
    expect(missing(entries, ['new/pkg/package.json'])).toEqual(['npm /new/pkg']);
    expect(missing(entries, ['svc/Dockerfile'])).toEqual(['docker /svc']);
    expect(missing([], ['.github/workflows/ci.yml'])).toEqual(['github-actions /']);
    expect(missing(entries, ['package.json', '.github/workflows/ci.yml'])).toEqual([]);
  });
  it('ready-to-copy templates for ebda-store and ebda-whatsapp cover npm + github-actions, weekly, grouped', () => {
    for (const t of ['ebda-store', 'ebda-whatsapp']) {
      const p = `docs/dependabot/${t}.dependabot.yml`;
      expect(existsSync(p), p).toBe(true);
      const es = parse(readFileSync(p, 'utf8'));
      for (const eco of ['npm', 'github-actions']) {
        const e = es.find((x) => x.eco === eco);
        expect(e, `${t} ${eco}`).toBeTruthy();
        expect(e!.interval).toBe('weekly');
        expect(e!.grouped).toBe(true);
        expect(e!.dirs).toContain('/');
      }
    }
  });
});
