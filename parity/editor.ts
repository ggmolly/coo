// the gestures, apply and session of web's editor against the wrapper's (ts/editor.ts, unit E8), from coo/: bun
// parity/editor.ts [--sample|--all]. on altale's project and 20 imported official charts (parity/cache/projects/,
// written by editor-import.ts --golden --projects), seeded gestures run on both sides: the ops (new ids renamed in
// the order they show) and what else they give must agree, then the documents once apply took them. then the same
// gestures go through a session on each side (previews, commits, cancels, undos, redos, remote batches): documents,
// undo and redo, and what heard was told must agree. after each step, what the wrapper's mirror did not change
// keeps its identity. last, refused session calls and tempo lists of 1, 2 and 50 points
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import type { Ev, Note, Op, Project } from "../../web/src/editor/project";
import * as C from "../ts/editor";

// project.ts names its session's ids after Math.random when it loads, which static imports (hoisted) cannot follow.
// zzzz, not the 0000 the cached projects were imported with, and the wrapper's too: ids sort ties in lists
Math.random = () => 0.999;
crypto.getRandomValues = <T extends ArrayBufferView | null>(array: T): T => {
  if (array) new Uint8Array(array.buffer, array.byteOffset, array.byteLength).fill(35);
  return array;
};
const W = await import("../../web/src/editor/project");
const E = await import("../../web/src/editor/edit");
const S = await import("../../web/src/editor/session");
const T = await import("../../web/src/editor/time");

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
  const name = (v: string): string => {
    if (start.has(v) || !/^[0-9a-z]{8}$/.test(v)) return v;
    if (!names.has(v)) {
      names.set(v, `new${names.size}`);
      of.set(names.get(v)!, v);
    }
    return names.get(v)!;
  };
  return { name, names, of };
}

// the wrapper's objects already found equal to the old side's, which neither side changes: a step compares only
// what it touched
const verified = new WeakMap<object, unknown>();

// where a and b first differ, strings as each side names them, numbers by bits but 0 and -0 (DISAGREEMENTS.md:
// the wrapper's ops and mirrors cross as json, which has no -0). with names given, b's objects found equal are kept
function differ(a: unknown, b: unknown, x?: (id: string) => string, y?: (id: string) => string): string | undefined {
  if (typeof a !== typeof b || Array.isArray(a) !== Array.isArray(b)) return `: ${typeof a} against ${typeof b}`;
  if (typeof a === "number") return Object.is(a, b) || a === b ? undefined : `: ${a} against ${b}`;
  if (typeof a === "string") {
    const [p, q] = x && y ? [x(a), y(b as string)] : [a, b];
    return p === q ? undefined : `: ${p} against ${q}`;
  }
  if (!a || typeof a !== "object") return a === b ? undefined : `: ${a} against ${b}`;
  if (a === b || (x && verified.get(b as object) === a)) return undefined;
  const p = a as Record<string, unknown>;
  const q = b as Record<string, unknown>;
  for (const k in p) {
    const found = differ(p[k], q[k], x, y);
    if (found) return `.${k}${found}`;
  }
  for (const k in q) if (!(k in p)) return `.${k}: only in the wrapper's`;
  if (x) verified.set(b as object, a);
}

