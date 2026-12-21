# ebda-foundation: repo rules

**Canon.** The rules of every Ebda AI Studio repo are in `EBDA-CANON.md`, the decisions in `DECISIONS.md` beside it; a decision wins over a rule. Both are kept in the company's own files, not in this public repo. Rule ids here (D07-008, M11) are canon ids. The short form each new product gets is `create/skeleton/CLAUDE.md.tmpl`.

- General rules, roles and limits live only in the owner's global `~/.claude/CLAUDE.md` (ONE-TRUTH-1222); it wins wherever this repo disagrees.
- This repo is public: no secrets, personal paths, client data or company papers.
- Design lands here first (M07): `design/DESIGN.md`, `packages/foundation/src/tokens.css`. Products vendor a tag with `ebda-foundation sync` and never edit the copy.
- Standards: `os/standard/00-index.md`. Rulings: `docs/rulings/<ID>.md`, each with "Cost if wrong". Changes: one line in `changelog.d/<slug>.md`.
- Tests: `npm test`, `npm run typecheck`, `npm run lint:workflows`, `bash os/tests/repo-wide.sh`. A new guard is shown failing without its fix.
- Merges go through `ops/merge-gate.sh`; a change under `os/cloud/brain` is done only when the live `/health` has it (`ops/brain-drift.mjs`).
