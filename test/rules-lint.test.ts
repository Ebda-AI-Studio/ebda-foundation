import { spawnSync } from "node:child_process";
import {
  mkdtempSync,
  mkdirSync,
  writeFileSync,
  rmSync,
  readFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
// @ts-expect-error plain .mjs ops script
import { parseRules, lintRules } from "../ops/rules-lint.mjs";

const repo = resolve(import.meta.dirname, "..");
const dirs: string[] = [];
afterEach(() => {
  while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true });
});

// A 34-row file where every row is stated-only, plus overrides for rows we want to probe.
function rulesText(override: Record<number, string> = {}): string {
  let out = "";
  for (let n = 1; n <= 34; n++)
    out +=
      override[n] ??
      `- id: R${n}\n  n: ${n}\n  rule: rule ${n}\n  status: stated-only\n`;
  return out;
}
function run(text: string, files: string[] = []) {
  const root = mkdtempSync(join(tmpdir(), "rules-lint-"));
  dirs.push(root);
  for (const f of files) {
    mkdirSync(join(root, f, ".."), { recursive: true });
    writeFileSync(join(root, f), "x");
  }
  writeFileSync(join(root, "rules.yaml"), text);
  return spawnSync("node", [join(repo, "ops/rules-lint.mjs"), "--root", root], {
    encoding: "utf8",
  });
}

describe("rules-lint", () => {
  it("the committed rules.yaml passes against this repo (every foundation path exists)", () => {
    const r = spawnSync(
      "node",
      [join(repo, "ops/rules-lint.mjs"), "--root", repo],
      { encoding: "utf8" },
    );
    expect(r.stderr).toBe("");
    expect(r.status).toBe(0);
  });
  it("accepts a complete honest file", () => {
    expect(run(rulesText()).status).toBe(0);
  });
  it("fails when an enforcer path does not exist", () => {
    const t = rulesText({
      2: "- id: A\n  n: 2\n  rule: x\n  status: partial\n  enforcer: ops/missing.sh\n",
    });
    const r = run(t);
    expect(r.status).toBe(1);
    expect(r.stderr).toContain("path does not exist: ops/missing.sh");
  });
  it("fails when a test path does not exist even though the enforcer does", () => {
    const t = rulesText({
      2: "- id: A\n  n: 2\n  rule: x\n  status: enforced\n  enforcer: ops/a.sh\n  test: test/a.test.ts\n",
    });
    const r = run(t, ["ops/a.sh"]);
    expect(r.status).toBe(1);
    expect(r.stderr).toContain("path does not exist: test/a.test.ts");
  });
  it("passes when enforcer and test exist", () => {
    const t = rulesText({
      2: "- id: A\n  n: 2\n  rule: x\n  status: enforced\n  enforcer: ops/a.sh, ops/b.sh\n  test: test/a.test.ts\n",
    });
    expect(run(t, ["ops/a.sh", "ops/b.sh", "test/a.test.ts"]).status).toBe(0);
  });
  it("fails an enforced row with no test and a partial row with no enforcer", () => {
    const noTest = run(
      rulesText({
        2: "- id: A\n  n: 2\n  rule: x\n  status: enforced\n  enforcer: ops/a.sh\n",
      }),
      ["ops/a.sh"],
    );
    expect(noTest.stderr).toContain("enforced needs a test");
    const noEnf = run(
      rulesText({ 2: "- id: A\n  n: 2\n  rule: x\n  status: partial\n" }),
    );
    expect(noEnf.stderr).toContain("partial needs an enforcer");
  });
  it("fails a stated-only row that names an enforcer (a claim without honesty)", () => {
    const r = run(
      rulesText({
        2: "- id: A\n  n: 2\n  rule: x\n  status: stated-only\n  enforcer: ops/a.sh\n",
      }),
      ["ops/a.sh"],
    );
    expect(r.status).toBe(1);
    expect(r.stderr).toContain("stated-only row must not name");
  });
  it("fails when a constitution rule has no row or an id repeats", () => {
    const rows = parseRules(rulesText()).slice(0, 33);
    expect(lintRules(rows, "/").problems.join("\n")).toContain(
      "constitution rule 34 has no row",
    );
    const dup = parseRules(
      rulesText({ 3: "- id: R2\n  n: 3\n  rule: x\n  status: stated-only\n" }),
    );
    expect(lintRules(dup, "/").problems.join("\n")).toContain("duplicate id");
  });
  it("rejects an unknown status and unsupported yaml", () => {
    expect(
      run(rulesText({ 2: "- id: A\n  n: 2\n  rule: x\n  status: done\n" }))
        .stderr,
    ).toContain("status must be");
    expect(run("- id: A\n  tags: [a]\n").status).toBe(1);
  });
  it("lists other-repo paths as unchecked unless a remote check is given", () => {
    const rows = parseRules(
      rulesText({
        2: "- id: A\n  n: 2\n  rule: x\n  status: partial\n  repo: ebda-store\n  enforcer: nowhere/in/this/repo.ts\n",
      }),
    );
    const r = lintRules(rows, "/nonexistent");
    expect(r.problems).toEqual([]);
    expect(r.unchecked).toBe(1);
    expect(r.uncheckedPaths).toEqual(["ebda-store:nowhere/in/this/repo.ts"]);
  });
  it("with a remote check, a missing other-repo path fails and a present one passes", () => {
    const rows = parseRules(
      rulesText({
        2: "- id: A\n  n: 2\n  rule: x\n  status: partial\n  repo: ebda-store\n  enforcer: a.ts, b.ts\n",
      }),
    );
    const r = lintRules(rows, "/", (_repo: string, p: string) => p === "a.ts");
    expect(r.problems.join("\n")).toContain(
      "path does not exist in ebda-store: b.ts",
    );
    expect(r.unchecked).toBe(0);
    expect(lintRules(rows, "/", () => null).unchecked).toBe(2);
  });
  it("the CLI prints an UNCHECKED line per external path", () => {
    const r = spawnSync(
      "node",
      [join(repo, "ops/rules-lint.mjs"), "--root", repo],
      { encoding: "utf8" },
    );
    expect(r.stdout).toContain(
      "UNCHECKED ebda-store:.github/workflows/cf-api-deploy.yml",
    );
  });
  it("D07-021 is partial while the Store does not run the guard", () => {
    const row = parseRules(readFileSync(join(repo, "rules.yaml"), "utf8")).find(
      (x: { id: string }) => x.id === "D07-021",
    );
    expect(row.status).toBe("partial");
  });
  it("rules.yaml has all 34 constitution numbers", () => {
    const rows = parseRules(readFileSync(join(repo, "rules.yaml"), "utf8"));
    expect(rows.map((r: { n: string }) => Number(r.n))).toEqual(
      Array.from({ length: 34 }, (_, i) => i + 1),
    );
  });
});
