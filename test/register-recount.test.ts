import { spawnSync } from "node:child_process";
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
// @ts-expect-error plain .mjs loop script
import * as rr from "../loop/register-recount.mjs";
const { parseRows, computeCounts, compare, lintRows, summaryLine } = rr;

const script = resolve(import.meta.dirname, "../loop/register-recount.mjs");
const dirs: string[] = [];
afterEach(() => {
  while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true });
});

const TYPED = (n: Record<string, number>) =>
  `**Summary (recounted by script 2026-11-30, ${Object.values(n).reduce((a, b) => a + b, 0)} rows with a legend status; method: first word of the Status cell (column 3) of every row; FOUND = x):** ` +
  [
    "LIVE-VERIFIED",
    "MERGED-NOT-VERIFIED-LIVE",
    "PARTIAL",
    "OPEN-PR",
    "IN PR",
    "IN BUILD",
    "NOT BUILT",
    "BLOCKED-ON-AHMAD",
    "DEFERRED",
    "DECIDED-NOT-TO-BUILD",
    "FOUND",
  ]
    .map((k) => `${k} ${n[k] ?? 0}`)
    .join(" · ");

const TABLE = `
| Old | table | ✅ | ignored: before the legend |
**Status legend (this table):** LIVE-VERIFIED · ...
| Feature | Product | Status | Evidence | Next |
|---|---|---|---|---|
| a | Store | LIVE-VERIFIED | store#12 merged, verifier 2026-11-24 | none |
| b | Chat | **LIVE-VERIFIED (closed: fixed by wa#9)** | wa#9 | |
| c | Store | MERGED-NOT-VERIFIED-LIVE | merged 807ea84d7 | recheck |
| d | Store | OPEN-PR 1134 | head abc | |
| e | Store | IN PR #5 | x | |
| f | Store | NOT BUILT | none | |
| g | Store | WAITING-ON-AHMAD | not a legend key, not counted | |
`;
const GOOD = {
  "LIVE-VERIFIED": 2,
  "MERGED-NOT-VERIFIED-LIVE": 1,
  "OPEN-PR": 1,
  "IN PR": 1,
  "NOT BUILT": 1,
};

function cli(text: string, ...args: string[]) {
  const d = mkdtempSync(join(tmpdir(), "recount-"));
  dirs.push(d);
  const f = join(d, "register.md");
  writeFileSync(f, text);
  return spawnSync("node", [script, f, ...args], { encoding: "utf8" });
}

describe("register-recount", () => {
  it("counts the first word(s) of the Status cell from the legend line on, longest key first, ignoring non-keys and rows above the legend", () => {
    const { counts, total } = computeCounts(parseRows(TABLE));
    expect(total).toBe(6);
    expect(counts["LIVE-VERIFIED"]).toBe(2);
    expect(counts["OPEN-PR"]).toBe(1);
    expect(counts["IN PR"]).toBe(1);
    expect(summaryLine(counts)).toContain("MERGED-NOT-VERIFIED-LIVE 1");
  });
  it("matches when the typed line equals the count (exit 0)", () => {
    const r = cli(`${TYPED(GOOD)}\n${TABLE}`);
    expect(r.stderr).toBe("");
    expect(r.status).toBe(0);
    expect(r.stdout).toContain("typed summary matches the table");
  });
  it("fails and prints the right line when one typed count is off", () => {
    const r = cli(`${TYPED({ ...GOOD, "LIVE-VERIFIED": 3 })}\n${TABLE}`);
    expect(r.status).toBe(1);
    expect(r.stderr).toContain("LIVE-VERIFIED: typed 3 vs counted 2");
    expect(r.stdout).toContain("LIVE-VERIFIED 2 ·");
  });
  it("fails when the typed row total is off, when a key is absent, or when there is no typed line", () => {
    expect(
      compare(
        `${TYPED(GOOD).replace("6 rows", "7 rows")}\n${TABLE}`,
      ).diffs.join("\n"),
    ).toContain("row total: typed 7 vs counted 6");
    expect(
      compare(`${TYPED(GOOD).replace(" · PARTIAL 0", "")}\n${TABLE}`).diffs,
    ).toEqual([]); // an absent key counts as 0, the table has none
    expect(
      compare(
        `${TYPED(GOOD).replace("NOT BUILT 1", "NOT BUILT 0")}\n${TABLE}`,
      ).diffs.join("\n"),
    ).toContain("NOT BUILT: typed 0 vs counted 1");
    expect(cli(TABLE).status).toBe(1);
  });
  it("--print never fails; a missing file is exit 2", () => {
    expect(cli(TABLE, "--print").status).toBe(0);
    expect(
      spawnSync("node", [script, "/nonexistent/register.md"], {
        encoding: "utf8",
      }).status,
    ).toBe(2);
  });
  it("lint: a finished row with no PR number and no test/live-check is rejected", () => {
    const ok = lintRows(parseRows(TABLE));
    expect(ok).toEqual([]);
    const bare = `${TABLE}| h | Store | LIVE-VERIFIED | works fine | |\n| i | Store | MERGED-NOT-VERIFIED-LIVE | trust me | |\n| j | Store | DONE | shipped | |\n`;
    const bad = lintRows(parseRows(bare));
    expect(bad.map((r: { feature: string }) => r.feature)).toEqual([
      "h",
      "i",
      "j",
    ]);
    const r = cli(`${TYPED(GOOD)}\n${bare}`, "--lint");
    expect(r.status).toBe(1);
    expect(r.stderr).toContain("LIVE-VERIFIED row without a PR number");
  });
  it("lint accepts a PR number, a test file, a live check, or a commit sha, and ignores unfinished rows", () => {
    const t = `${TABLE}| k | S | LIVE-VERIFIED | covered by foo.test.ts | |\n| l | S | LIVE-VERIFIED | curl api.ebda.app/health = main tip | |\n| m | S | PARTIAL | nothing yet | |\n`;
    expect(lintRows(parseRows(t))).toEqual([]);
  });
});