// the first list or object of next that holds what the one of its place in prev holds without being it: a branch a
// step left unchanged keeps its identity
function unshared(prev: Project, next: Project): string | undefined {
  const twin = (was: unknown, now: unknown, key: string) =>
    was !== undefined && was !== now && !differ(was, now) ? `${key} is a copy of what did not change` : undefined;
  const items = <T extends { id: string }>(was: T[], now: T[], key: string) => {
    if (was === now) return undefined;
    const found = twin(was, now, key);
    if (found) return found;
    const by = new Map(was.map((o) => [o.id, o]));
    for (const o of now) {
      const copy = twin(by.get(o.id), o, o.id);
      if (copy) return copy;
    }
  };
  let found = twin(prev.meta, next.meta, "meta") ?? items(prev.bpm, next.bpm, "bpm");
  if (found || prev.lines === next.lines) return found;
  found = twin(prev.lines, next.lines, "lines");
  const by = new Map(prev.lines.map((l) => [l.id, l]));
  for (const l of next.lines) {
    const was = by.get(l.id);
    if (!was || was === l) continue;
    found ??= twin(was, l, l.id);
    for (const c of W.CHILDREN) found ??= items<Note | Ev>(was[c], l[c], `${l.id}/${c}`);
  }
  return found;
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
      // sometimes 0 and -0, which js's Math.min and max order
      const zero = int(1, 10) === 1;
      const [l, tr, a] = [lineId(), track(), zero ? 0 : tick()];
      const b = zero ? -0 : a + int(-8, 16) * 315;
      return ["makeEvent", (m, p, t) => ({ ops: m.makeEvent(p, t(l), tr, a, b) })];
    }
    case 3: {
      const [id, edge, at] = [sel()[0] ?? "nope", pick(["start", "end"] as const), int(1, 10) === 1 ? -0 : tick()];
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
      const [s, step] = [sel(), int(1, 10) === 1 ? -0 : int(0, 8) * 315];
      return ["clone", (m, p, t) => {
        const made = m.clone(p, s.map(t), step);
        return { ops: made.ops, gives: made.ids };
      }];
    }
    case 7: {
      const l = lineId();
      return ["selectAll", (m, p, t) => ({ ops: [], gives: m.selectAll(p, t(l)) })];
    }
    case 8: {
      const l = lineId();
      return ["removeLine", (m, _, t) => ({ ops: m.removeLine(t(l)) })];
    }
    case 9: {
      if (!doc.lines.length) break;
      const [l, i] = [pick(doc.lines).id, pick([int(0, doc.lines.length), -1, int(0, doc.lines.length * 2) / 2])];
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
      // the last tap on the third gives Infinity
      if (taps.length >= 4 && int(1, 4) === 1) taps.push(taps[2]!);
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
        // the clip goes through the clipboard's text, broken sometimes, or is pasted as copy gave it
        const copied = m.copy(p, s.map(t));
        let text = JSON.stringify(copied);
        if (broken === 1) text = text.replace('"hold":', '"held":');
        if (broken === 2) text += " junk";
        const clip = broken === 3 ? copied : m.readClip(text);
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
const count = (name: string, found: string | undefined) => {
  const tally = counts.get(name) ?? [0, 0];
  tally[found ? 1 : 0]++;
  counts.set(name, tally);
};

type Namer = { name: (id: string) => string; names: Map<string, string>; of: Map<string, string> };
// a gesture drawn on the old document, run on both: their results and where they differ
function both(gesture: Gesture, old: Project, doc: Project, ours: Namer, theirs: Namer) {
  const result = (m: typeof E, p: Project, t: (id: string) => string) => {
    try {
      return gesture(m, p, t);
    } catch {
      return { ops: [], gives: "raises" };
    }
  };
  const a = result(E, old, (id) => id);
  const b = result(C as unknown as typeof E, doc, (id) => theirs.of.get(ours.names.get(id) ?? "") ?? id);
  const found = differ(a, b, ours.name, theirs.name);
  return { a, b, found: found && `gesture${found}` };
}

const ACTIONS = ["preview", "preview", "preview", "commit", "commitOps", "cancel", "undo", "redo", "remote"] as const;
type Sessions = C.Session | ReturnType<typeof S.session>;

// as a document holds it: importChart leaves events in the order it made them
const sorted = (text: string): Project => {
  const p: Project = JSON.parse(text);
  W.sortSet(p.bpm);
  W.sortSet(p.lines);
  for (const line of p.lines) for (const c of W.CHILDREN) W.sortSet(line[c]);
  return p;
};

for (const [name, text] of projects) {
  const start = () => sorted(text);
  const [ours, theirs] = [namer(ids(start())), namer(ids(start()))];
  let apart: string | undefined;
  const fail = (i: number, what: string, found: string | undefined) => {
    count(what, found);
    if (!found) return false;
    failed = true;
    apart = `step ${i} (${what}): ${found}`;
    writeFileSync(`${OUT}/${name}.txt`, `${apart}\n`);
    console.error(`${name}: ${apart}`);
    return true;
  };
  // a throw is a difference, named with the generator's seed before the step
  const guarded = (from: number, f: () => string | undefined) => {
    try {
      return f();
    } catch (error) {
      return `throws (seed ${from}): ${error instanceof Error ? (error.stack ?? error.message) : String(error)}`;
    }
  };
  // the wrapper frees a document once its project is collected, which finalizers do only between turns
  const breathe = async (i: number) => {
    if (i % 100 !== 99) return;
    Bun.gc(true);
    await Bun.sleep(0);
  };
  console.error(`${name}: gestures`);

  // gestures and apply
  let old = start();
  let doc: Project = C.apply(JSON.parse(text), []).doc;
  for (let i = 0; i < STEPS; i++) {
    const from = seed;
    let gesture = "draw";
    const found = guarded(from, () => {
      const [named, run] = draw(old);
      gesture = named;
      const { a, b, found: differs } = both(run, old, doc, ours, theirs);
      if (differs) return differs;
      old = W.apply(old, a.ops).doc;
      const next = C.apply(doc, b.ops).doc;
      const gap = differ(old, next, ours.name, theirs.name);
      const prev = doc;
      doc = next;
      return (gap && `doc${gap}`) ?? unshared(prev, next);
    });
    // the two sides went apart: the next project
    if (fail(i, gesture, found)) break;
    await breathe(i);
  }
  if (apart) continue;

  // a session on each side: gestures previewed, committed, cancelled, undone, redone, and heard from elsewhere
  console.error(`${name}: session`);
  const heard: [Op[][], Op[][]] = [[], []];
  const oldSession = S.session(start(), (ops) => heard[0].push(ops));
  const session = C.session(C.apply(JSON.parse(text), []).doc, (ops) => void heard[1].push(ops));
  for (let i = 0; i < STEPS; i++) {
    const from = seed;
    let action = "draw";
    const found = guarded(from, () => {
      const [, run] = draw(oldSession.state.doc);
      const picked = pick(ACTIONS);
      action = picked;
      const { a, b, found: differs } = both(run, oldSession.state.doc, session.state.doc, ours, theirs);
      if (differs) return differs;
      heard[0].length = heard[1].length = 0;
      const act = (s: Sessions, ops: Op[]) => {
        try {
          if (picked === "commitOps") s.commit(ops);
          else if (picked === "preview" || picked === "remote") s[picked](ops as C.Op[]);
          else s[picked]();
        } catch {
          return "raises";
        }
      };
      const prev = session.state.doc;
      const said = [act(oldSession, a.ops), act(session, b.ops)];
      const state = (s: Sessions) => ({ doc: s.state.doc, undo: s.state.canUndo, redo: s.state.canRedo });
      const gap = differ([said[0], state(oldSession), heard[0]], [said[1], state(session), heard[1]], ours.name, theirs.name);
      return (gap && `session${gap}`) ?? unshared(prev, session.state.doc);
    });
    if (fail(i, `session ${action}`, found)) break;
    await breathe(i);
  }
}

// a call refused (an unknown key) reports nothing: the ops a preview held stay, heard is told each step once
{
  const text = projects[0]![1];
  const heard: [Op[][], Op[][]] = [[], []];
  const old = S.session(sorted(text), (ops) => heard[0].push(ops));
  const ours = C.session(C.apply(JSON.parse(text), []).doc, (ops) => void heard[1].push(ops));
  const line = old.state.doc.lines[0]!.id;
  const placed = E.placeNote(old.state.doc, line, { type: 1, beat: 0, x: 0, above: true });
  const bad = [{ op: "set", id: "root", k: "nope", v: 1 }] as Op[];
  old.preview(placed);
  old.commit();
  ours.preview(placed as C.Op[]);
  const raises = (f: () => void) => {
    try {
      f();
    } catch {
      return true;
    }
  };
  const refused = [raises(() => ours.preview(bad as C.Op[]))];
  ours.commit();
  refused.push(raises(() => ours.commit(bad as C.Op[])));
  const found = differ([true, true, old.state.doc, heard[0]], [...refused, ours.state.doc, heard[1]]);
  count("session refused", found && `session${found}`);
  // refused once its preview was taken back (a line has no beat): the mirror is the document's again
  ours.preview(E.placeNote(ours.state.doc, line, { type: 2, beat: 315, x: 0, above: true }) as C.Op[]);
  const gone = E.placeNote(ours.state.doc, line, { type: 3, beat: 630, x: 0, above: true });
  refused.push(raises(() => ours.preview([...gone, { op: "set", id: line, k: "beat", v: 1 }] as C.Op[])));
  const baked = differ(C.bake(JSON.parse(JSON.stringify(ours.state.doc))), C.bake(ours.state.doc));
  count("session refused", refused[2] ? baked && `bake${baked}` : "a key its object lacks was taken");
  if (found || baked || !refused[2]) failed = true;
}

// tempo's marks of 1, 2 and 50 points
for (const n of [1, 2, 50]) {
  let beat = 0;
  const bpm = Array.from({ length: n }, (_, i) => ({ id: `b${i}`, beat: (beat += int(0, 16) * 2520), bpm: int(60, 240) }));
  const found = differ(T.tempo(bpm), C.tempo(bpm));
  count("tempo", found);
  if (found) failed = true;
}
for (const [gesture, [same, different]] of [...counts].sort(([a], [b]) => a.localeCompare(b)))
  console.log(`${gesture}: ${same} same, ${different} different, 0 skipped`);
process.exit(failed ? 1 : 0);
