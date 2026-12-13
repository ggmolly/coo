import { readChart } from "./phc";
import type { RawBlockArea, RawChart } from "./types";
import { bytes, call, floats, json, memory, reset, slot, string, text, wasm } from "./wasm";

// the chart editor: a Project handed out here mirrors a native document, rebuilt by path copying from each call's
// change log. one it does not know (from storage, made by hand) is loaded from its json, frozen by convention

/** ticks per beat: 2^5 * 3^2 * 5 * 7, one official tick (1/32 beat) is 315 */
export const TPB = 10080;

export type Id = string;
/**
 * 1 = tap, 2 = drag, 3 = hold, 4 = flick; `x` in line units, `speed` a multiplier. the rest is how Phira draws it,
 * absent for its default: never judged, alpha 0 to 1, size, seconds `visible` before its time, `yOffset` in RPE
 * pixels, `tint` and `hitTint` as 0xRRGGBB (-1 none), `reach` the share of its line's width it judges over, a hit
 * sound's file
 */
export type Note = {
  id: Id;
  type: 1 | 2 | 3 | 4;
  beat: number;
  hold: number;
  x: number;
  above: boolean;
  speed: number;
  fake?: boolean;
  alpha?: number;
  size?: number;
  visible?: number;
  yOffset?: number;
  tint?: number;
  hitTint?: number;
  reach?: number;
  sound?: Id;
};
/**
 * `ease` is the RPE easing number (ease.ts), 0 a bezier of (x1, y1) and (x2, y2), cropped to `left` to `right`. a
 * text event's values are strings. layers add up on the first five tracks
 */
export type Ev = {
  id: Id;
  start: number;
  end: number;
  from: number;
  to: number;
  ease: number;
  layer?: number;
  left?: number;
  right?: number;
  x1?: number;
  y1?: number;
  x2?: number;
  y2?: number;
};
export const TRACKS = [
  "x",
  "y",
  "rotate",
  "alpha",
  "speed",
  "scaleX",
  "scaleY",
  "color",
  "text",
  "incline",
  "paint",
  "gif",
] as const;
export type Track = (typeof TRACKS)[number];
/** the tracks with layers, how many */
export const LAYERED = TRACKS.slice(0, 5) as Track[];
export const LAYERS = 5;
/** a track's value when it has no event (color 0xRRGGBB, text "") */
export const BLANK: Record<Track, number | string> = {
  x: 0.5,
  y: 0.5,
  rotate: 0,
  alpha: 1,
  speed: 1,
  scaleX: 1,
  scaleY: 1,
  color: 0xffffff,
  text: "",
  incline: 0,
  paint: -1,
  gif: 0,
};
/**
 * a line's own fields, absent for their default: the line it moves with (turning with it when `turns`), a texture
 * file, a UI element it stands for (pause, combo...), whether it hides the notes under it (`covers`, true), a name,
 * the controls of Phira
 */
export type Head = {
  id: Id;
  z: number;
  parent?: Id;
  turns?: boolean;
  texture?: Id;
  ui?: Id;
  covers?: boolean;
  name?: Id;
  controls?: Id;
};
export type Line = Head & { notes: Note[] } & Record<Track, Ev[]>;
export type Child = "notes" | Track;
export const CHILDREN: Child[] = ["notes", ...TRACKS];
export type Bpm = { id: Id; beat: number; bpm: number };
/** a shader (a preset's name or a file) over the screen, or only under the UI when not `global` */
export type Effect = { id: Id; start: number; end: number; shader: Id; global?: boolean };
/** a video file from a beat, `scale` 0 crops to the screen, 1 fits inside it, 2 stretches */
export type Video = { id: Id; beat: number; file: Id; scale?: number };
/** a value of an effect's uniform or of a video (alpha, dim) going from `from` to `to`: a number or a vec */
export type Var = {
  id: Id;
  of: Id;
  name: string;
  start: number;
  end: number;
  from: number | number[];
  to: number | number[];
  ease?: number;
  left?: number;
  right?: number;
};
/** a file of the project, its id its name */
export type File = { id: Id; hash: string; size: number; mime: string };
/** how the chart is shown: the picture's dim, the aspect ratio forced or not, Phira's compatibility switches */
export type Stage = { dim: number; aspect: number; forceAspect: boolean; uiFix: boolean; legacy: boolean; rpe: number };
export const STAGE: Stage = { dim: 0.6, aspect: 16 / 9, forceAspect: false, uiFix: false, legacy: false, rpe: 170 };
export const ROOTS = ["bpm", "lines", "effects", "videos", "vars", "files"] as const;
export type Root = (typeof ROOTS)[number];
export type Meta = {
  title: string;
  composer: string;
  charter: string;
  illustrator: string;
  level: "EZ" | "HD" | "IN" | "AT" | "SP";
  difficulty: number;
  bar: number;
  audio?: { hash: string; size: number; type: string };
  cover?: string;
};
export const LEVELS: Meta["level"][] = ["EZ", "HD", "IN", "AT", "SP"];
export const META: Meta = {
  title: "",
  composer: "",
  charter: "",
  illustrator: "",
  level: "IN",
  difficulty: 0,
  bar: 4,
};
/** a mirror holds every list and the stage's keys, a project.json may lack those of version 2 */
export type Project = Stage & {
  v: 1 | 2;
  id: Id;
  meta: Meta;
  offset: number;
  bpm: Bpm[];
  lines: Line[];
  effects: Effect[];
  videos: Video[];
  vars: Var[];
  files: File[];
  blocks?: RawBlockArea[];
};

