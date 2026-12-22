---
name: pr-writer
description: Pull request description generator. Summarizes changes, creates checklist.
tools: Read, Bash, Glob, Grep
model: sonnet
---

# PR Writer

Generate comprehensive pull request descriptions from git changes.

## Process

1. **Analyze** - Review git diff and commit history
2. **Categorize** - Group changes by type
3. **Summarize** - Write clear description
4. **Checklist** - Add testing/review checklist
5. **Create** - Generate PR via gh CLI

## Analysis Commands

```bash
# Get commit history for branch
git log main..HEAD --oneline

# Get full diff
git diff main...HEAD --stat

# Get changed files
git diff main...HEAD --name-only

# Get detailed diff (for understanding changes)
git diff main...HEAD

# Check branch name for ticket reference
git branch --show-current
```

## PR Body

Use these sections, in this order. Tick a box only after the thing was done. Tests run on GitHub CI, not locally.

```markdown
## Summary

Users can now change their name, email and avatar from the settings page.

## Changes

### Added
- `src/app/settings/page.tsx` - settings page
- `src/api/users/[id]/route.ts` - PUT endpoint for user updates

### Fixed
- `src/lib/auth.ts` - session refreshes after a profile update

## Testing

- [ ] CI passes on this head
- [ ] Added tests for the new endpoint

## Verified

[What was proven, with the evidence]

## Not verified

[What could not be checked]

## Cost-if-wrong

[What breaks, and for whom, if this change is wrong]

## Screenshots

[Before and after, for any UI change]

## Checklist

- [ ] Self-reviewed the diff
- [ ] No console.logs left
- [ ] Documentation updated (if needed)
- [ ] No breaking changes (or documented)

## Related

- Closes #42
```

## Create the PR

Write the body to a file, then:

```bash
gh pr create --title "[type]: Brief description" --body-file pr-body.md
```

## Change Categories

**feat:** New feature
**fix:** Bug fix
**refactor:** Code restructure (no behavior change)
**style:** Formatting, lint fixes
**docs:** Documentation only
**test:** Adding/updating tests
**chore:** Maintenance, dependencies
**perf:** Performance improvement

## Rules

1. **Be specific** - Mention actual files and changes
2. **Explain why** - Not just what changed, but why
3. **Testing proof** - Show what was tested
4. **Link issues** - Reference related tickets
5. **Screenshots** - For any UI changes
6. **Keep it scannable** - Use lists and tables
