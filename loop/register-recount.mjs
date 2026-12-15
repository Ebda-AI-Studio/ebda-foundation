#!/usr/bin/env node
// loop/register-recount.mjs - the register's summary is computed, never typed (canon M01) and a finished row carries evidence (canon D01-004).
//   node loop/register-recount.mjs <register.md> [--print|--lint]        (or REGISTER_FILE=<path>)
// default  recount: parse the rows, compute the status summary, compare with the typed `**Summary (recounted by script ...):**` line; exit 1 on any difference
//          and print the corrected line. The register lives outside this repo and this script never edits it.
// --print  print the computed counts only, exit 0.
// --lint   a LIVE-VERIFIED / MERGED-NOT-VERIFIED-LIVE / DONE row must name a PR number or a test / live-check in its text; exit 1 listing offenders.
// Method (the rule the register states): every table row from the line starting `**Status legend (this table)` to the end of the file; the status is the
// FIRST WORD(S) of the Status cell (column 3), matched against the legend keys below (longest key first); rows whose status is not a key are not counted.
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";

export const KEYS = [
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
];
const LEGEND = "**Status legend (this table)";
const FINISHED = ["LIVE-VERIFIED", "MERGED-NOT-VERIFIED-LIVE", "DONE"];
const BY_LENGTH = [...KEYS, "DONE"].sort((a, b) => b.length - a.length);

export function parseRows(text) {
  const rows = [];
  let on = false;
  text.split("\n").forEach((l, i) => {
    if (l.startsWith(LEGEND)) {
      on = true;
      return;
    }
    if (!on || !l.startsWith("|")) return;
    const cells = l.split("|").map((x) => x.trim());
    if (cells.length < 5) return;
    const status = cells[3].replace(/^\*+/, "").trim();
    const key = BY_LENGTH.find((k) => status.startsWith(k));
    if (key)
      rows.push({
        line: i + 1,
        feature: cells[1],
        product: cells[2],
        status,
        key,
        text: cells.slice(3, -1).join(" | "),
      });
  });
  return rows;
}

export function computeCounts(rows) {
  const c = Object.fromEntries(KEYS.map((k) => [k, 0]));
  let total = 0;
  for (const r of rows)
    if (r.key in c) {
      c[r.key]++;
      total++;
    }
  return { counts: c, total };
}

export const summaryLine = (counts) =>
  KEYS.map((k) => `${k} ${counts[k]}`).join(" · ");

// The typed line: `**Summary (recounted by script ...):** KEY n · KEY n ...` -> { total, counts } (or null when absent / unparsable).
export function parseTypedSummary(text) {
  const line = text
    .split("\n")
    .find((l) => l.startsWith("**Summary (recounted by script"));
  if (!line) return null;
  // the header holds nested parentheses: the counts start after the first `):**`
  const at = line.indexOf("):**");
  const body = at < 0 ? "" : line.slice(at + 4).trim();
  const counts = {};
  for (const part of body.split(" · ")) {
    const p = part.trim().match(/^(.+?) (\d+)$/);
    if (p) counts[p[1]] = Number(p[2]);
  }
  const t = (line.match(/(\d+) rows with a legend status/) || [])[1];
  return Object.keys(counts).length
    ? { counts, total: t === undefined ? undefined : Number(t) }
    : null;
}

export function compare(text) {
  const computed = computeCounts(parseRows(text));
  const typed = parseTypedSummary(text);
  const diffs = [];
  if (!typed)
    return {
      computed,
      typed,
      diffs: ['no parsable "**Summary (recounted by script ...):**" line'],
    };
  for (const k of KEYS)
    if ((typed.counts[k] ?? 0) !== computed.counts[k])
      diffs.push(
        `${k}: typed ${typed.counts[k] ?? "absent"} vs counted ${computed.counts[k]}`,
      );
  for (const k of Object.keys(typed.counts))
    if (!KEYS.includes(k))
      diffs.push(`${k}: typed ${typed.counts[k]} but not a legend key`);
  if (typed.total !== undefined && typed.total !== computed.total)
    diffs.push(`row total: typed ${typed.total} vs counted ${computed.total}`);
  return { computed, typed, diffs };
}

const PR_REF = /(?:#\d{1,6}\b|\bPRs? ?\d+|\/pull\/\d+)/;
const CHECK_REF =
  /\.(?:test|spec)\.[a-z]+|\btests?\b|\blive[- ]check|\/health\b|\bcurl\b|\brid [0-9a-f]{6,}|\bverifier\b|\bbrowser QA\b|\bQA\b|\b[0-9a-f]{9,40}\b/i;

export function lintRows(rows) {
  const bad = [];
  for (const r of rows) {
    if (!FINISHED.includes(r.key)) continue;
    if (!PR_REF.test(r.text) && !CHECK_REF.test(r.text)) bad.push(r);
  }
  return bad;
}

if (
  process.argv[1] &&
  fileURLToPath(import.meta.url) === resolve(process.argv[1])
) {
  const args = process.argv.slice(2);
  const mode = args.find((a) => a.startsWith("--")) ?? "--recount";
  const file =
    args.find((a) => !a.startsWith("--")) ?? process.env.REGISTER_FILE;
  if (!file || !["--recount", "--print", "--lint"].includes(mode)) {
    console.error("usage: register-recount.mjs <register.md> [--print|--lint]");
    process.exit(2);
  }
  let text;
  try {
    text = readFileSync(file, "utf8");
  } catch (e) {
    console.error(`register-recount: cannot read ${file}: ${e.message}`);
    process.exit(2);
  }
  const rows = parseRows(text);
  if (mode === "--lint") {
    const bad = lintRows(rows);
    for (const r of bad)
      console.error(
        `FAIL line ${r.line}: ${r.status.split(/\s+/)[0]} row without a PR number or a test/live-check: ${r.feature.slice(0, 80)}`,
      );
    console.log(
      `register-lint: ${rows.length} rows, ${bad.length} finished row(s) without evidence`,
    );
    process.exit(bad.length ? 1 : 0);
  }
  const { computed, diffs } = compare(text);
  console.log(
    `${computed.total} rows with a legend status: ${summaryLine(computed.counts)}`,
  );
  if (mode === "--print") process.exit(0);
  if (diffs.length) {
    for (const d of diffs) console.error(`DIFF ${d}`);
    console.error(
      "register-recount: typed summary does not match the table; replace it with the line above",
    );
    process.exit(1);
  }
  console.log("register-recount: typed summary matches the table");
}