type List = Root | Child;
type Obj = Head | Bpm | Note | Ev | Effect | Video | Var | File;
export type Op =
  | { op: "put"; list: List; in?: Id; v: Obj }
  | { op: "del"; id: Id }
  | { op: "set"; id: Id; k: string; v: unknown };

// what crosses into the wasm: json keeping -0, refusing what it cannot hold (NaN and the infinities)
const exact = (value: unknown): string => json(value, "finite") ?? "null";

// documents --------------------------------------------------------------------------------------------------------

/**
 * a native document, its bake cache and the one `root` it matches (older roots load again). `alone`: changed in
 * place, `raw`: root is a caller's project rather than a mirror, `keep`: what owns the document
 */
type Ref = { doc: number; cache: number; root?: Project; handle?: number; alone?: boolean; raw?: boolean; keep?: object };

const refs = new WeakMap<Project, Ref>();
const opened = new FinalizationRegistry<number>((handle) => wasm.coo_editor_open_free!(handle));

/** the document and cache pointers a handle making export left in slot 0, or its refusal */
function partsOf(handle: number): [number, number] {
  if (!handle) throw new Error(string(0));
  const parts = slot(0);
  const read = new DataView(parts.buffer, parts.byteOffset, 8);
  return [read.getUint32(0, true), read.getUint32(4, true)];
}

/** a document handle js holds from here, freed once nothing names its Ref */
function own(handle: number, raw = false): Ref {
  const [doc, cache] = partsOf(handle);
  const ref: Ref = { doc, cache, handle, alone: !raw, raw };
  opened.register(ref, handle, ref);
  return ref;
}

function bind(ref: Ref, root: Project): Project {
  ref.root = root;
  refs.set(root, ref);
  return root;
}

function known(doc: Project): Ref | undefined {
  const ref = refs.get(doc);
  return ref?.root === doc ? ref : undefined;
}

// the documents loaded for projects the wrapper did not make, the last 4: a drag's first root loads once. one pushed
// out is freed at once, its project loading again when used
const loaded: Ref[] = [];

/** the document of a mirror, or of a project loaded from its json. call `reset` first */
function docOf(doc: Project): Ref {
  const ref = known(doc);
  if (ref) return ref;
  const load = own(wasm.coo_editor_open!(...text(exact(doc))), true);
  bind(load, doc);
  if (loaded.push(load) > 4) {
    const out = loaded.shift()!;
    refs.delete(out.root!);
    opened.unregister(out);
    wasm.coo_editor_open_free!(out.handle!);
  }
  return load;
}

type Put = Extract<Op, { op: "put" }>;
type Change =
  | ["i", List, number, number, Id, Put | null]
  | ["r", List, number, number]
  | ["s", List, number, number, Put | null]
  | ["m", Meta]
  | ["o", number]
  | ["b", RawBlockArea[] | null]
  | ["g", keyof Stage, number | boolean];

const blankLine = (head: Head): Line => {
  const line = { ...head } as Line;
  for (const c of CHILDREN) line[c] = [] as never;
  return line;
};

// whether two objects hold the same values, one level down
function same(a: object, b: object): boolean {
  const x = a as Record<string, unknown>;
  const y = b as Record<string, unknown>;
  const keys = Object.keys(x);
  return keys.length === Object.keys(y).length && keys.every((k) => k in y && Object.is(x[k], y[k]));
}

/**
 * the mirror after a native call: its change log replayed on a copy of `doc` sharing every branch the log does not
 * touch. a list or object copied but left with the same contents is given back as it was
 */
