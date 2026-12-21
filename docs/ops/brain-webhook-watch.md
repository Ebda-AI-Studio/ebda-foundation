# Brain webhook watchdog (Mac)

The user LaunchAgent `com.ebda.os.brain-webhook-watch` runs
`~/.claude/scripts/brain-webhook-watch.sh` when loaded and every 5 minutes.

## What it does

- It asks the Brain for Telegram webhook info (`GET /api/telegram/webhook/info`).
  If the URL is nonempty, it exits quietly. It does not test webhook delivery.
- If the URL is empty, it logs the problem, asks the Brain to set the webhook
  (`POST /api/telegram/webhook/set`), then checks the URL again.
- If the URL is back, it tries to send a Telegram alert asking the operator to
  retry recent card taps. If the reset cannot be verified, it tries to send an
  alert that card taps will not work until the webhook is fixed. Alert delivery
  is best effort and does not affect the exit code.

## Exit codes and log

- `0`: The URL was already set or was restored.
- `1`: The URL was missing and the watchdog could not verify that it was restored.
- `2`: The initial info request failed or the response could not be read. The
  watchdog does not attempt a reset or send a Telegram alert in this case.

Check `~/Library/Logs/ebda-os-brain-webhook-watch.log` for timestamped errors and
reset results. A healthy check does not write a log entry.

## Stop the watchdog

Run this as the logged-in user who owns the LaunchAgent:

```sh
launchctl bootout "gui/$(id -u)/com.ebda.os.brain-webhook-watch"
```

This unloads the local job; it does not remove the Telegram webhook.
