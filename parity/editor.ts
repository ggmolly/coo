// the gestures of web's edit.ts against the wrapper's (ts/editor.ts, unit E8), from coo/: bun parity/editor.ts
// [--sample|--all]. on altale's project and 20 imported official charts (parity/cache/projects/, written by
// editor-import.ts --golden --projects), seeded gestures run on both sides: the ops (new ids renamed in the order
// they show), what else they give, and the documents once the ops are applied must agree
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import type { Op, Project } from "../../web/src/editor/project";
import * as C from "../ts/editor";

// project.ts names its session's ids after Math.random when it loads, which static imports (hoisted) cannot follow.
// zzzz, not the 0000 the cached projects were imported with
Math.random = () => 0.999;
const W = await import("../../web/src/editor/project");
const E = await import("../../web/src/editor/edit");

const args = process.argv.slice(2);
const all = args.includes("--all");
const OUT = "parity/out/editor-ts";
const STEPS = all ? 3000 : 300;

const projects: [string, string][] = [["altale", readFileSync("fixtures/editor/altale.json", "utf8")]];
const CACHE = "parity/cache/projects";
if (existsSync(CACHE)) {
  const names = readdirSync(CACHE).sort();
  for (const name of all ? names : names.filter((_, i) => i % 5 === 0).slice(0, 20))
    projects.push([name, readFileSync(`${CACHE}/${name}/project.json`, "utf8")]);
}

// a seeded generator, the same for both sides
let seed = 20261211;
const rnd = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
const int = (a: number, b: number) => a + Math.floor(rnd() * (b - a + 1));
const pick = <T>(list: readonly T[]): T => list[Math.floor(rnd() * list.length)]!;
const real = () => int(-3000, 3000) / 1000;

// a side's new ids are named new0, new1… in the order they first show, for the whole run, so two id makers compare.
// of gives a side's own id of a name
function namer(start: Set<string>) {
  const names = new Map<string, string>();
  const of = new Map<string, string>();
  const walk = (v: unknown): unknown => {
    if (typeof v === "string" && !start.has(v) && /^[0-9a-z]{8}$/.test(v)) {
      if (!names.has(v)) {
        names.set(v, `new${names.size}`);
        of.set(names.get(v)!, v);
      }
      return names.get(v);
    }
    if (Array.isArray(v)) return v.map(walk);
    if (v && typeof v === "object") return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, walk(x)]));
    return v;
  };
  return { walk, names, of };
}

// where a and b first differ, numbers by bits
function differ(a: unknown, b: unknown, path = ""): string | undefined {
  if (typeof a !== typeof b || Array.isArray(a) !== Array.isArray(b)) return `${path}: ${typeof a} against ${typeof b}`;
  if (typeof a === "number") return Object.is(a, b) ? undefined : `${path}: ${a} against ${b}`;
  if (!a || typeof a !== "object") return a === b ? undefined : `${path}: ${a} against ${b}`;
  const x = a as Record<string, unknown>;
  const y = b as Record<string, unknown>;
  for (const k of new Set([...Object.keys(x), ...Object.keys(y)])) {
    const found = differ(x[k], y[k], `${path}.${k}`);
    if (found) return found;
  }
}

const ids = (doc: Project) => {
  const set = new Set<string>(["meta", "root"]);
  for (const b of doc.bpm) set.add(b.id);
  for (const l of doc.lines) {
    set.add(l.id);
    for (const c of W.CHILDREN) for (const o of l[c]) set.add(o.id);
  }
  return set;
};