function replay(doc: Project, log: string): Project {
  const changes = JSON.parse(log) as Change[];
  if (!changes.length) return doc;
  const root: Project = { ...doc };
  // copies made by this replay, each with what it copied
  const was = new Map<object, object | undefined>();
  const fresh = <T extends object>(o: T, from?: T): T => (was.set(o, from), o);
  const owned = <T extends object>(o: T): T =>
    was.has(o) ? o : fresh((Array.isArray(o) ? o.slice() : { ...o }) as T, o);
  const lines = () => (root.lines = owned(root.lines));
  const line = (i: number) => {
    const all = lines();
    return (all[i] = owned(all[i]!));
  };
  const list = (name: List, at: number): Obj[] => {
    if (name === "lines") return lines();
    if ((ROOTS as readonly string[]).includes(name)) {
      const r = name as Exclude<Root, "lines">;
      return (root[r] = owned(root[r]) as never);
    }
    const l = line(at);
    return (l[name as Child] = owned(l[name as Child] as Obj[]) as never);
  };
  // the objects taken out so far: a moved line keeps its notes and events, an unchanged object itself
  const gone = new Map<Id, Obj | Line>();
  const item = (put: Put | null, old: Obj | Line | undefined, id: Id): Obj | Line => {
    if (put?.list === "lines") {
      const line = blankLine(put.v as Head);
      if (!old) return fresh(line);
      for (const c of CHILDREN) line[c] = (old as Line)[c] as never;
      return same(line, old) ? old : fresh(line);
    }
    if (!put) return old ?? fresh(blankLine({ id, z: 0 }));
    return old && same(old, put.v) ? old : (put.v as Obj);
  };
  for (const change of changes) {
    switch (change[0]) {
      case "r": {
        const [removed] = list(change[1], change[2]).splice(change[3], 1);
        gone.set(removed!.id, removed!);
        break;
      }
      case "i":
        list(change[1], change[2]).splice(change[3], 0, item(change[5], gone.get(change[4]), change[4]));
        break;
      case "s": {
        const l = list(change[1], change[2]);
        l[change[3]] = item(change[4], l[change[3]], l[change[3]]!.id);
        break;
      }
      case "m":
        root.meta = change[1];
        break;
      case "o":
        root.offset = change[1];
        break;
      case "b":
        if (change[1]) root.blocks = change[1];
        else delete root.blocks;
        break;
      case "g":
        Object.assign(root, { [change[1]]: change[2] });
        break;
    }
  }
  // copies holding what they copied are the originals again: lists, then lines, then the root's own
  const back = <T extends object>(o: T): T => {
    const from = was.get(o) as T | undefined;
    return from && same(o, from) ? from : o;
  };
  if (was.has(root.lines)) {
    const all = root.lines;
    all.forEach((l, i) => {
      if (!was.has(l)) return;
      for (const c of CHILDREN) Object.assign(l, { [c]: back(l[c]) });
      all[i] = back(l);
    });
    root.lines = back(all);
  }
  for (const r of ROOTS) if (r !== "lines" && was.has(root[r])) root[r] = back(root[r]) as never;
  if (root.meta !== doc.meta && same(root.meta, doc.meta) && sameAudio(root.meta, doc.meta)) root.meta = doc.meta;
  return same(root, doc) ? doc : root;
}

const sameAudio = (a: Meta, b: Meta) =>
  a.audio === b.audio || (!!a.audio && !!b.audio && same(a.audio, b.audio));

/** padded so ids of one session sort in the order they were made */
export const newId = (): Id => answer(undefined, "newId");

const rank = (o: Obj) => ("z" in o ? o.z : "beat" in o ? o.beat : "start" in o ? o.start : 0);
/** sorts a list in its derived order: lines by z, bpm, notes and videos by beat, events by start, then id */
export const sortSet = <T extends Obj>(items: T[]): T[] =>
  items.sort((a, b) => rank(a) - rank(b) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));

export const head = (line: Head): Head => {
  const o: Record<string, unknown> = { ...line };
  for (const k of CHILDREN) delete o[k];
  return o as Head;
};

/** applies ops in order, copying only what they touch; `inv` applied to the result gives `doc` back */
export function apply(doc: Project, ops: Op[]): { doc: Project; inv: Op[] } {
  reset();
  const ref = known(doc);
  // a document js holds alone changes in place, its older root loading again when used
  if (ref?.alone) {
    const failed = wasm.coo_editor_apply!(ref.doc, ref.cache, ...text(exact(ops)));
    // 2: out of memory past the change, the document matches doc no more, which loads again when used
    if (failed === 2) refs.delete(doc);
    if (failed) throw new Error(string(0));
    const inv = JSON.parse(string(0)) as Op[];
    return { doc: bind(ref, replay(doc, string(1))), inv };
  }
  // a session's document or a project loaded: a copy, which a session's mirror shares its branches with
  const copy = own(ref ? wasm.coo_editor_copy!(ref.doc) : wasm.coo_editor_open!(...text(exact(doc))));
  if (wasm.coo_editor_apply!(copy.doc, copy.cache, ...text(exact(ops)))) throw new Error(string(0));
  const inv = JSON.parse(string(0)) as Op[];
  if (ref && !ref.raw) return { doc: bind(copy, replay(doc, string(1))), inv };
  call("coo_editor_mirror", copy.doc);
  return { doc: bind(copy, JSON.parse(string(0)) as Project), inv };
}

// time

/** where a BPM starts, in ticks and seconds */
export type Mark = { tick: number; sec: number; bpm: number };

/** the rounding used everywhere, as Lua can write it */
export const round = (x: number): number => wasm.coo_editor_round!(x);

/** the marks of a sorted BPM list, the first one starting at tick 0 whatever its beat */
export function tempo(bpm: Bpm[]): Mark[] {
  reset();
  call("coo_editor_tempo", numbers(bpm.flatMap((b) => [b.beat, b.bpm])), bpm.length);
  const marks = floatsOf(0);
  return bpm.map((_, i) => ({ tick: marks[i * 3]!, sec: marks[i * 3 + 1]!, bpm: marks[i * 3 + 2]! }));
}

