# Interactive element smaller than 44px (48px on merchant flows)

Pack: frontend | Probe type: S | Source: Ebda AI Studio audit 2026-10-26 UI-10

## Claim
Decision 40: tap targets are at least 44 px everywhere (company, marketing, help, docs, status, products) and at least 48 px on main one-handed merchant flows (mark them `merchant-flow`). 24 px is the WCAG 2.2 AA 2.5.8 legal minimum, NOT our floor.

## Scenario
Ebda storefronts had small targets; a 24 px floor still leaves thumbs missing buttons on a phone.

## Source candidate
- (medium) Button/link sized below 44px (Tailwind h-1..h-10 / size-1..size-10 without padding that restores 44px); below 48px inside a `merchant-flow`.

The probe is a bounded lexical check. It reports candidates with file/line evidence and does not claim that a local guard name proves the guard is effective. A judge must read the code behind every hit (reachability, middleware, framework semantics) before grading.

## Fix template
Use min-h-11 min-w-11 (44px) or larger, or padding that reaches it; min-h-12 (48px) on merchant flows. `targetSizeIssues` in packages/foundation/src/design-guards.ts enforces it.

Score 0: verified reachable unsafe behavior. Score 1: candidate exists but reachability/mitigation is unresolved. Score 2: inspected path has effective protection. N/A: no applicable source.
