# Rules map (canon D01-001)

`rules.yaml` at the repo root maps each of the 34 constitution rules to its enforcer (script, hook, workflow) and the test that fails when the rule is broken. A rule with no enforcer is a preference: its row says `stated-only`.

- Statuses: `enforced` (enforcer + test), `partial` (enforcer covers part; `note` says which), `stated-only` (prose only; names no enforcer).
- `node ops/rules-lint.mjs` (also `npm run lint:rules`, run in the CI test job) fails when a foundation row names a path that does not exist, an enforced/partial row names no enforcer, an enforced row has no test, a stated-only row claims an enforcer, an id repeats, or a rule number 1..34 is missing.
- Rows with `repo: ebda-store` or `repo: ebda-whatsapp` are printed as `UNCHECKED <repo>:<path>` (never silently passed); `--remote` checks each with `gh api` against Ebda-AI-Studio/<repo> and fails on a 404.
- Change a row in the same PR that lands or removes its enforcer. A row only moves up with a test.