export function secOf(marks: Mark[], tick: number): number {
  return wasm.coo_editor_sec!(kept(marks, 2), tick);
}

export function tickOf(marks: Mark[], sec: number): number {
  return wasm.coo_editor_tick!(kept(marks, 2), sec);
}

/** the nearest tick on a 1/divisor beat grid */
export function snap(tick: number, divisor: number): number {
  return wasm.coo_editor_snap!(tick, divisor);
}

/** the coarsest beat division tick sits on, 0 if none */
export const gridOf = (tick: number): number => wasm.coo_editor_grid!(tick);

/** numbers as an input of f64 */
function numbers(values: number[]): number {
  const at = floats(values.length);
  new Float64Array(memory.buffer, at, values.length).set(values);
  return at;
}

/** slot i as f64, copied */
function floatsOf(i: number): Float64Array {
  const data = slot(i);
  return new Float64Array(data.slice().buffer);
}

// the lists of mirrors the readings of a line or of marks take, each handed to the wasm once and freed with it
const lists = new WeakMap<object, number>();
const unkept = new FinalizationRegistry<number>((handle) => wasm.coo_editor_keep_free!(handle));
const FIELDS = [
  ["start", "end", "from", "to", "ease", "layer", "left", "right", "x1", "y1", "x2", "y2"],
  ["beat", "hold", "x"],
  ["tick", "sec", "bpm"],
] as const;
// the fields an object leaves out when they hold their default
const DEFAULT: Record<string, number> = { layer: 0, left: 0, right: 1, x1: 0, y1: 0, x2: 1, y2: 1 };

/** kind 0: events, 1: notes, 2: marks */
function kept(list: Ev[] | Note[] | Mark[], kind: 0 | 1 | 2): number {
  let handle = lists.get(list);
  if (handle === undefined) {
    reset();
    const values = (list as Record<string, number>[]).flatMap((o) => FIELDS[kind].map((k) => o[k] ?? DEFAULT[k]!));
    handle = wasm.coo_editor_keep!(kind, numbers(values), list.length);
    if (!handle) throw new Error("out of memory");
    lists.set(list, handle);
    unkept.register(list, handle);
  }
  return handle;
}

function trackIndex(track: Track): number {
  const i = TRACKS.indexOf(track);
  if (i < 0) throw new Error("malformed");
  return i;
}

// gestures

/** a hold lasts at least one official tick (1/32 beat), a new one half a beat */
export const HOLD_MIN = TPB / 32;
export const HOLD = TPB / 2;
/** the beat divisions of the grid, the x grids in line units, the easings charts use most in that order */
export const DIVISORS = [1, 2, 3, 4, 6, 8, 12, 16, 24, 32];
export const X_GRIDS = [1, 0.5, 0.25, 1.8, 0.9, 0.45];
export const QUICK_EASES = [1, 4, 6, 2, 5, 9, 3, 7];

/** a note or event with the id of its line */
export type Item = { list: Child; line: Id; v: Note | Ev };
export type Clip = { origin: number; items: Item[] };

/** coo_editor_call: slots 0 and 1 as json texts, read before anything else runs */
function calls(doc: Project | undefined, name: string, ...args: unknown[]): [string, string] {
  reset();
  const d = doc ? docOf(doc).doc : 0;
  call("coo_editor_call", d, ...text(name), ...text(exact(args)));
  return [string(0), string(1)];
}

function answer<T>(doc: Project | undefined, name: string, ...args: unknown[]): T {
  return JSON.parse(calls(doc, name, ...args)[0]) as T;
}

const gesture = (doc: Project, name: string, ...args: unknown[]): Op[] => answer(doc, name, ...args);

function made(doc: Project, name: string, ...args: unknown[]): Made {
  const [ops, ids] = calls(doc, name, ...args);
  return { ops: JSON.parse(ops) as Op[], ids: JSON.parse(ids) as Id[] };
}

/** the clip in pasted text, none when the text is anything else */
export function readClip(doc: Project, text: string): Clip | undefined {
  const clip = answer<Clip | null>(doc, "readClip", text);
  // the ids are new ones once placed
  return clip ? { ...clip, items: clip.items.map((i) => ({ ...i, v: { ...i.v, id: "" } })) } : undefined;
}
/** what a gesture made: the ops and the ids of the new objects, to select them */
export type Made = { ops: Op[]; ids: Id[] };
export type Keep = "beat" | "time";

const isNote = (v: Note | Ev): v is Note => "beat" in v;
export const startOf = (v: Note | Ev): number => (isNote(v) ? v.beat : v.start);
export const endOf = (v: Note | Ev): number => (isNote(v) ? v.beat + v.hold : v.end);

/** notes on one tick and side are on one spot when their x are about the same */
export const spot = (n: Note): string => `${n.beat}/${n.above}`;
export const sameSpot = (a: Note, b: Note): boolean =>
  a.beat === b.beat && a.above === b.above && Math.abs(a.x - b.x) < 1e-3;

