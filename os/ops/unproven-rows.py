#!/usr/bin/env python3
"""One line: register rows that are merged but not proven live, and how old the oldest is (LEARN-1222).
Usage: unproven-rows.py <register.md> [YYYY-MM-DD today]
A row's age counts from when it first became MERGED-NOT-VERIFIED-LIVE in its unbroken run of "was:" history. Rows of the paused Chat
product are left out, as in the register count. Anything unreadable prints "not known" and exits 2, never 0 rows."""
import datetime
import re
import sys

STATE = 'MERGED-NOT-VERIFIED-LIVE'


def since(cell):
    first = None
    for part in re.split(r'\s*·\s*was:?\s+', cell):
        if not part.startswith(STATE):
            break
        found = re.search(r'\d{4}-\d{2}-\d{2}', part)
        if found:
            first = found.group(0)
    return first


def main(argv):
    try:
        with open(argv[0], encoding='utf-8') as handle:
            lines = handle.read().split('\n')
        start = next(i for i, line in enumerate(lines) if line.startswith('**Status legend (this table):**'))
        today = datetime.date.fromisoformat(argv[1]) if len(argv) > 1 else datetime.datetime.now(datetime.timezone.utc).date()
        rows, dates = 0, []
        for line in lines[start:]:
            cells = [c.strip() for c in re.split(r'(?<!\\)\|', line.strip().strip('|'))]
            if not line.startswith('|') or len(cells) < 3 or cells[1] == 'Chat' or not cells[2].startswith(STATE):
                continue
            rows += 1
            day = since(cells[2])
            if day:
                dates.append(datetime.date.fromisoformat(day))
    except Exception:
        print('merged but unproven: not known (register unreadable)')
        return 2
    text = f'merged but unproven: {rows} rows'
    if dates:
        text += f', oldest {(today - min(dates)).days} days (since {min(dates).isoformat()})'
    if rows > len(dates):
        text += f', {rows - len(dates)} with no date'
    print(text)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
