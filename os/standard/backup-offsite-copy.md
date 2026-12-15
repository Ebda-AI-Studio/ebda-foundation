# Backups stay inside the Cloudflare account (single-account residual accepted)

Pack: data | Probe type: S | Source: Ebda master catalogue 2026-10-26 sec.7 L08

## Claim
Decision 9: NO second-account or second-provider backups. Backups stay on Cloudflare in the same account: D1 Time Travel, Durable Object PITR and R2 dumps. The residual risk (one account is a single point of failure) is accepted by Ahmad.

## Scenario
Ebda had no restorable copy and the Mac copy had gaps (M-011, M-035, M-036). The earlier remedy, a second provider/account copy, was ruled out by Decision 9.

## Source candidate
- (high) No D1 Time Travel / DO PITR / R2 dump covering the system of record inside the Cloudflare account.
- (info) A backup destination outside the Cloudflare account: not required, do not add one.

The probe is a bounded lexical check. It reports candidates with file/line evidence and does not claim that a local guard name proves the guard is effective. A judge must read the code behind every hit (reachability, middleware, framework semantics) before grading.

## Fix template
Keep Time Travel + PITR + scheduled R2 dumps in the same account and alert on a missing day. Do NOT add a second account/provider. ITEM FOR AHMAD (not decided here): the Mac-local pull of backups (os/ops/backup-ebda-cloudflare.sh) is a copy off the account; whether it stays is his call.

Score 0: verified reachable unsafe behavior. Score 1: candidate exists but reachability/mitigation is unresolved. Score 2: inspected path has effective protection. N/A: no applicable source.
