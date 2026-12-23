// SHEET-WORDS-1223: is a change to one visual file only a change of visible words? If so the PR needs no Direction / Side-by-side.
// The answer comes from the code itself: each version is read into a skeleton with only the visible words blanked, and the two skeletons
// must be identical. Anything this small reader is not sure about is "not words", so the sheet is asked for. Plain node, no install.

import { readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';

const CODE_FILE = /\.(?:tsx|ts|jsx|js|mjs)$/i;
// read aloud or shown as they are
const TEXT_ATTR = /^(?:aria-label|title|placeholder|alt|aria-description)$/;
// an English string is words only where text is shown: a child of an element, a text attribute, a message call or one of these keys
const TEXT_KEY =
  /^(?:aria-label|title|placeholder|alt|label|description|hint|message|heading|subtitle|caption|text|body|question|answer|en|ar)$|(?:Title|Label|Text|Message|Description|Hint|Heading)$/;
const MESSAGE_CALL =
  /^(?:toast|success|error|info|warning|setError|setMessage|confirm|alert|Error)$/;
// an English string under a key is a font, icon or colour name as often as a message: one word asks, and so do several near these names
const LOOKS = /font|typograph|icon|colou?r|theme|palette|emoji|symbol/i;
const FAMILY = /\b(?:serif|sans|mono|monospace|cursive)\b/i;
const SPACE = '\\u00a0\\u1680\\u2000-\\u200b\\u202f\\u205f\\u3000';
// special spaces and drawn symbols: they are spacing and pictures, so they must not change
const MARKS = new RegExp(`&(?:nbsp|ensp|emsp|thinsp|#x?[0-9a-f]+);|[${SPACE}]|\\p{So}`, 'giu');
const marks = s => (s.match(MARKS) ?? []).join('');
const ARABIC = /[\u0600-\u06ff]/;
const MESSAGE_FILE = /(?:^|\/)(?:messages|i18n|locales?)\//;
// a string under one of these keys or names is a setting, not a message
const SETTING =
  /^(?:className|class|classNames|style|variant|size|color|colour|tone|icon|name|type|id|key|href|src|as|font|fontFamily|fontWeight|weight|align|justify|side|position|layout|theme|mode|status|role|dir|lang|method|value|event|display|width|height|background\w*|font\w*|\w*Color|\w*Style|\w*ClassName|\w*Class|animation|transition|filter|cursor|overflow)$/i;
const CSS_WORD =
  /^(?:none|block|inline|flex|grid|hidden|visible|auto|left|right|center|top|bottom|start|end|bold|normal|italic|underline|row|column|wrap|absolute|relative|fixed|sticky|static|solid|dashed|transparent|inherit|red|blue|green|yellow|black|white|gray|grey|orange|purple|pink|brown|gold|silver|cyan|magenta|navy|teal|lime|olive|maroon|beige|ivory|coral|crimson|indigo|violet)$/i;

/** Could this string be read by a person as words, and by nothing else? */
function isWords(s) {
  const t = s.trim();
  if (!t || FAMILY.test(t)) return false;
  if (/:\/\/|^\/|^\.{1,2}\/|^#|^\?|\b(?:rgba?|hsla?|var|url|calc)\(|[{}<>=;[\]\\]|\$\{/.test(t))
    return false;
  if (!/\s/.test(t) && /[/_.:@-][A-Za-z0-9]/.test(t)) return false; // path, key, file, class or token
  if (/(?:^|\s)[a-z0-9-]+:[a-z[-]/.test(t)) return false; // md:flex
  if (/[؀-ۿ]/.test(t)) return true;
  if (!/\s/.test(t))
    return /^[A-Z][a-z'’]+[.!?…:,]*$/.test(t) && !CSS_WORD.test(t.replace(/[^A-Za-z]/g, ''));
  return /^[A-Z0-9"'“(]/.test(t)
    ? /[a-z]/.test(t)
    : /^[a-z].*[.!?…]$/.test(t) && !/\w-\w+-/.test(t);
}

const fail = why => {
  throw new Error(why);
};

/** source -> list of skeleton tokens; words are replaced by a placeholder. Throws when unsure. */
function skeleton(src, jsx = true) {
  const out = [];
  let i = 0;
  let drawn = 0; // inside an element whose text is a picture or code, not words
  const at = (s, p = i) => src.startsWith(s, p);
  const push = t => out.push(t);
  const lastCode = () => out.at(-1) ?? '';

  // is the `:` at k the second half of a `? :`, not an object key?
  function ternary(k) {
    for (let j = k - 1, depth = 0; j >= 0; j--) {
      const t = out[j];
      if (t === ')' || t === ']' || t === '}') depth++;
      else if (t === '(' || t === '[' || t === '{') {
        if (depth-- === 0) return false;
      } else if (depth === 0 && (t === ',' || t === ';')) return false;
      else if (depth === 0 && t === '?' && out[j + 1] !== '.' && out[j + 1] !== ':') return true;
    }
    return false;
  }

  // the key or attribute a string belongs to: looks back over ternaries, fallbacks and brackets to the nearest `name:` or `name=`
  function owner() {
    for (let k = out.length - 1, depth = 0, steps = 0; k > 0 && steps < 40; k--, steps++) {
      const t = out[k];
      if (t === ')' || t === ']' || t === '}') depth++;
      else if (t === '(' || t === '[' || t === '{') depth--;
      if (depth > 0) continue;
      if (t === 'JSX{') return { name: 'CHILD' };
      // the edge of an element: a string past it belongs to no attribute or key
      if (t === 'JSX>' || t === '</>' || t === '/>') return { name: '' };
      if (depth < 0 && /^[A-Za-z_$]/.test(out[k - 1] ?? '') && t === '(')
        return { name: out[k - 1], call: true };
      if (t === ';' || t === ',') return { name: '' };
      if (t === '=' && out[k - 1] !== '=' && out[k - 1] !== '!') return { name: out[k - 1] };
      if (t === ':' && !ternary(k)) return { name: (out[k - 1] ?? '').replace(/^['"]|['"]$/g, '') };
    }
    return { name: '' };
  }

  // the names around this point: the key, and the key or declaration of everything that encloses it
  function names() {
    const found = [];
    for (let k = out.length - 1, depth = 0, take = true; k >= 0; k--) {
      const t = out[k];
      if (/^(?:[)\]}]|JSX})$/.test(t)) depth++;
      else if (/^(?:[([{]|JSX{)$/.test(t)) {
        if (depth > 0) depth--;
        else take = true;
      } else if (depth > 0) continue;
      else if (t === ';' || t === ',') take = false;
      else if (take) found.push(t);
    }
    return found.join(' ');
  }

  function word(raw, quote) {
    const prev = lastCode();
    const next = /^\s*(\S{0,3})/.exec(src.slice(i))?.[1] ?? '';
    const compared =
      /^(?:case|import|from|typeof|in)$/.test(prev) ||
      (prev === '=' && /^[=!]$/.test(out.at(-2) ?? '')) ||
      /^(?:===|!==|==|!=|in\b)/.test(next) ||
      (prev === '[' && /^[\w$)\]]/.test(out.at(-2) ?? ''));
    const { name: who, call: called } = owner();
    const call = prev === '(' ? (out.at(-2) ?? '') : '';
    const logic =
      /^(?:require|includes|startsWith|endsWith|indexOf|get|set|has|querySelector|getElementById|addEventListener|cn|clsx|cva|twMerge)$/;
    // a leading space marks a JSX attribute: only the text attributes hold words
    const attribute = who.startsWith(' ');
    const spoken = attribute && TEXT_ATTR.test(who.slice(1));
    const shown =
      spoken || who === 'CHILD' || MESSAGE_CALL.test(call) || (called && MESSAGE_CALL.test(who));
    // anywhere else: Arabic, or a sentence of several words under a key that names shown text
    const keyed = () =>
      ARABIC.test(raw) ||
      (TEXT_KEY.test(who.trim()) && /\s/.test(raw.trim()) && !LOOKS.test(names()));
    if (
      !drawn &&
      !compared &&
      (!attribute || spoken) &&
      !SETTING.test(who.trim()) &&
      !logic.test(call) &&
      !logic.test(who) &&
      isWords(raw) &&
      (shown || keyed())
    )
      push('"WORDS"' + marks(raw));
    else push(quote + raw + quote);
  }

  function quoted(q) {
    let s = '';
    for (i++; src[i] !== q; i++) {
      if (i >= src.length || src[i] === '\n') fail('unterminated string');
      if (src[i] === '\\') s += src[i++];
      s += src[i];
    }
    i++;
    return s;
  }

  function template() {
    let s = '';
    let holes = false;
    const mark = out.length;
    push('`');
    for (i++; src[i] !== '`'; ) {
      if (i >= src.length) fail('unterminated template');
      if (at('${')) {
        holes = true;
        push(s + '${');
        s = '';
        i += 2;
        code('}');
        push('}');
      } else {
        if (src[i] === '\\') s += src[i++];
        s += src[i++];
      }
    }
    i++;
    if (holes) push(s + '`');
    else {
      out.length = mark;
      word(s, '`');
    }
  }

  function regex() {
    const from = i;
    let cls = false;
    for (i++; cls || src[i] !== '/'; i++) {
      if (i >= src.length || src[i] === '\n') fail('unterminated regex');
      if (src[i] === '\\') i++;
      else if (src[i] === '[') cls = true;
      else if (src[i] === ']') cls = false;
    }
    for (i++; /[a-z]/i.test(src[i] ?? ''); i++);
    push(src.slice(from, i));
  }

  function skipSpace() {
    for (;;) {
      if (/\s/.test(src[i] ?? '')) i++;
      else if (at('//')) while (i < src.length && src[i] !== '\n') i++;
      else if (at('/*')) {
        const end = src.indexOf('*/', i + 2);
        if (end < 0) fail('unterminated comment');
        i = end + 2;
      } else return;
    }
  }

  const exprStart = () => /^(?:|[(=,:?[{};!&|>+\-*%^~]|return|default|=>|JSX\{)$/.test(lastCode());

  /** code until the closing brace of the current level (or the end of the file) */
  function code(until) {
    let depth = 0;
    for (;;) {
      skipSpace();
      if (i >= src.length) {
        if (until) fail('unclosed brace');
        return;
      }
      const c = src[i];
      if (c === '}' && depth === 0) {
        if (!until) fail('stray brace');
        i++;
        return;
      }
      if (c === '"' || c === "'") word(quoted(c), c);
      else if (c === '`') template();
      else if (c === '/' && (exprStart() || lastCode() === '<')) regex();
      else if (
        jsx &&
        c === '<' &&
        exprStart() &&
        /^<(?:[A-Za-z]|>)/.test(src.slice(i, i + 2)) &&
        !/^<[A-Za-z_]\w*\s*(?:,|extends\s)/.test(src.slice(i, i + 60))
      )
        element();
      else {
        const m = /^(?:[A-Za-z_$؀-ۿ][\w$؀-ۿ]*|\d[\w.]*|=>|.)/u.exec(src.slice(i))[0];
        if (m === '{') depth++;
        if (m === '}') depth--;
        if (/^[)\]}]$/.test(m) && lastCode() === ',') out.pop(); // trailing comma added by the formatter
        push(m);
        i += m.length;
      }
    }
  }

  function element() {
    i++; // <
    const name = /^[\w.:-]*/.exec(src.slice(i))[0];
    i += name.length;
    push('<' + name);
    if (at('<')) {
      // type arguments on a component: kept as they are
      let n = 0;
      const from = i;
      do {
        if (i >= src.length) fail('unclosed type arguments');
        if (src[i] === '<') n++;
        else if (src[i] === '>' && src[i - 1] !== '=') n--;
        i++;
      } while (n);
      push(src.slice(from, i));
    }
    let picture = /^(?:style|script)$|icon|symbol/i.test(name);
    for (;;) {
      skipSpace();
      if (at('/>')) {
        i += 2;
        push('/>');
        return;
      }
      if (at('>')) break;
      if (at('{')) {
        i++;
        push('{');
        code('}');
        push('}');
        continue;
      }
      const attr = /^[A-Za-z_$][\w$:-]*/.exec(src.slice(i))?.[0] ?? fail(`unreadable tag <${name}`);
      i += attr.length;
      push(' ' + attr);
      skipSpace();
      if (src[i] !== '=') continue;
      i++;
      skipSpace();
      push('=');
      const q = src[i];
      if (q === '"' || q === "'") {
        const end = src.indexOf(q, i + 1);
        if (end < 0) fail('unterminated attribute');
        const v = src.slice(i + 1, end);
        i = end + 1;
        // other text-like attributes hold a setting as often as a message: only a sentence or Arabic counts
        const message =
          TEXT_ATTR.test(attr) ||
          (TEXT_KEY.test(attr) &&
            (ARABIC.test(v) || /\s/.test(v.trim())) &&
            !LOOKS.test(`${name} ${attr}`));
        push(message && isWords(v) ? '"WORDS"' + marks(v) : q + v + q);
        if (/^class(?:Name)?$/.test(attr) && /icon|symbol/i.test(v)) picture = true;
      } else if (q === '{') {
        i++;
        const mark = out.length;
        push('{');
        code('}');
        push('}');
        if (/^class(?:Name)?$/.test(attr) && /icon|symbol/i.test(out.slice(mark).join(' ')))
          picture = true;
      } else fail('unreadable attribute value');
    }
    i++; // >
    push('JSX>');
    if (picture) drawn++;
    for (;;) {
      if (i >= src.length) fail(`unclosed <${name}>`);
      if (at('</')) {
        const end = src.indexOf('>', i);
        if (end < 0 || src.slice(i + 2, end).trim() !== name) fail(`mismatched </ in <${name}>`);
        i = end + 1;
        push('</>');
        if (picture) drawn--;
        return;
      }
      if (at('<')) element();
      else if (at('{')) {
        i++;
        const mark = out.length;
        push('JSX{');
        code('}');
        if (out.length === mark + 1)
          out.pop(); // a comment only
        else push('JSX}');
      } else {
        const m = /^[^<{]+/.exec(src.slice(i))[0];
        if (/[}>]/.test(m)) fail('unreadable JSX text');
        i += m.length;
        // a run with no letter or digit is a picture or punctuation: it must stay as it is
        if (m.trim() && (drawn || !/[\p{L}\p{N}]/u.test(m.replace(/&#?\w+;/g, ''))))
          push(m.trim() + marks(m));
        else if (m.trim()) {
          // a space at either end on the same line is rendered; one with a line break is dropped by JSX
          const inline = edge => /^[^\n]+$/.test(edge.exec(m)[0]);
          push(`TEXT${inline(/^\s*/) ? ' <' : ''}${inline(/\s*$/) ? ' >' : ''}${marks(m)}`);
        } else if (!m.includes('\n')) push(' ');
      }
    }
  }

  code();
  return out;
}

function sameJson(a, b, file, key = '', path = '') {
  if (a === b) return true;
  if (typeof a === 'string' && typeof b === 'string') {
    // a message file holds messages; elsewhere only Arabic, or a sentence under a key that names shown text
    const shown =
      MESSAGE_FILE.test(file) ||
      (ARABIC.test(a) && ARABIC.test(b)) ||
      (TEXT_KEY.test(key) &&
        /\s/.test(a.trim()) &&
        /\s/.test(b.trim()) &&
        !LOOKS.test(`${file} ${path}`));
    return shown && !SETTING.test(key) && marks(a) === marks(b) && isWords(a) && isWords(b);
  }
  if (
    !a ||
    !b ||
    typeof a !== 'object' ||
    typeof b !== 'object' ||
    Array.isArray(a) !== Array.isArray(b)
  )
    return false;
  const ka = Object.keys(a);
  const kb = Object.keys(b);
  return (
    ka.length === kb.length &&
    ka.every(
      (k, n) =>
        k === kb[n] && sameJson(a[k], b[k], file, Array.isArray(a) ? key : k, `${path} ${k}`)
    )
  );
}

/** true only when `after` differs from `before` in visible words and nothing else. */
export function wordsOnly(path, before, after) {
  if (typeof before !== 'string' || typeof after !== 'string') return false;
  try {
    if (/\.json$/i.test(path)) return sameJson(JSON.parse(before), JSON.parse(after), path);
    if (/\.txt$/i.test(path)) return Boolean(after.trim());
    if (!CODE_FILE.test(path)) return false;
    const jsx = !/\.ts$/i.test(path);
    const a = skeleton(before, jsx);
    const b = skeleton(after, jsx);
    return a.length === b.length && a.every((t, n) => t === b[n]);
  } catch {
    return false;
  }
}

/** Is every visual file a modification that differs in visible words alone? */
export async function allWordsOnly(hit, { entries, read }) {
  if (!hit.length) return false;
  for (const file of hit) {
    if (entries.find(e => e.filename === file)?.status !== 'modified') return false;
    if (!wordsOnly(file, await read('before', file), await read('after', file))) return false;
  }
  return true;
}

/** The PR of this workflow run, read through the API as data: nothing from it is checked out or run. */
export async function githubChange(env, get = fetch) {
  const event = JSON.parse(readFileSync(env.GITHUB_EVENT_PATH, 'utf8'));
  const { number, base, head } = event.pull_request;
  const api = `${env.GITHUB_API_URL ?? 'https://api.github.com'}/repos/${env.GITHUB_REPOSITORY}`;
  const call = async (path, accept = 'application/vnd.github+json') => {
    const r = await get(api + path, {
      signal: AbortSignal.timeout(20_000),
      headers: { Authorization: `Bearer ${env.GITHUB_TOKEN}`, Accept: accept },
    });
    if (!r.ok) throw new Error(`GET ${path} -> HTTP ${r.status}`);
    return accept.includes('raw') ? r.text() : r.json();
  };
  const entries = [];
  for (let page = 1; page <= 30; page++) {
    const batch = await call(`/pulls/${number}/files?per_page=100&page=${page}`);
    entries.push(...batch);
    if (batch.length < 100) break;
  }
  // the file list is the PR as it is now: it must be the commit this run is judging, and complete
  const now = await call(`/pulls/${number}`);
  if (now.head.sha !== head.sha) throw new Error('the PR head moved');
  if (now.changed_files !== entries.length) throw new Error('incomplete file list');
  const since = (await call(`/compare/${base.sha}...${head.sha}?per_page=1`)).merge_base_commit.sha;
  const read = (side, file) =>
    call(
      `/contents/${file.split('/').map(encodeURIComponent).join('/')}?ref=${side === 'before' ? since : head.sha}`,
      'application/vnd.github.raw+json'
    );
  return { entries, read };
}

/** The same, from a local repository: for checking a branch before it is pushed. */
export function gitChange(base, head) {
  const git = (...args) => execFileSync('git', args, { encoding: 'utf8', maxBuffer: 1e8 });
  const since = git('merge-base', base, head).trim();
  const state = { M: 'modified', A: 'added', D: 'removed' };
  const entries = git('diff', '--name-status', '--no-renames', '-z', since, head)
    .split('\0')
    .filter(Boolean)
    .reduce(
      (all, x, n, list) => (n % 2 ? all : [...all, { status: state[x], filename: list[n + 1] }]),
      []
    );
  return {
    entries,
    read: async (side, file) => git('show', `${side === 'before' ? since : head}:${file}`),
  };
}