// one gesture drawn on the old side's document: the call on each module, given the same arguments, t giving the
// module's own id of an old one
type Gesture = (m: typeof E, doc: Project, t: (id: string) => string) => { ops: Op[]; gives?: unknown };
function draw(doc: Project): [string, Gesture] {
  const children = doc.lines.flatMap((l) => W.CHILDREN.flatMap((c) => l[c].map((o) => o.id)));
  const events = doc.lines.flatMap((l) => W.TRACKS.flatMap((t) => l[t]));
  const sel = () => Array.from({ length: int(0, 6) }, () => (int(1, 12) === 1 || !children.length ? "nope" : pick(children)));
  const tick = () => (int(1, 3) === 1 && events.length ? pick(events).start : int(0, 64 * 32) * 315);
  const lineId = () => (int(1, 20) === 1 || !doc.lines.length ? "nope" : pick(doc.lines).id);
  const keep = (): "beat" | "time" => pick(["beat", "time"] as const);
  const bpmId = () => (int(1, 6) === 1 || !doc.bpm.length ? "nope" : pick(doc.bpm).id);
  const track = () => pick(W.TRACKS);
  switch (int(0, 21)) {
    case 0: {
      const [s, d, dx, to] = [sel(), int(-64, 64) * 315, real() / 3, int(1, 2) === 1 ? lineId() : undefined];
      return ["move", (m, p, t) => ({ ops: m.move(p, s.map(t), d, dx, to && t(to)) })];
    }
    case 1: {
      const [s, x] = [sel(), real()];
      return ["setX", (m, p, t) => ({ ops: m.setX(p, s.map(t), x) })];
    }
    case 2: {
      const [l, tr, a] = [lineId(), track(), tick()];
      const b = a + int(-8, 16) * 315;
      return ["makeEvent", (m, p, t) => ({ ops: m.makeEvent(p, t(l), tr, a, b) })];
    }
    case 3: {
      const [id, edge, at] = [sel()[0] ?? "nope", pick(["start", "end"] as const), tick()];
      return ["moveEdge", (m, p, t) => ({ ops: m.moveEdge(p, t(id), edge, at) })];
    }
    case 4: {
      const k = pick(["from", "to", "ease"] as const);
      const [s, v] = [sel(), k === "ease" ? int(1, 29) : real()];
      return ["setEvents", (m, p, t) => ({ ops: m.setEvents(p, s.map(t), k, v) })];
    }
    case 5: {
      if (!doc.lines.length) break;
      const [l, at] = [pick(doc.lines).id, tick()];
      const values: Partial<Record<(typeof W.TRACKS)[number], number>> = {};
      for (const k of W.TRACKS) if (int(1, 2) === 1) values[k] = int(1, 3) === 1 ? W.BLANK[k] : real();
      return ["setValueAt", (m, p, t) => ({ ops: m.setValueAt(p, t(l), at, values) })];
    }
    case 6: {
      const [s, step] = [sel(), int(0, 8) * 315];
      return ["clone", (m, p, t) => {
        const made = m.clone(p, s.map(t), step);
        return { ops: made.ops, gives: made.ids };
      }];
    }
    case 7: {
      if (!doc.lines.length) break;
      const l = pick(doc.lines).id;
      return ["selectAll", (m, p, t) => ({ ops: [], gives: m.selectAll(p, t(l)) })];
    }
    case 8: {
      const l = lineId();
      return ["removeLine", (m, _, t) => ({ ops: m.removeLine(t(l)) })];
    }
    case 9: {
      if (!doc.lines.length) break;
      const [l, i] = [pick(doc.lines).id, int(0, doc.lines.length)];
      return ["reorder", (m, p, t) => ({ ops: m.reorder(p, t(l), i) })];
    }
    case 10: {
      const [b, id] = [tick(), int(1, 2) === 1 ? bpmId() : undefined];
      return ["bpmFits", (m, p, t) => ({ ops: [], gives: m.bpmFits(p, b, id && t(id)) })];
    }
    case 11: {
      const [b, bpm, k] = [int(0, 200) * 2520, int(60, 240), keep()];
      return ["addBpm", (m, p) => ({ ops: m.addBpm(p, b, bpm, k) })];
    }
    case 12: {
      const [id, b, k] = [bpmId(), int(0, 200) * 2520, keep()];
      return ["moveBpm", (m, p, t) => ({ ops: m.moveBpm(p, t(id), b, k) })];
    }
    case 13: {
      const [id, bpm, k] = [bpmId(), int(60, 240), keep()];
      return ["setBpm", (m, p, t) => ({ ops: m.setBpm(p, t(id), bpm, k) })];
    }
    case 14: {
      if (doc.bpm.length < 2) break;
      const [id, k] = [bpmId(), keep()];
      return ["removeBpm", (m, p, t) => ({ ops: m.removeBpm(p, t(id), k) })];
    }
    case 15: {
      const o = int(1, 4) === 1 ? doc.offset : real();
      return ["setOffset", (m, p) => ({ ops: m.setOffset(p, o) })];
    }
    case 16: {
      const taps: number[] = [];
      let t = int(0, 1000);
      for (let k = int(0, 8); k > 0; k--) taps.push((t += int(200, 700)));
      return ["tapBpm", (m) => ({ ops: [], gives: m.tapBpm(taps) })];
    }
    case 17: {
      if (!doc.lines.length) break;
      const [l, tr, at] = [doc.lines.indexOf(pick(doc.lines)), track(), tick() + int(0, 4) * 105];
      return ["valueAt", (m, p) => ({ ops: [], gives: m.valueAt(p.lines[l]!, tr, at) })];
    }
    case 18: {
      if (!doc.lines.length) break;
      const [l, tr, at] = [doc.lines.indexOf(pick(doc.lines)), track(), tick()];
      return ["editableAt", (m, p) => ({ ops: [], gives: m.editableAt(p.lines[l]!, tr, at) })];
    }
    case 19: {
      const [s, at, l] = [sel(), tick(), lineId()];
      const broken = int(0, 4);
      return ["paste", (m, p, t) => {
        // the clip goes through the clipboard's text, broken sometimes
        let text = JSON.stringify(m.copy(p, s.map(t)));
        if (broken === 1) text = text.replace('"hold":', '"held":');
        if (broken === 2) text += " junk";
        const clip = m.readClip(text);
        if (!clip) return { ops: [], gives: "no clip" };
        const made = m.paste(p, clip, at, t(l));
        return { ops: made.ops, gives: made.ids };
      }];
    }
    case 20: {
      const [l, n] = [lineId(), { type: pick([1, 2, 3, 4] as const), beat: tick(), x: real(), above: int(1, 2) === 1 }];
      const hold = int(0, 8) * 315;
      if (!doc.lines.length || l === "nope") break;
      return ["placeNote", (m, p, t) => ({ ops: m.placeNote(p, t(l), { ...n, hold }) })];
    }
    default: {
      return ["addLine", (m, p) => {
        const made = m.addLine(p);
        return { ops: made.ops, gives: made.id };
      }];
    }
  }
  return ["addLine", (m, p) => ({ ops: m.addLine(p).ops })];
}

