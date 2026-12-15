# Migration deploy needs a label only when it is destructive

Pack: cicd, data | Probe type: S | Source: Ebda master catalogue 2026-10-26 sec.7 L59

## Claim
Decision 7: auto-deploy on green with auto-rollback. A human label or approval gates ONLY money, auth, destructive migrations and infra deletes. An expand-only migration (canon D07-021) deploys without approval; requiring an approval environment on every migration is the old stance and is withdrawn.

## Scenario
Ebda once could not enforce required checks, so every migration waited on a manual environment approval. Branch protection and the merge gate now exist (matches store #1172).

## Source candidate
- (high) Workflow applies a DESTRUCTIVE migration (DROP/TRUNCATE/column removal) with no label or approval gate.
- (info) Workflow gates an expand-only migration behind a manual approval: remove it.

The probe is a bounded lexical check. It reports candidates with file/line evidence and does not claim that a local guard name proves the guard is effective. A judge must read the code behind every hit (reachability, middleware, framework semantics) before grading.

## Fix template
Expand-only: migrate, verify, deploy, auto-rollback, no approval. Destructive, money or auth migrations: require the `destructive-migration` / deploy-change label before the deploy job runs.

Score 0: verified reachable unsafe behavior. Score 1: candidate exists but reachability/mitigation is unresolved. Score 2: inspected path has effective protection. N/A: no applicable source.
