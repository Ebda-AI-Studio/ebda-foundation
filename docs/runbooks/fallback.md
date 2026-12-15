# Keep merging when the Claude usage ends

One switch. Finished, reviewed work keeps merging without any AI, in Ebda Store, Ebda Chat and the foundation.

## The switch

Send these to the Ebda bot on Telegram. An answer comes within one to three minutes.

| Send | What happens |
|---|---|
| `/fallback on` | Merging starts. The answer says how many PRs are ready, and which ones wait and why. |
| `/fallback status` | Shows if it runs, the last merge, and the same list. |
| `/fallback off` | Nothing new merges, also not a PR whose checks are still being waited for: that step reads the stop file once more right before it merges, and stops. Only a merge command that was already sent (a few seconds) can still finish. PRs already in GitHub's merge queue still merge. `off` works however old the message is. |
| `/fallback on --force` | Use this when the answer to `on` says a session still holds a repo, and you know that session is over. |

The same in Terminal: `~/.claude/scripts/fallback.sh on`, `off`, `status`.
To see what would happen without starting anything: `~/.claude/scripts/fallback.sh on --dry-run`.

An "on" older than 15 minutes is ignored, so an old "on" can never start it later. Send it again. An "on" sent before the last "off" is never run. A typo ("on --dryrun", any unknown word) switches nothing on and says so.

Right before every merge the loop looks again at: the stop files and the switch, the PR (open, not a draft, into main, still the reviewed version, no `hold`, review labels still there), and the review. Anything unclear stops that merge. The loop also merges nothing while its own copy of the merge script is not exactly main's latest, and after 30 minutes of not being able to read GitHub or update that copy it raises one alert.

## What it does

- It merges a PR only when **its latest version** was reviewed and approved, all its checks are green, and it has no conflict.
- If a review said no, the PR waits. If a PR changed after its review, it waits for a new review.
- If main is red, only a reviewed repair merges.
- If a PR falls out of the merge queue, it is tried again after 10 minutes, three times at most. Then it is named in the status.
- If the internet drops, it waits and goes on by itself. If the Mac restarts, it starts again by itself after you log in, and tells you.

## What it never does

- It never reviews, approves or labels anything. **Work that nobody reviewed waits until Claude is back.**
- It never repairs a red PR or a conflict.
- It uses no AI and costs no API credit. Only `/fallback on --hands` uses API credit. That is a separate switch.
- It never skips your approval for money, sign-in or deleting data.

So "nothing merges" can be correct: it means nothing is both reviewed and green. The status says which of the two is missing.

## Before the usage ends

Ask Claude to review the PRs that should merge. Then send `/fallback on` and read the numbers: "ready to merge" is what will go in.

## What must be true on the Mac

1. It is on, logged in, connected to power and to the internet.
2. It does not sleep. The switch does not keep the Mac awake. In System Settings, Battery, Options: turn on "Prevent automatic sleeping on power adapter when the display is off". Keep the lid open.
3. The external disk is not needed. The projects folder in its normal place is.
4. If the answer says "stale", the installed copy is old: run `bash os/install.sh` in the foundation folder.

Do not work with a Claude controller session in the same repos while it is on. Send `/fallback off` first.
