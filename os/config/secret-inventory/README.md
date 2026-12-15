# Secret inventory (names and dates only)

`os/ops/key-age-alarm.sh` (canon D09-007, register Decision 34) reads `~/.ebda/secret-inventory.json` and alerts when a secret is past its rotation age.

- **Never commit the real file and never put a value in it.** It lists names, a category and dates only. Keep it at `~/.ebda/secret-inventory.json` (override with `KEY_INVENTORY`).
- Start from `secret-inventory.example.json` (all entries are fake).
- Fields: `name` (the secret's name), `category`, `created` and optional `rotated` (`YYYY-MM-DD`), optional `where`.
- Category `payment`, `whatsapp` or `signing` = rotate every 6 months (180 days). Anything else = 12 months (365 days). Age counts from the later of `created` and `rotated`.
- After a rotation (new key, deploy, verify, revoke the old one) set `rotated` to that day. Rotate on any exposure at once, whatever the age.
- Optional: `KEY_AGE_WRANGLER_DIRS="<worker dir> <worker dir>"` makes the alarm run `wrangler secret list --format json` (names only) in each directory and flag a Worker secret that has no inventory entry.
- Run: `key-age-alarm.sh` prints findings and exits 1 when something is due; `--notify` also sends one Telegram a day. Scheduled daily by `com.ebda.os.key-age-alarm`.
