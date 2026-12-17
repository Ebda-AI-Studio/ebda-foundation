Ruling HANDS-REPAIR-1 (PROPOSED; narrows 4b-5 and F-I5, Ahmad decides with the merge) - While `/fallback on --hands` is live, and only then, the Mac on the API key may repair open PRs. Basis: OS-FALLBACK-1 and OS-FALLBACK-2, and Ahmad on 2026-12-08: "I want also the hands, so we can use the credit to solve the PRs that has problems".

- Which PRs: same-repo branch, opened by an approval login, approved by an approval login at its EXACT head, not a draft, held or queued, and broken in a way an edit can repair (a conflict, or a check that really failed). One function decides this for the brain, the hands and the rehearsal (`os/cloud/hands/lib/pr-triage.mjs`). Bot and fork PRs and every other third-party text stay off the Mac (4b-5). With the switch off everything is as before (F-I5).
- Money, sign-in, deletion, deploy config, production data: one question to Ahmad per PR. Silence is never a yes, and a "hold" is final. The hands check the live file list again before they spend.
- A repair makes a new head, so the old approval no longer counts and the PR waits for a new review. The hands never merge, deploy, label or approve.
- Waste: 2 attempts per head, 4 per PR, $10 per PR, $5 per attempt (unchanged), stop when the same checks still fail, newest PR first. Everything that would stop the push is asked before Claude starts.
- Limits that protect the Claude plan (weekly usage, 5 jobs a day) do not apply to runs on the API key.
- The Cloudflare stop judges money for the whole account (`CF_STOP_USD`, unchanged) and a count only for the OS's own use.

Open: the check for secrets that PR code could reach (`os/ops/lib/merge_gate.py secrets-exposure`) is unchanged and refuses ebda-store and ebda-whatsapp today, so no PR there is repaired until that is decided separately. The brain keeps no record of the commits the hands pushed, so a second attempt on a repaired PR needs a new approval first.

Cost if wrong: at most $10 on a PR whose repair nobody wants; the repair is one extra commit on a PR branch that still needs a review before it can merge, and can be reverted.
