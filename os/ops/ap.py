#!/usr/bin/env python3
"""ap (AHMAD-RETRO-1222 #1): ONE numbered digest of the pending action-table approvals.

READ-ONLY. It reads only the approvals QUEUE file (default ~/.claude/handoff/approvals-queue.md, env AP_QUEUE).
It never approves anything, never writes, and never opens the approval store (~/.claude/action-table): Ahmad runs the printed
approve command himself in his own terminal (action-table-approve.sh refuses without a TTY).

Usage: ap.py [--all] [--max N] [--queue FILE] [--now EPOCH]
  - entries are deduped on (class, rule, normalised action); the newest id of a group is the one shown, with a x-count
  - entries older than 48 h are EXPIRED: counted, hidden unless --all (they are not approved by waiting; re-trigger the action)
  - the numbered digest lists the freshest first; each item carries the exact terminal command
Exit 0 always (it is a view)."""
import os, re, sys, time, calendar

STALE_H = 48
args = sys.argv[1:]
show_all = '--all' in args
def opt(name, default):
    return args[args.index(name) + 1] if name in args and args.index(name) + 1 < len(args) else default
queue = opt('--queue', os.environ.get('AP_QUEUE') or os.path.expanduser('~/.claude/handoff/approvals-queue.md'))
maxn = int(opt('--max', '25'))
now = float(opt('--now', time.time()))
approve = os.environ.get('AP_APPROVE_CMD', os.path.expanduser('~/.claude/scripts/action-table-approve.sh'))

try:
    body = open(queue, encoding='utf-8', errors='replace').read()
except OSError:
    print(f'ap: no queue file at {queue}: nothing pending')
    sys.exit(0)

entries = []
for chunk in re.split(r'(?m)^<!-- id:', body)[1:]:
    m = re.match(r'([0-9a-f]+) -->\n### (\S+) - (\S+) - (\S+)', chunk)
    if not m:
        continue
    ident, ts, cls, rule = m.groups()
    am = re.search(r'(?ms)^- action: `(.*?)`?\n- session:', chunk)
    action = (am.group(1) if am else '').strip()
    sm = re.search(r'(?m)^- session: (\S+)', chunk)
    dm = re.search(r'(?m)^- decision: (.*)$', chunk)
    try:
        epoch = calendar.timegm(time.strptime(ts, '%Y-%m-%dT%H:%M:%SZ'))
    except ValueError:
        epoch = 0
    entries.append(dict(id=ident, ts=ts, epoch=epoch, cls=cls, rule=rule, action=action,
                        session=sm.group(1) if sm else '?', decision=dm.group(1) if dm else ''))

def norm(a):
    a = re.sub(r'\s+', ' ', a)
    a = re.sub(r'/(private/)?tmp/[^\s`\'"]*|/var/folders/[^\s`\'"]*', '<tmp>', a)
    a = re.sub(r'\b\d{4}-\d\d-\d\d[T ][\d:]+Z?\b|\b[0-9a-f]{12,}\b', '<x>', a)
    return a[:300]

groups = {}
for e in entries:
    k = (e['cls'], e['rule'], norm(e['action']))
    g = groups.setdefault(k, dict(newest=e, count=0))
    g['count'] += 1
    if e['epoch'] >= g['newest']['epoch']:
        g['newest'] = e

fresh, expired = [], []
for g in groups.values():
    age_h = (now - g['newest']['epoch']) / 3600
    (expired if age_h > STALE_H else fresh).append((age_h, g))
fresh.sort(key=lambda x: x[0])
expired.sort(key=lambda x: x[0])

def line(a):
    one = re.sub(r'\s+', ' ', a).strip()
    return one if len(one) <= 150 else one[:147] + '...'

print(f'ap: {len(fresh)} pending (deduped from {len(entries)} queue entries) · {len(expired)} expired (> {STALE_H} h, hidden{"" if not expired else "; ap --all shows them"})')
if not fresh:
    print('nothing to approve.')
for i, (age, g) in enumerate(fresh[:maxn], 1):
    e = g['newest']
    times = f' x{g["count"]}' if g['count'] > 1 else ''
    print(f'\n{i}. [{e["cls"]} / {e["rule"]}]{times} {age:.0f} h ago, session {e["session"]}')
    print(f'   {line(e["action"])}')
    print(f'   approve: {approve} {e["id"]} "<your words>"')
if len(fresh) > maxn:
    print(f'\n... {len(fresh) - maxn} more (ap --max {len(fresh)})')
if show_all and expired:
    print('\nEXPIRED (not approvable by waiting; the agent must re-trigger the action):')
    for age, g in expired:
        e = g['newest']
        print(f'  - [{e["cls"]} / {e["rule"]}] {age / 24:.1f} d ago x{g["count"]} id {e["id"]}: {line(e["action"])[:90]}')
print('\n(ap only reads the queue file; it approves nothing. Run an approve line in your own terminal.)')