/** the value of a track of a line at a tick, its layers added, as bake makes it (before the first event, its `from`) */
export function valueAt(line: Line, track: Track, tick: number): number {
  return wasm.coo_editor_value!(kept(line[track], 0), trackIndex(track), tick);
}

/** one layer's value */
export function layerAt(line: Line, track: Track, layer: number, tick: number): number {
  return wasm.coo_editor_layer!(kept(line[track], 0), trackIndex(track), layer, tick);
}

/** a text track's value at a tick: the event's `from` where one is, else the last one's `to` */
export function textAt(line: Line, tick: number): string {
  let said: unknown = BLANK.text;
  for (const e of line.text) {
    if (e.start > tick) break;
    said = tick < e.end ? e.from : e.to;
  }
  return said as string;
}

/** the event of a layer of a track covering a tick, the latest starting when several do */
export function eventAt(line: Line, track: Track, layer: number, tick: number): Ev | undefined {
  const i = wasm.coo_editor_event_at!(kept(line[track], 0), trackIndex(track), layer, tick);
  return i ? line[track][i - 1] : undefined;
}

/** the note nearest (tick, x) within dt ticks and dx across, a hold over its length */
export function pick(line: Line, tick: number, x: number, dt: number, dx: number): Note | undefined {
  const i = wasm.coo_editor_pick!(kept(line.notes, 1), tick, x, dt, dx);
  return i ? line.notes[i - 1] : undefined;
}

/** the nearest x on a grid of `grid` line units */
export const snapX = (x: number, grid: number): number => wasm.coo_editor_snap_x!(x, grid);
/** the next tick on a 1/divisor beat grid in a direction (1 or -1) */
export const step = (tick: number, divisor: number, dir: number): number => wasm.coo_editor_step!(tick, divisor, dir);

/** a note of speed 1; one already on its spot is deleted, a hold lasts `hold` (at least HOLD_MIN) */
export function placeNote(
  doc: Project,
  lineId: Id,
  at: Pick<Note, "type" | "beat" | "x" | "above"> & { hold?: number; id?: Id },
): Op[] {
  return gesture(doc, "placeNote", lineId, at);
}

export const setHold = (doc: Project, id: Id, hold: number): Op[] => gesture(doc, "setHold", id, hold);

/**
 * moves the selection in time, what starts at or after tick 0 never before it (official charts start events before);
 * notes also across (`dx`) and to another line
 */
export function move(doc: Project, ids: Iterable<Id>, dTick: number, dx = 0, to?: Id): Op[] {
  return gesture(doc, "move", [...ids], dTick, dx, to);
}

export const flipSide = (doc: Project, ids: Iterable<Id>): Op[] => gesture(doc, "flipSide", [...ids]);
export const mirror = (doc: Project, ids: Iterable<Id>): Op[] => gesture(doc, "mirror", [...ids]);
/** one field of every object of the selection that has it, those refusing the value left out */
export const setFields = (doc: Project, ids: Iterable<Id>, k: string, v: unknown): Op[] =>
  gesture(doc, "setFields", [...ids], k, v);
/** the selection's times on a 1/divisor beat grid */
export const quantize = (doc: Project, ids: Iterable<Id>, divisor: number): Op[] =>
  gesture(doc, "quantize", [...ids], divisor);
/** a copy of each note mirrored across the line's middle, at its own beat */
export const twin = (doc: Project, ids: Iterable<Id>): Made => made(doc, "twin", [...ids]);
/** notes of a type every 1/divisor beat between two notes, x following an easing */
export const fill = (doc: Project, a: Id, b: Id, divisor: number, type: Note["type"], ease: number): Made =>
  made(doc, "fill", a, b, divisor, type, ease);
/** a hold needs a length, the others none (it would still move their bake) */
export const setType = (doc: Project, ids: Iterable<Id>, type: Note["type"]): Op[] =>
  gesture(doc, "setType", [...ids], type);

/** a flat linear event of a layer holding its value at its start */
export const makeEvent = (
  doc: Project,
  lineId: Id,
  track: Track,
  layer: number,
  start: number,
  end: number,
  id?: Id,
): Op[] => gesture(doc, "makeEvent", lineId, track, layer, start, end, id);

/** one edge of an event, stopping at the other */
export const moveEdge = (doc: Project, id: Id, edge: "start" | "end", tick: number): Op[] =>
  gesture(doc, "moveEdge", id, edge, tick);

/** a layer's value can be set at a tick unless the tick is inside one of its events */
export const editableAt = (line: Line, track: Track, layer: number, tick: number): boolean =>
  wasm.coo_editor_editable!(kept(line[track], 0), trackIndex(track), layer, tick) === 1;

/**
 * a line dragged on the stage at the playhead, a value per track of a layer: events ending or starting there follow,
 * else a jump
 */
export function setValueAt(
  doc: Project,
  lineId: Id,
  tick: number,
  layer: number,
  values: Partial<Record<Track, number>>,
): Op[] {
  return gesture(doc, "setValueAt", lineId, tick, layer, TRACKS.map((t) => values[t]));
}

export const remove = (doc: Project, ids: Iterable<Id>): Op[] => gesture(doc, "remove", [...ids]);

