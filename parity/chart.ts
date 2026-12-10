// the chart wrapper against web's player/chart.ts, from coo/ after `zig build wasm`: bun parity/chart.ts [--sample|--all]
// each line of the official charts of chart-codec, parsed by parseChart (times in seconds), as `tween` and
// `speedTrack` handles: `pose` and `floorAt` against linePose, lineFloor, its rotate and alpha at 2000 even times
// and every mark of the line, forwards then shuffled. bits compared (Object.is). chart.ts holds the segment that
// ends at t where the lua takes the next: at such a t the old code is asked one f64 step later
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { Glob } from "bun";
import { type Line, lineFloor, linePose, parseChart, segmentAt, valueAt } from "../../web/src/player/chart";
import { decodePhc } from "../../web/src/player/phc";
import { floorAt, freeChart, pose, speedTrack, tween } from "../ts/chart";

const OUT = "parity/out/chart";
const all = process.argv[2] === "--all";
const EVEN = 2000;

const f64 = new Float64Array(1);
const i64 = new BigInt64Array(f64.buffer);
// the f64 next to x, upwards
function next(x: number): number {
  if (x === 0) return Number.MIN_VALUE;
  f64[0] = x;
  i64[0] += x > 0 ? 1n : -1n;
  return f64[0]!;
}

let seed = 1;
function shuffled(list: number[]): number[] {
  const out = list.slice();
  for (let i = out.length - 1; i > 0; i--) {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    const j = (seed >> 8) % (i + 1);
    [out[i], out[j]] = [out[j]!, out[i]!];
  }
  return out;
}

type Ends = { s: number; e: number }[];
const ending = new WeakMap<Ends, Set<number>>();
function ends(list: Ends, t: number): boolean {
  let set = ending.get(list);
  if (!set) ending.set(list, (set = new Set(list.map(({ e }) => e))));
  return set.has(t);
}
// the segment chart.ts answers t with, one f64 step later when a segment ends at t
const at = <T extends { e: number }>(list: T[], t: number) => segmentAt(list, ends(list, t) ? next(t) : t);

// what differs for a line at t and the list it comes from, or nothing. on a boundary the old code's segment is
// valued at t itself
function compare(line: Line, handle: number, speed: number, t: number, out: Float64Array) {
  pose(handle, t, out);
  const move = at(line.move, t);
  const { x, y } = ends(line.move, t) ? { x: valueAt(move, t), y: 1 - valueAt(move, t, true) } : linePose(line, t);
  const want = [
    x,
    y,
    (-valueAt(at(line.rotate, t), t) * Math.PI) / 180,
    valueAt(at(line.alpha, t), t),
  ];
  const names = ["x", "y", "rotate", "alpha"];
  const lists = [line.move, line.move, line.rotate, line.alpha];
  for (let k = 0; k < 4; k++)
    if (!Object.is(want[k], out[k])) return { list: lists[k]!, text: `${names[k]}: chart.ts ${want[k]}, coo ${out[k]}` };
  const flight = at(line.speed, t);
  const floor = ends(line.speed, t) ? flight!.fp + (t - flight!.s) * flight!.v : lineFloor(line, t);
  const got = floorAt(speed, t);
  if (!Object.is(floor, got)) return { list: line.speed, text: `floor: chart.ts ${floor}, coo ${got}` };
}

// samples where the references disagree (parity/DISAGREEMENTS.md): before a zero-length segment chart.ts gives its
// end and the lua its start, and over ends out of order chart.ts's binary search finds another segment
const told = { zero: 0, unsorted: 0 };
function zero(list: Ends & { a: number; b: number }[], t: number): boolean {
  const old = at(list, t);
  return !!old && old.e <= old.s && t < old.s && old.a !== old.b;
}
const sorted = (list: Ends) => list.every(({ e }, i) => !i || list[i - 1]!.e <= e);

function check(data: Uint8Array): string | undefined {
  const chart = parseChart(decodePhc(data));
  let lo = Infinity;
  let hi = -Infinity;
  for (const line of chart.lines)
    for (const list of [line.move, line.rotate, line.alpha, line.speed])
      for (const { s, e } of list) {
        lo = Math.min(lo, s);
        hi = Math.max(hi, e);
      }
  if (lo > hi) lo = hi = 0;
  const pad = (hi - lo) / 100 + 1;
  const even = Array.from({ length: EVEN }, (_, i) => lo - pad + ((hi - lo + 2 * pad) * i) / (EVEN - 1));
  const out = new Float64Array(4);
  for (const [index, line] of chart.lines.entries()) {
    const handle = tween(
      Float64Array.from(line.move.flatMap(({ s, e, a, b, a2, b2 }) => [s, e, a, b, a2, b2])),
      Float64Array.from(line.rotate.flatMap(({ s, e, a, b }) => [s, e, a, b])),
      Float64Array.from(line.alpha.flatMap(({ s, e, a, b }) => [s, e, a, b])),
    );
    const speed = speedTrack(Float64Array.from(line.speed.flatMap(({ s, e, v, fp }) => [s, e, v, fp])));
    const marks = [line.move, line.rotate, line.alpha, line.speed].flatMap((list) =>
      list.flatMap(({ s, e }) => [s, e, next(s), next(e), (s + e) / 2]),
    );
    const times = [...even, ...marks].sort((a, b) => a - b);
    try {
      for (const [pass, order] of [times, shuffled(times)].entries())
        for (const t of order) {
          if (zero(line.move, t) || zero(line.rotate, t) || zero(line.alpha, t)) {
            told.zero++;
            continue;
          }
          const found = compare(line, handle, speed, t, out);
          if (found && !sorted(found.list)) told.unsorted++;
          else if (found) return `line ${index}, ${pass ? "shuffled" : "forwards"} at ${t}: ${found.text}`;
        }
    } finally {
      freeChart([handle, speed]);
    }
  }
}

const paths = [...new Glob("*/*.phc").scanSync({ cwd: "../chart-codec/encoded" })].sort();
// every 20th, 20 at least
const want = all ? paths.length : Math.min(paths.length, Math.max(20, Math.ceil(paths.length / 20)));
let same = 0;
let different = 0;
for (let i = 0; i < want; i++) {
  const path = paths[Math.floor((i * paths.length) / want)]!;
  const found = check(new Uint8Array(readFileSync(`../chart-codec/encoded/${path}`)));
  if (!found) same++;
  else {
    different++;
    mkdirSync(OUT, { recursive: true });
    writeFileSync(`${OUT}/${path.replaceAll("/", "_")}.txt`, `${found}\n`);
  }
}
console.log(`official: ${same} same, ${different} different, 0 skipped`);
console.log(
  `as the lua: ${told.zero} samples before a zero-length segment, ${told.unsorted} samples over ends out of order`,
);
process.exit(different ? 1 : 0);
