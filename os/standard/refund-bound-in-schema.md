# Refunded amount recorded with an abort on the charge bound

Pack: money, data | Probe type: S | Source: Ebda AI Studio audit 2026-10-26 DB-9

## Claim
Canon M13: never abort a write on an external money fact. A refund or chargeback that arrives after the money moved is recorded IN FULL; only the bookkeeping figure is clamped, excess raises a P1 alert, and a reconcile job settles it. A `CHECK (refunded <= charged)` is the forbidden shape because it turns a real chargeback-after-refund into a failed write and loses the debit.

## Scenario
Ebda WhatsApp 2026-10-27: a refunded<=charged trigger rejected a chargeback that arrived after a refund and the debit was lost. The earlier double-submit risk is closed in the app layer by an idempotency key, not by a schema bound.

## Source candidate
- (high) Schema has a CHECK or trigger that bounds a refunded/charged money column and so can abort a write.
- (medium) Refund write path with no clamp, no P1 alert on excess and no reconcile.

The probe is a bounded lexical check. It reports candidates with file/line evidence and does not claim that a local guard name proves the guard is effective. A judge must read the code behind every hit (reachability, middleware, framework semantics) before grading.

## Fix template
Record the external fact in full (integer piasters), clamp the bookkeeping figure, raise a P1 alert when refunded exceeds charged, and reconcile. Do NOT add `CHECK (refunded_amount <= amount)` or a trigger that rejects the row (canon M13).

Score 0: verified reachable unsafe behavior. Score 1: candidate exists but reachability/mitigation is unresolved. Score 2: inspected path has effective protection. N/A: no applicable source.