export function copy(doc: Project, ids: Iterable<Id>): Clip {
  const [clip, made] = calls(doc, "copy", [...ids]);
  const { origin, items } = JSON.parse(clip) as Clip;
  const of = JSON.parse(made) as Id[];
  // json has no Infinity, the origin of nothing
  return { origin: origin ?? Infinity, items: items.map((i, k) => ({ ...i, v: { ...i.v, id: of[k]! } })) };
}

/** pastes at a tick: a clip from one line goes to `lineId`, else each object to its own line */
export function paste(doc: Project, clip: Clip, tick: number, lineId: Id): Made {
  // an empty clip's origin is Infinity, which json cannot hold: it pastes nothing
  if (!clip.items.length) return { ops: [], ids: [] };
  return made(doc, "paste", exact(clip), tick, lineId);
}

/** copies the selection to start `step` ticks after its last tick, on its own lines */
export function clone(doc: Project, ids: Iterable<Id>, step: number): Made {
  return made(doc, "clone", [...ids], step);
}

export const selectAll = (doc: Project, lineId: Id): Id[] => answer(doc, "selectAll", lineId);
export const selectType = (doc: Project, lineId: Id, type: Note["type"]): Id[] =>
  answer(doc, "selectType", lineId, type);
/** the events of a line's tracks touching ticks t0 to t1 */
export const eventsIn = (doc: Project, lineId: Id, t0: number, t1: number): Id[] =>
  answer(doc, "eventsIn", lineId, t0, t1);

/** the notes touching a box, its ranges in order */
export const notesIn = (line: Line, t0: number, t1: number, x0: number, x1: number): Id[] => {
  const handle = kept(line.notes, 1);
  reset();
  call("coo_editor_notes_in", handle, t0, t1, x0, x1);
  const found = slot(0);
  const indices = new DataView(found.buffer, found.byteOffset, found.byteLength);
  return Array.from({ length: found.byteLength / 4 }, (_, i) => line.notes[indices.getUint32(i * 4, true)]!.id);
};

function one(doc: Project, name: string, ...args: unknown[]): { ops: Op[]; id: Id } {
  const [ops, id] = calls(doc, name, ...args);
  return { ops: JSON.parse(ops) as Op[], id: JSON.parse(id) as Id };
}

/** a line after the last; one `like` another starts where that one is at `tick`, with its parent and looks */
export const addLine = (doc: Project, like?: Id, tick = 0) => one(doc, "addLine", like, tick);
/** a line and what it holds, the lines following it following its parent */
export const removeLine = (doc: Project, id: Id): Op[] => gesture(doc, "removeLine", id);
export const addEffect = (doc: Project, start: number, end: number, shader: string) =>
  one(doc, "addEffect", start, end, shader);
export const addVideo = (doc: Project, beat: number, file: Id) => one(doc, "addVideo", beat, file);
/** a uniform of an effect (or a video's alpha, dim) going from `from` to `to` over its time */
export const setVar = (doc: Project, of: Id, name: string, from: number[], to: number[], ease: number): Op[] =>
  gesture(doc, "setVar", of, name, from, to, ease);
export const clearVar = (doc: Project, of: Id, name: string): Op[] => gesture(doc, "clearVar", of, name);
/** a file of the project, put again when its content changes */
export const putFile = (doc: Project, name: string, hash: string, size: number, mime: string): Op[] =>
  gesture(doc, "putFile", name, hash, size, mime);
export const setStage = <K extends keyof Stage>(doc: Project, k: K, v: Stage[K]): Op[] =>
  gesture(doc, "setStage", k, v);

/** the presets of the shaders */
export const shaders = (): string[] => answer(undefined, "shaders");
export type Uniform = { name: string; default: number[]; min?: number; max?: number };
/** a preset's uniforms, or those a shader file's text declares */
export const uniforms = (shader: string): Uniform[] => answer(undefined, "uniforms", shader);

/** moves a line to `index` among the others, with a z between its new neighbours */
export function reorder(doc: Project, id: Id, index: number): Op[] {
  return gesture(doc, "reorder", id, index);
}

/** a tempo point fits at a beat strictly between its neighbours, the first point staying at the start */
export function bpmFits(doc: Project, beat: number, id?: Id): boolean {
  return answer(doc, "bpmFits", beat, id);
}

/** a BPM change; `keep` says what stays put: the notes' beats, or their time in seconds */
export function addBpm(doc: Project, beat: number, bpm: number, keep: Keep, id?: Id): Op[] {
  return gesture(doc, "addBpm", beat, bpm, keep, id);
}

export const moveBpm = (doc: Project, id: Id, beat: number, keep: Keep): Op[] =>
  gesture(doc, "moveBpm", id, beat, keep);

export const setBpm = (doc: Project, id: Id, bpm: number, keep: Keep): Op[] =>
  gesture(doc, "setBpm", id, bpm, keep);

export const removeBpm = (doc: Project, id: Id, keep: Keep): Op[] => gesture(doc, "removeBpm", id, keep);

export const setOffset = (doc: Project, offset: number): Op[] => gesture(doc, "setOffset", offset);

