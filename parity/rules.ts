// rules against web's modifiers.ts through coo.wasm (modChart of both on the chart coo's decodePhc gives: how the
// two decoders differ is phc's), from coo/ after `zig build wasm` and parity/rules.lua:
// bun parity/rules.ts [--sample|--all] (the same run: it takes seconds). validMods over the 512 subsets of the 9 bits
// and odd numbers with challenge 0 and 1, multiplierOf, windowsOf and rateOf of each subset, noteAlpha on a grid,
// and modChart of 20 charts with 5 seeds, mirrored and not. writes the ts rows of fixtures/rules/golden.json
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import * as old from "../../web/src/modifiers.ts";
import { decodePhc } from "../ts/phc";
import * as coo from "../ts/rules";

const OUT = "parity/out/rules/";
const GOLDEN = "fixtures/rules/golden.json";
const ALL = old.MODS.map(([bit]) => bit);
const SEEDS = [0, 1, 0xffffffff, 123456789, 2654435761];
const counts = new Map<string, [number, number]>();
let failed = false;

// nil when a and b are the same tree (numbers by Object.is), else where they first differ
function differ(a: unknown, b: unknown, path: string): string | undefined {
  if (typeof a === "number" && typeof b === "number")
    return Object.is(a, b) ? undefined : `${path}: ts ${a}, zig ${b}`;
  if (!a || !b || typeof a !== "object" || typeof b !== "object")
    return a === b ? undefined : `${path}: ts ${JSON.stringify(a)}, zig ${JSON.stringify(b)}`;
  const keys = new Set([...Object.keys(a), ...Object.keys(b)]);
  for (const key of keys) {
    const found = differ((a as Record<string, unknown>)[key], (b as Record<string, unknown>)[key], `${path}.${key}`);
    if (found) return found;
  }
}

function check(group: string, name: string, found: string | undefined) {
  const count = counts.get(group) ?? [0, 0];
  counts.set(group, count);
  if (!found) return void count[0]++;
  count[1]++;
  failed = true;
  mkdirSync(OUT, { recursive: true });
  writeFileSync(`${OUT}${group}.${name}.txt`, `${found}\n`);
}

const subsets = Array.from({ length: 512 }, (_, subset) =>
  ALL.reduce((mods, bit, k) => (subset & (1 << k) ? mods | bit : mods), 0),
);
const rows: unknown[] = [];

for (const mods of [...subsets, 1.5, -2, 2 ** 32 + 2, 2 ** 53, NaN, Infinity])
  for (const challenge of [0, 1, NaN]) {
    const want = old.validMods(mods, challenge);
    check("valid", `${mods}.${challenge}`, differ(want, coo.validMods(mods, challenge), `valid(${mods}, ${challenge})`));
  }

for (const [i, mods] of subsets.entries()) {
  const want = { multiplier: old.multiplierOf(mods), windows: old.windowsOf(mods), rate: old.rateOf(mods) };
  const got = { multiplier: coo.multiplierOf(mods), windows: coo.windowsOf(mods), rate: coo.rateOf(mods) };
  check("multiplier, windows, rate", `${mods}`, differ(want, got, `mods ${mods}`));
  if (i % 103 === 0) rows.push({ mods, challenge: i % 2, valid: old.validMods(mods, i % 2), ...want });
}

// totalOf of the integer scores the game gives and of numbers it never does
for (const mods of subsets)
  for (const score of [0, 1, 999999, 1000000, 654321, 1.9, -1, -1.5, 2 ** 53, 2 ** 64, NaN, Infinity, -Infinity, -0])
    check("totalOf", `${mods}.${score}`, differ(old.totalOf(score, mods), coo.totalOf(score, mods), `totalOf(${score}, ${mods})`));

const { HD, FL } = old.Mod;
for (const mods of [0, HD, FL, HD | FL])
  for (const combo of [0, 99, 100, 199, 200, 1000])
    for (let i = 0; i < 1000; i++) {
      const d = (i / 1000) * 2 - 0.5;
      check("noteAlpha", `${mods}.${combo}.${i}`, differ(old.noteAlpha(mods, d, combo), coo.noteAlpha(mods, d, combo), `noteAlpha(${mods}, ${d}, ${combo})`));
    }
for (const [mods, d, combo] of [[HD, 0.2, 0], [FL, 0.5, 0], [FL, 0.5, 150], [FL, 0.5, 250], [HD | FL, 0.4, 0]] as const)
  rows.push({ mods, d, combo, alpha: old.noteAlpha(mods, d, combo) });
for (const d of [NaN, -0, 0.15, Infinity, -Infinity])
  check("noteAlpha", `${d}`, differ(old.noteAlpha(HD | FL, d, 150), coo.noteAlpha(HD | FL, d, 150), `noteAlpha(HD | FL, ${d}, 150)`));

const songs = readdirSync("../chart-codec/encoded").sort();
const charts = [
  ...songs.filter((_, i) => i % 22 === 0).map((song) => `../chart-codec/encoded/${song}/IN.phc`),
  ...readdirSync("../web/data/fancharts").filter((name) => name.endsWith(".phc")).sort().map((name) => `../web/data/fancharts/${name}`),
];
for (const path of charts) {
  const data = new Uint8Array(readFileSync(path));
  // modChart copies what it moves: one decoded chart serves every seed
  const raw = decodePhc(data);
  for (const seed of SEEDS)
    for (const mirror of [false, true]) {
      const want = old.modChart(raw, old.Mod.RD, seed, mirror);
      check("modChart", `${path.split("/").slice(-2).join(".")}.${seed}.${mirror}`, differ(want, coo.modChart(data, old.Mod.RD, seed, mirror), "chart"));
    }
}

// the positions of the fixture's notes after modChart, as f32 bits since json loses -0
const tap = new Uint8Array(readFileSync("fixtures/rules/tap.phc"));
const word = new DataView(new ArrayBuffer(4));
for (const [i, seed] of SEEDS.entries()) {
  const mirror = i % 2 === 1;
  const mods = i === 4 ? 0 : old.Mod.RD;
  const chart = old.modChart(decodePhc(tap), mods, seed, mirror);
  const x = chart.judgeLineList.flatMap((line) =>
    [...line.notesAbove, ...line.notesBelow].map((note) => (word.setFloat32(0, note.positionX, true), word.getUint32(0, true))),
  );
  rows.push({ mods, seed, mirror, x });
}

for (const [group, [same, different]] of counts) console.log(`${group}: ${same} same, ${different} different, 0 skipped`);

let lua: unknown[] = [];
try {
  lua = JSON.parse(readFileSync(GOLDEN, "utf8")).lua;
} catch {}
const list = (items: unknown[]) => `[\n${items.map((row) => JSON.stringify(row)).join(",\n")}\n]`;
writeFileSync(GOLDEN, `{"lua":${list(lua)},\n"ts":${list(rows)}}\n`);
process.exit(failed ? 1 : 0);
