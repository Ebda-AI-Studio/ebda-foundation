# PR quality guards

`pr-body-check.mjs` (PR body sections, fix rule, review-finding learning loop) and `slop-guard.mjs` (six baselined rules). Standard: `os/standard/pr-quality.md`. Workflow: `.github/workflows/pr-quality.yml` (reusable; copy with `on: pull_request_target` types `[opened, synchronize, reopened, edited, ready_for_review]` until Actions access on this repo is `organization`). It runs from the base branch and judges the PR against the base's baseline and eslint suppressions (Ruling PRQ-3).

Adopt in a product repo:
1. Copy both scripts to `.github/pr-quality/`; add `.github/PULL_REQUEST_TEMPLATE.md` with the three sections.
2. `.pr-quality.json`: `{ "roots": ["apps","packages"], "locales": ["<dir of locale json>"], "baseline": ".pr-quality-baseline.json", "bodyCheckEnforceFrom": "<ISO date>" }` (the body check only warns before that date). After that date a body that lacks its sections is PENDING, not red (RETRO-1222): the job stays green and posts the commit status `PR body sections (status)` (pending, then success); the caller workflow must grant `statuses: write`, and a failed status write fails the job (a missing status never reads as green). An unreadable issue lookup still fails the job.
3. `node .github/pr-quality/slop-guard.mjs --update --init` once, review the baseline, commit it.
4. Add the ESLint rules named in the standard (warnings that are errors in CI).

`node slop-guard.mjs --list` prints every current violation.

## Capability baselines (lens 192)

`capability-ratchet.mjs --base <base> --pr <pr>` fails a PR whose `capabilities/baselines/*.json` holds an id the base branch's file lacks. Adopt: copy it next to `slop-guard.mjs` (it imports `readJsonRegular` from it) into `.github/pr-quality/`; the `capability-ratchet` job in `pr-quality.yml` runs it from the base checkout. A base without baselines (the adoption PR) is allowed. See `docs/standard/capability-registry.md`.

## Visual direction gate (canon M06)

`visual-gate.mjs` + `visual-paths.json` (the ONE list of visual paths, edit the JSON, not the script): a PR touching a visual path (a rename OUT of one counts, via `previous_filename`) needs `Direction: <id>` and `Side-by-side: <https link>` in its body, else the `visual-direction` job fails. The id is only FORMAT-checked (non-empty, not a placeholder) unless the repo adds `.github/pr-quality/directions.json` (`{"ids": ["D-GOLD-2", ...]}`); when that file exists the workflow passes it and the id must be in the list. The workflow must run on `pull_request_target` with `edited` among its types so a body fix re-runs the check. Adopt: copy `visual-gate.mjs` and `visual-paths.json` to `.github/pr-quality/` and trim `paths`. An unreadable config or list fails the job.

**Words only (SHEET-WORDS-1223).** A PR whose visual files differ only in visible words needs neither line. `visual-words.mjs` (copy it too) decides from the files, never from the PR text: each version is read with the words blanked (JSX text, message strings, text attributes, comments) and the two must be identical. It asks for the lines for a class, style, CSS, SVG or image change, an added, removed or moved element, changed code, a new, renamed or deleted file, and anything it cannot fetch or read. It reads the PR through the GitHub API as data. Known limits it keeps: several-word font or colour names under a text-named key with no font or colour name around it; an icon font whose class names neither icon nor symbol; a longer or shorter sentence that wraps differently. Before a push: `CHANGED_FILES=... node visual-gate.mjs --git origin/main HEAD`.
