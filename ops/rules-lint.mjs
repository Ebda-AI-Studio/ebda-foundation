#!/usr/bin/env node
// ops/rules-lint.mjs - fails when rules.yaml (rule -> enforcer -> test, canon D01-001) names a path that does not exist,
// claims an enforcer it does not name, or misses a constitution rule. Usage: node ops/rules-lint.mjs [rules.yaml] [--root DIR]
// rules.yaml is a flat list of maps with scalar values (no yaml dependency); the parser rejects anything else.
import { existsSync, readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { resolve, isAbsolute } from "node:path";
import { fileURLToPath } from "node:url";

const STATUSES = new Set(["enforced", "partial", "stated-only"]);
const KEYS = new Set([
  "id",
  "n",
  "rule",
  "status",
  "repo",
  "enforcer",
  "test",
  "note",
]);
export const CONSTITUTION_RULES = 34;

export function parseRules(text) {
  const rows = [];
  let cur = null;
  text.split("\n").forEach((raw, i) => {
    const line = raw.replace(/\s+$/, "");
    if (!line.trim() || line.trim().startsWith("#")) return;
    const start = line.match(/^- ([a-z]+):\s*(.*)$/);
    const cont = line.match(/^ {2}([a-z]+):\s*(.*)$/);
    const m = start || cont;
    if (!m) throw new Error(`rules.yaml:${i + 1}: unsupported syntax: ${line}`);
    if (!KEYS.has(m[1]))
      throw new Error(`rules.yaml:${i + 1}: unknown key ${m[1]}`);
    if (start) {
      cur = { line: i + 1 };
      rows.push(cur);
    }
    if (!cur)
      throw new Error(`rules.yaml:${i + 1}: key before the first "- " row`);
    cur[m[1]] = m[2].replace(/^(['"])(.*)\1$/, "$2");
  });
  return rows;
}

const paths = (v) =>
  v
    ? v
        .split(",")
        .map((s) => s.trim())
        .filter(Boolean)
    : [];

// remote(repo, path) -> true | false | null (null = could not tell). Without it every other-repo path is reported UNCHECKED, never silently passed.
export function lintRules(rows, root, remote) {
  const problems = [];
  const ids = new Set();
  const nums = new Set();
  let unchecked = 0;
  const uncheckedPaths = [];
  for (const r of rows) {
    const at = `rules.yaml:${r.line} ${r.id ?? "?"}`;
    for (const k of ["id", "n", "rule", "status"])
      if (!r[k]) problems.push(`${at}: missing ${k}`);
    if (r.id && ids.has(r.id)) problems.push(`${at}: duplicate id`);
    ids.add(r.id);
    if (r.n) nums.add(Number(r.n));
    if (r.status && !STATUSES.has(r.status))
      problems.push(
        `${at}: status must be enforced|partial|stated-only, got ${r.status}`,
      );
    const enforcers = paths(r.enforcer);
    const tests = paths(r.test);
    if (r.status === "stated-only" && (enforcers.length || tests.length))
      problems.push(
        `${at}: stated-only row must not name an enforcer or test (set status partial/enforced, or drop them)`,
      );
    if (
      (r.status === "enforced" || r.status === "partial") &&
      !enforcers.length
    )
      problems.push(`${at}: ${r.status} needs an enforcer`);
    if (r.status === "enforced" && !tests.length)
      problems.push(
        `${at}: enforced needs a test that fails when the rule is broken`,
      );
    if (r.repo && r.repo !== "foundation") {
      for (const p of [...enforcers, ...tests]) {
        const found = remote ? remote(r.repo, p) : null;
        if (found === false)
          problems.push(`${at}: path does not exist in ${r.repo}: ${p}`);
        else if (found !== true) {
          unchecked++;
          uncheckedPaths.push(`${r.repo}:${p}`);
        }
      }
      continue;
    }
    for (const p of [...enforcers, ...tests]) {
      const abs = isAbsolute(p) ? p : resolve(root, p);
      if (!existsSync(abs)) problems.push(`${at}: path does not exist: ${p}`);
    }
  }
  for (let n = 1; n <= CONSTITUTION_RULES; n++)
    if (!nums.has(n)) problems.push(`constitution rule ${n} has no row`);
  return { problems, unchecked, uncheckedPaths };
}

if (
  process.argv[1] &&
  fileURLToPath(import.meta.url) === resolve(process.argv[1])
) {
  const args = process.argv.slice(2).filter((a) => a !== "--remote");
  const ri = args.indexOf("--root");
  const root = ri >= 0 ? resolve(args.splice(ri, 2)[1]) : process.cwd();
  const file = resolve(args[0] ?? resolve(root, "rules.yaml"));
  let rows;
  try {
    rows = parseRules(readFileSync(file, "utf8"));
  } catch (e) {
    console.error(`rules-lint: ${e.message}`);
    process.exit(1);
  }
  const remote = process.argv.includes("--remote")
    ? (repo, path) => {
        const r = spawnSync(
          "gh",
          ["api", `repos/Ebda-AI-Studio/${repo}/contents/${path}`, "--silent"],
          { encoding: "utf8" },
        );
        if (r.status === 0) return true;
        return /404|Not Found/.test(r.stderr ?? "") ? false : null;
      }
    : undefined;
  const { problems, unchecked, uncheckedPaths } = lintRules(rows, root, remote);
  for (const u of uncheckedPaths) console.log(`UNCHECKED ${u}`);
  const by = (s) => rows.filter((r) => r.status === s).length;
  console.log(
    `rules-lint: ${rows.length} rows - enforced ${by("enforced")}, partial ${by("partial")}, stated-only ${by("stated-only")}; ${unchecked} external path(s) unchecked`,
  );
  if (problems.length) {
    for (const p of problems) console.error(`FAIL ${p}`);
    process.exit(1);
  }
  console.log("rules-lint: OK");
}