const counts = new Map<string, [number, number]>();
let failed = false;
mkdirSync(OUT, { recursive: true });
for (const [name, text] of projects) {
  let old: Project = JSON.parse(text);
  let doc: Project = C.apply(JSON.parse(text), []).doc;
  const [ours, theirs] = [namer(ids(old)), namer(ids(old))];
  for (let i = 0; i < STEPS; i++) {
    const [gesture, run] = draw(old);
    const result = (m: typeof E, p: Project, t: (id: string) => string) => {
      try {
        return run(m, p, t);
      } catch (e) {
        return { ops: [], gives: `raises ${e}` };
      }
    };
    const a = result(E, old, (id) => id);
    const b = result(C as unknown as typeof E, doc, (id) => theirs.of.get(ours.names.get(id) ?? "") ?? id);
    let found = differ(ours.walk(a), theirs.walk(b), "gesture");
    if (!found) {
      old = W.apply(old, a.ops).doc;
      doc = C.apply(doc, b.ops).doc;
      found = differ(ours.walk(old), theirs.walk(doc), "doc");
    }
    const count = counts.get(gesture) ?? [0, 0];
    count[found ? 1 : 0]++;
    counts.set(gesture, count);
    if (found) {
      // the two sides went apart: the next project
      failed = true;
      writeFileSync(`${OUT}/${name}.txt`, `step ${i} (${gesture}): ${found}\n`);
      break;
    }
  }
}
for (const [gesture, [same, different]] of [...counts].sort(([a], [b]) => a.localeCompare(b)))
  console.log(`${gesture}: ${same} same, ${different} different, 0 skipped`);
process.exit(failed ? 1 : 0);