/** the BPM of taps (ms) once there are four: the first two are ignored, the rest averaged */
export const tapBpm = (taps: number[]): number | undefined => {
  reset();
  const bpm = wasm.coo_editor_tap!(numbers(taps), taps.length);
  return Number.isNaN(bpm) ? undefined : bpm;
};

// session

export type State = {
  doc: Project;
  selection: ReadonlySet<Id>;
  /** the line being edited */
  line?: Id;
  canUndo: boolean;
  canRedo: boolean;
};

export type Session = {
  readonly state: State;
  /** for useSyncExternalStore, with `state` as the snapshot */
  subscribe(watcher: () => void): () => boolean;
  preview(ops: Op[]): void;
  cancel(): void;
  /** ends the gesture as one step, of `ops` when given instead of the last preview */
  commit(ops?: Op[]): void;
  undo(): void;
  redo(): void;
  remote(ops: Op[]): void;
  select(ids: Iterable<Id>, line?: Id): void;
};

const sessions = new FinalizationRegistry<number>((handle) => wasm.coo_editor_session_free!(handle));
// what coo_editor_session_call does
const CALLS = { preview: 0, cancel: 1, commit: 2, commitOps: 3, undo: 4, redo: 5, remote: 6, select: 7 };

// a gesture's previews each replace the last, then commit as one undo step told to `heard`. ops from elsewhere come
// in through `remote`, outside the history. the line edited passes to its neighbour when it goes, as session.lua
export function session(start: Project, heard: (ops: Op[]) => void): Session {
  reset();
  const from = docOf(start);
  const handle = wasm.coo_editor_session_new!(from.doc);
  const [doc, cache] = partsOf(handle);
  if (from.raw) {
    call("coo_editor_mirror", doc);
    start = JSON.parse(string(0)) as Project;
  }
  let state: State = {
    doc: start,
    selection: new Set(),
    line: start.lines[0]?.id,
    canUndo: false,
    canRedo: false,
  };
  const watchers = new Set<() => void>();

  const run = (what: number, input?: string) => {
    reset();
    const bits = wasm.coo_editor_session_call!(handle, what, ...(input === undefined ? [0, 0] : text(input)));
    const failed = bits & 1 ? string(0) : undefined;
    if (failed !== undefined && !(bits & 32)) throw new Error(failed);
    const told = bits & 8 ? (JSON.parse(string(2)) as Op[]) : undefined;
    const line = bits & 16 ? (JSON.parse(string(3)) as Id) : undefined;
    let next = state.doc;
    if (failed === undefined) next = replay(state.doc, string(1));
    else {
      // refused once changed, or out of memory: the mirror is read again from the document
      call("coo_editor_mirror", doc);
      next = JSON.parse(string(0)) as Project;
    }
    if (next !== state.doc) bind(ref, next);
    state = { ...state, doc: next, line, canUndo: (bits & 2) > 0, canRedo: (bits & 4) > 0 };
    for (const watcher of watchers) watcher();
    if (told) heard(told);
    if (failed !== undefined) throw new Error(failed);
  };

  const self: Session = {
    get state() {
      return state;
    },
    subscribe(watcher) {
      watchers.add(watcher);
      return () => watchers.delete(watcher);
    },
    preview: (ops) => run(CALLS.preview, exact(ops)),
    cancel: () => run(CALLS.cancel),
    commit: (ops) => (ops ? run(CALLS.commitOps, exact(ops)) : run(CALLS.commit)),
    undo: () => run(CALLS.undo),
    redo: () => run(CALLS.redo),
    remote: (ops) => run(CALLS.remote, exact(ops)),
    select(ids, line) {
      state = { ...state, selection: new Set(ids) };
      run(CALLS.select, line === undefined ? undefined : exact(line));
    },
  };
  // the session lives as long as a mirror of its document or itself
  const ref: Ref = { doc, cache, keep: self };
  bind(ref, start);
  sessions.register(self, handle);
  return self;
}

// bake, verify, import

/** the BPM lasting longest between tick 0 and the last note's end */
export function baseBpm(project: Project): number {
  return answer(project, "baseBpm");
}

// a tick in official time, the nearest 1/32 beat at `base` BPM. all lines use `base` because the game
// bursts a held note every half beat of its line, so a faster BPM would shower holds with bursts
export function officialClock(bpm: Bpm[], base: number): (tick: number) => number {
  const marks = tempo(bpm);
  return (tick) => wasm.coo_editor_clock!(kept(marks, 2), base, tick);
}

/** the project in the official chart format (version 3) */
export function bake(project: Project): RawChart {
  reset();
  const ref = docOf(project);
  call("coo_editor_bake", ref.doc, ref.cache, 0);
  const chart = readChart();
  // the block areas as the project holds them
  delete chart.blockAreaList;
  if (project.blocks) chart.blockAreaList = project.blocks;
  return chart;
}

export const exportPhc = (doc: Project): Uint8Array => {
  reset();
  const ref = docOf(doc);
  call("coo_editor_bake", ref.doc, ref.cache, 1);
  return slot(0).slice();
};

