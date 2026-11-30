> STALE FOR D1 (canon audit matrix s4 #2, 2026-11-30): this standard was written for Postgres (Neon/Hyperdrive/RLS). Ebda runs on Cloudflare D1, which has neither RLS nor Hyperdrive; tenant scope is ONE query layer (canon D09-033, tested by ops/tenant-isolation.mjs and ops/two-store.mjs). Do not grade D1 repos against this file. Listed in test/standards-canon.test.ts.

# Many cron triggers on one small database

Pack: cloudflare, reliability | Probe type: S+J | Source: Ebda AI Studio audit 2026-10-26 OPS-19

## Claim
A database with a small compute floor plus dozens of crons and queue consumers on it pins the compute and queues work behind itself.

## Scenario
Ebda's production database compute was pinned at 0.25 CU with 28 cron jobs and queue consumers on it.

## Source candidate
- (medium) wrangler config schedules 20 or more cron triggers.

The probe is a bounded lexical check. It reports candidates with file/line evidence and does not claim that a local guard name proves the guard is effective. A judge must read the code behind every hit (reachability, middleware, framework semantics) before grading. This lens is judge-graded: the probe only locates the candidate, the verdict needs the surrounding product behaviour.

## Fix template
Stagger or merge crons, move heavy reads to replicas or analytics, size compute to the schedule.

Score 0: verified reachable unsafe behavior. Score 1: candidate exists but reachability/mitigation is unresolved. Score 2: inspected path has effective protection. N/A: no applicable source.
