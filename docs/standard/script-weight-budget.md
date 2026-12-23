# Script weight budget

Every app that ships scripts to a browser names a budget for them (register row 3701, OPTIMIZE-1221). The shared check is
`ops/script-weight-check.mjs`, vendored to products with `ebda-foundation sync --ops`.

- **What is counted:** the gzip size of every `.js`, `.mjs` and `.cjs` file under the app's build output folder. It is the whole app, not one page: it does not see whether a script loads at once or later.
- **Warning** from 95 % of the budget. **Failure** above 100 %. A missing folder or one with no script fails.
- **A product only names its numbers**, in one file, and runs the check after its build:

```json
{ "web": { "dir": "apps/web/.next/static", "budgetGzipBytes": 600000 } }
```

```sh
node scripts/foundation/script-weight-check.mjs --config script-weight.json --app web
```

- **Taking the number:** build main, run `--measure <folder>` on it and write down the budget it prints (today's size plus 7 %).
- Raising a budget is a reviewed change with the reason in the pull request.
- Vendoring the file runs nothing. A pull request can only fail after its product adds the config and the step.