type Kind =
  | "shortHold"
  | "duplicate"
  | "pastEnd"
  | "beforeStart"
  | "offGrid"
  | "drifts"
  | "overlap"
  | "backwards"
  | "badBpm"
  | "sameBeatBpm"
  | "tooManyLines"
  | "missingFile"
  | "unknownShader"
  | "parentLoop"
  | "noTitle"
  | "noComposer"
  | "noCharter"
  | "noAudio"
  | "noCover";
/** the objects at fault, one issue per kind and line; the UI seeks to `tick` and selects `ids` */
export type Issue = { kind: Kind; line?: Id; ids: Id[]; tick?: number };

export function verify(doc: Project, songSeconds?: number): Issue[] {
  return answer(doc, "verify", songSeconds);
}

/** how hard the project plays on the scale of the game's constants (0 to 20), as difficultyOf rates a .phc */
export const difficulty = (doc: Project): number => answer(doc, "difficulty");

/** the project as a .pez holds it, its song and picture named so */
export function exportPez(doc: Project, song: string, picture: string): { chart: string; info: string; extra?: string } {
  reset();
  call("coo_editor_pez", docOf(doc).doc, ...text(song), ...text(picture));
  const extra = string(2);
  return { chart: string(0), info: string(1), extra: extra || undefined };
}

/** a project of a .pez's chart.json, its info.yml's keys and its extra.json */
export function openPez(chart: string, info: object, extra?: string): Project {
  reset();
  const ref = own(wasm.coo_editor_open_pez!(...text(chart), ...text(exact(info)), ...(extra ? text(extra) : [0, 0])));
  return bind(ref, JSON.parse(string(1)) as Project);
}

/** the full mirror of a project.json, every list and the stage in it */
export function mirrorOf(doc: Project): Project {
  reset();
  const ref = docOf(doc);
  if (!ref.raw) return doc;
  call("coo_editor_mirror", ref.doc);
  const full = JSON.parse(string(0)) as Project;
  const copy = own(wasm.coo_editor_copy!(ref.doc));
  return bind(copy, full);
}

/** a project from a .phc or an official chart's json, at the BPM of its line with the most notes */
export function importChart(source: Uint8Array, meta: Partial<Meta> = {}): Project {
  reset();
  const shell = exact({ id: "", meta: { ...META, ...meta }, offset: 0, bpm: [], lines: [] });
  const ref = own(wasm.coo_editor_import!(...bytes(source), ...text(shell)));
  return bind(ref, JSON.parse(string(1)) as Project);
}

// link

export type Side = "game" | "window";

// `id` is "" for none, `ahead` counts the transactions the server didn't ack yet
export interface Have {
  id: string;
  name: string;
  edited: number;
  count: number;
  n: number;
  dirty: boolean;
  ahead: number;
  /** the version of the project's format the side speaks (VERSION), absent for the first */
  v?: number;
}

/** the version of the project's format both ends must speak to pair */
export const VERSION = 2;

// the song is at `at` seconds when the game's clock says `time` ms
export interface Transport {
  v: number;
  playing: boolean;
  at: number;
  time: number;
  rate: number;
  sound: Side;
  test: boolean;
}

// seconds a playing follower may drift before it seeks, or the sound's owner before it corrects
export const JUMP = 0.25;
export const DRIFT = 0.02;
/** ms between two looks at the clocks */
export const TICK = 250;
// the least ms between two playback states said, so a drag stays far under the relay's message limit
export const SAY_EVERY = 100;

// both ends compute the same outcome from the two `have`
export type Outcome =
  | { do: "live" }
  | { do: "open"; by: Side }
  | { do: "ask"; what: "project" | "version" }
  | { do: "snap"; from: Side }
  | { do: "update"; side: Side };

export function outcome(game: Have, window: Have): Outcome {
  return answer(undefined, "outcome", game, window);
}

// ops that build the whole project from an empty one
export function snapshot(doc: Project): Op[] {
  return answer(doc, "snapshot");
}

// parts of at most 12000 bytes of json, a longer op alone: each message must be valid alone
export function cut(ops: Op[]): Op[][] {
  reset();
  call("coo_editor_cut", ...text(exact(ops)));
  const counts = slot(0);
  const read = new DataView(counts.buffer, counts.byteOffset, counts.byteLength);
  const parts: Op[][] = [];
  for (let i = 0, from = 0; i < counts.byteLength; i += 4) {
    const to = from + read.getUint32(i, true);
    parts.push(ops.slice(from, to));
    from = to;
  }
  return parts;
}

/** where the song should be when the game's clock says `now` ms */
export function transportTarget(transport: Transport, now: number): number {
  const { playing, at, time, rate } = transport;
  return wasm.coo_editor_target!(+playing, at, time, rate, now);
}

/** whether a clock at `clock` seconds is too far from it: more than JUMP while playing, 0.001 paused */
export function transportOff(transport: Transport, clock: number, now: number): boolean {
  const { playing, at, time, rate } = transport;
  return wasm.coo_editor_off!(+playing, at, time, rate, clock, now) === 1;
}
