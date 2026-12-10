import { readChart } from "./phc";
import type { RawBlockArea, RawChart } from "./types";
import { bytes, call, reset, slot, string, text, view, wasm } from "./wasm";

// the chart editor's document, its gestures as ops, its session, its bake and the pure parts of its link.
// a Project handed out here is a mirror of a native document: frozen by convention, rebuilt by path copying from
// the change log of each call. a Project it does not know (read from storage, made by hand) is loaded for the call

/** ticks per beat: 2^5 * 3^2 * 5 * 7, one official tick (1/32 beat) is 315 */
export const TPB = 10080;

export type Id = string;
/** 1 = tap, 2 = drag, 3 = hold, 4 = flick; `x` in line units, `speed` a multiplier */
export type Note = {
  id: Id;
  type: 1 | 2 | 3 | 4;
  beat: number;
  hold: number;
  x: number;
  above: boolean;
  speed: number;
};
/** `ease` is the RPE easing number (ease.ts) */
export type Ev = { id: Id; start: number; end: number; from: number; to: number; ease: number };
export const TRACKS = ["x", "y", "rotate", "alpha", "speed"] as const;
export type Track = (typeof TRACKS)[number];
/** a track's value when it has no event */
export const BLANK: Record<Track, number> = { x: 0.5, y: 0.5, rotate: 0, alpha: 1, speed: 1 };
export type Line = { id: Id; z: number; notes: Note[] } & Record<Track, Ev[]>;
export type Child = "notes" | Track;
export const CHILDREN: Child[] = ["notes", ...TRACKS];
export type Bpm = { id: Id; beat: number; bpm: number };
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
export type Project = {
  v: 1;
  id: Id;
  meta: Meta;
  offset: number;
  bpm: Bpm[];
  lines: Line[];
  blocks?: RawBlockArea[];
};

type List = "lines" | "bpm" | Child;
/** a line in `put` carries only its own fields, its notes and events are put one by one */
export type Head = Omit<Line, Child>;
export type Op =
  | { op: "put"; list: List; in?: Id; v: Head | Bpm | Note | Ev }
  | { op: "del"; id: Id }
  | { op: "set"; id: Id; k: string; v: unknown };

// JSON.stringify keeping what it loses and base.json reads: -0 and the infinities. NaN stays null
function exact(value: unknown): string | undefined {
  if (typeof value === "number")
    return Object.is(value, -0)
      ? "-0.0"
      : Number.isFinite(value)
        ? String(value)
        : Number.isNaN(value)
          ? "null"
          : value > 0
            ? "1e999"
            : "-1e999";
  if (Array.isArray(value)) return `[${value.map((item) => exact(item) ?? "null").join(",")}]`;
  if (!value || typeof value !== "object") return JSON.stringify(value);
  const fields = Object.entries(value).flatMap(([key, item]) => {
    const written = exact(item);
    return written === undefined ? [] : [`${JSON.stringify(key)}:${written}`];
  });
  return `{${fields.join(",")}}`;
}

// documents --------------------------------------------------------------------------------------------------------

/**
 * a native document and its bake cache. `root` is the one mirror it matches: older roots load again when used.
 * `alone`: js holds the document alone and changes it in place. `keep` holds what owns it
 */
type Ref = { doc: number; cache: number; root: Project; alone?: boolean; keep?: object };

const refs = new WeakMap<Project, Ref>();
const opened = new FinalizationRegistry<number>((handle) => wasm.coo_editor_open_free!(handle));

/** the document and cache pointers a handle making export left in slot 0, or its refusal */
function partsOf(handle: number): [number, number] {
  if (!handle) throw new Error(string(0));
  const parts = slot(0);
  const read = new DataView(parts.buffer, parts.byteOffset, 8);
  return [read.getUint32(0, true), read.getUint32(4, true)];
}

/** a document handle js holds from here, freed once no mirror names it */
function own(handle: number, root: Project): Ref {
  const [doc, cache] = partsOf(handle);
  const ref = { doc, cache, root, alone: true };
  refs.set(root, ref);
  opened.register(ref, handle);
  return ref;
}

function known(doc: Project): Ref | undefined {
  const ref = refs.get(doc);
  return ref?.root === doc ? ref : undefined;
}

/** f given the document of a mirror, or of a project loaded for the call. call `reset` first */
function withDoc<T>(doc: Project, f: (ref: Ref) => T): T {
  const ref = known(doc);
  if (ref) return f(ref);
  const handle = wasm.coo_editor_open!(...text(exact(doc)!));
  const [d, cache] = partsOf(handle);
  try {
    return f({ doc: d, cache, root: doc });
  } finally {
    wasm.coo_editor_open_free!(handle);
  }
}

type Put = Extract<Op, { op: "put" }>;
type Change =
  | ["i", List, number, number, Id, Put | null]
  | ["r", List, number, number]
  | ["s", List, number, number, Put | null]
  | ["m", Meta]
  | ["o", number]
  | ["b", RawBlockArea[] | null];
type Obj = Line | Bpm | Note | Ev;

const blankLine = (head: Head): Line =>
  ({ ...head, notes: [], x: [], y: [], rotate: [], alpha: [], speed: [] }) as Line;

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
    if (name === "bpm") return (root.bpm = owned(root.bpm));
    if (name === "lines") return lines();
    const l = line(at);
    return (l[name] = owned(l[name] as Obj[]) as never);
  };
  // the objects taken out so far: a moved line keeps its notes and events, an unchanged object itself
  const gone = new Map<Id, Obj>();
  const item = (put: Put | null, old: Obj | undefined, id: Id): Obj => {
    if (put?.list === "lines") {
      const head = put.v as Head;
      if (!old) return fresh(blankLine(head));
      return (old as Line).z === head.z ? old : fresh({ ...(old as Line), z: head.z });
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
  if (was.has(root.bpm)) root.bpm = back(root.bpm);
  if (root.meta !== doc.meta && same(root.meta, doc.meta) && sameAudio(root.meta, doc.meta)) root.meta = doc.meta;
  return same(root, doc) ? doc : root;
}

const sameAudio = (a: Meta, b: Meta) =>
  a.audio === b.audio || (!!a.audio && !!b.audio && same(a.audio, b.audio));

/** padded so ids of one session sort in the order they were made */
export const newId = (): Id => answer(undefined, "newId");

const rank = (o: Obj) => ("z" in o ? o.z : "beat" in o ? o.beat : o.start);
/** sorts a list in its derived order: lines by z, bpm and notes by beat, events by start, then id */
export const sortSet = <T extends Line | Bpm | Note | Ev>(items: T[]): T[] =>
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
    call("coo_editor_apply", ref.doc, ref.cache, ...text(exact(ops)!));
    const inv = JSON.parse(string(0)) as Op[];
    ref.root = replay(doc, string(1));
    refs.set(ref.root, ref);
    return { doc: ref.root, inv };
  }
  // a session's document or a project loaded: a copy, which a session's mirror shares its branches with
  const copy = own(ref ? wasm.coo_editor_copy!(ref.doc) : wasm.coo_editor_open!(...text(exact(doc)!)), doc);
  call("coo_editor_apply", copy.doc, copy.cache, ...text(exact(ops)!));
  const inv = JSON.parse(string(0)) as Op[];
  if (ref) copy.root = replay(doc, string(1));
  else {
    call("coo_editor_mirror", copy.doc);
    copy.root = JSON.parse(string(0)) as Project;
  }
  refs.set(copy.root, copy);
  return { doc: copy.root, inv };
}

// time

/** where a BPM starts, in ticks and seconds */
export type Mark = { tick: number; sec: number; bpm: number };

/** the rounding used everywhere, as Lua can write it */
export const round = (x: number): number => wasm.coo_editor_round!(x);

/** the marks of a sorted BPM list, the first one starting at tick 0 whatever its beat */
export function tempo(bpm: Bpm[]): Mark[] {
  reset();
  call("coo_editor_tempo", ...floats(bpm.flatMap((b) => [b.beat, b.bpm])), bpm.length);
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
function floats(values: number[]): [number, number] {
  return bytes(new Uint8Array(new Float64Array(values).buffer));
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
  ["start", "end", "from", "to", "ease"],
  ["beat", "hold", "x"],
  ["tick", "sec", "bpm"],
] as const;

/** kind 0: events, 1: notes, 2: marks */
function kept(list: Ev[] | Note[] | Mark[], kind: 0 | 1 | 2): number {
  let handle = lists.get(list);
  if (handle === undefined) {
    reset();
    const values = (list as Record<string, number>[]).flatMap((o) => FIELDS[kind].map((k) => o[k]!));
    handle = wasm.coo_editor_keep!(kind, floats(values)[0], list.length);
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

/** a hold lasts at least one official tick (1/32 beat), a new one a quarter beat */
export const HOLD_MIN = TPB / 32;

/** a note or event with the id of its line */
export type Item = { list: Child; line: Id; v: Note | Ev };
export type Clip = { origin: number; items: Item[] };

/** coo_editor_call: slots 0 and 1 as json texts, read before anything else runs */
function calls(doc: Project | undefined, name: string, ...args: unknown[]): [string, string] {
  reset();
  const run = (d: number): [string, string] => {
    call("coo_editor_call", d, ...text(name), ...text(exact(args)!));
    return [string(0), string(1)];
  };
  return doc ? withDoc(doc, (ref) => run(ref.doc)) : run(0);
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
export function readClip(text: string): Clip | undefined {
  const clip = answer<Clip | null>(undefined, "readClip", text);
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

/** the value of a track of a line at a tick, as bake makes it (before the first event, its `from`) */
export function valueAt(line: Line, track: Track, tick: number): number {
  return wasm.coo_editor_value!(kept(line[track], 0), trackIndex(track), tick);
}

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
export const setX = (doc: Project, ids: Iterable<Id>, x: number): Op[] => gesture(doc, "setX", [...ids], x);
export const setSpeed = (doc: Project, ids: Iterable<Id>, speed: number): Op[] =>
  gesture(doc, "setSpeed", [...ids], speed);
/** a hold needs a length, the others none (it would still move their bake) */
export const setType = (doc: Project, ids: Iterable<Id>, type: Note["type"]): Op[] =>
  gesture(doc, "setType", [...ids], type);

/** a flat linear event holding the track's value at its start */
export const makeEvent = (
  doc: Project,
  lineId: Id,
  track: Track,
  start: number,
  end: number,
  id?: Id,
): Op[] => gesture(doc, "makeEvent", lineId, track, start, end, id);

/** one edge of an event, stopping at the other */
export const moveEdge = (doc: Project, id: Id, edge: "start" | "end", tick: number): Op[] =>
  gesture(doc, "moveEdge", id, edge, tick);

export const setEvents = (
  doc: Project,
  ids: Iterable<Id>,
  k: "from" | "to" | "ease",
  v: number,
): Op[] => gesture(doc, "setEvents", [...ids], k, v);

/** a track's value can be set at a tick unless the tick is inside an event */
export const editableAt = (line: Line, track: Track, tick: number): boolean =>
  wasm.coo_editor_editable!(kept(line[track], 0), trackIndex(track), tick) === 1;

/** a line dragged on the stage at the playhead, a value per track: events ending or starting there follow, else a jump */
export function setValueAt(
  doc: Project,
  lineId: Id,
  tick: number,
  values: Partial<Record<Track, number>>,
): Op[] {
  return gesture(doc, "setValueAt", lineId, tick, TRACKS.map((t) => values[t]));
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
  return made(doc, "paste", exact(clip), tick, lineId);
}

/** copies the selection to start `step` ticks after its last tick, on its own lines */
export function clone(doc: Project, ids: Iterable<Id>, step: number): Made {
  return made(doc, "clone", [...ids], step);
}

export const selectAll = (doc: Project, lineId: Id): Id[] => answer(doc, "selectAll", lineId);

/** the notes touching a box, its ranges in order */
export const notesIn = (line: Line, t0: number, t1: number, x0: number, x1: number): Id[] => {
  const handle = kept(line.notes, 1);
  reset();
  call("coo_editor_notes_in", handle, t0, t1, x0, x1);
  const found = slot(0);
  const indices = new DataView(found.buffer, found.byteOffset, found.byteLength);
  return Array.from({ length: found.byteLength / 4 }, (_, i) => line.notes[indices.getUint32(i * 4, true)]!.id);
};

export function addLine(doc: Project): { ops: Op[]; id: Id } {
  const [ops, id] = calls(doc, "addLine");
  return { ops: JSON.parse(ops) as Op[], id: JSON.parse(id) as Id };
}

export const removeLine = (id: Id): Op[] => [{ op: "del", id }];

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
export const tapBpm = (taps: number[]): number | undefined =>
  answer<number | null>(undefined, "tapBpm", taps) ?? undefined;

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

// a gesture's previews each replace the last, then commit as one undo step. each committed step is
// told to `heard`, and ops from elsewhere come in through `remote`, outside the history. the line edited passes to
// its neighbour when it goes, as session.lua
export function session(start: Project, heard: (ops: Op[]) => void): Session {
  reset();
  const handle = withDoc(start, (ref) => wasm.coo_editor_session_new!(ref.doc));
  const [doc, cache] = partsOf(handle);
  if (!known(start)) {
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
    const next = replay(state.doc, string(1));
    if (next !== state.doc) {
      ref.root = next;
      refs.set(next, ref);
    }
    const told = bits & 8 ? (JSON.parse(string(2)) as Op[]) : undefined;
    const failed = bits & 1 ? string(0) : undefined;
    state = {
      ...state,
      doc: next,
      line: bits & 16 ? string(3) : undefined,
      canUndo: (bits & 2) > 0,
      canRedo: (bits & 4) > 0,
    };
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
      run(CALLS.select, line ?? "");
    },
  };
  // the session lives as long as a mirror of its document or itself
  const ref: Ref = { doc, cache, root: start, keep: self };
  refs.set(start, ref);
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
  const chart = withDoc(project, (ref) => {
    call("coo_editor_bake", ref.doc, ref.cache, 0);
    return readChart();
  });
  // the block areas as the project holds them
  delete chart.blockAreaList;
  if (project.blocks) chart.blockAreaList = project.blocks;
  return chart;
}

export const exportPhc = (doc: Project): Uint8Array => {
  reset();
  return withDoc(doc, (ref) => {
    call("coo_editor_bake", ref.doc, ref.cache, 1);
    return slot(0).slice();
  });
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

/** a project from a .phc or an official chart's json, at the BPM of its line with the most notes */
export function importChart(source: Uint8Array, meta: Partial<Meta> = {}): Project {
  reset();
  const handle = wasm.coo_editor_import!(...bytes(source), ...text(exact(meta)!));
  partsOf(handle);
  return own(handle, JSON.parse(string(1)) as Project).root;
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
}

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
/** seconds between two looks at the clocks */
export const TICK = 0.25;
// the least seconds between two playback states said, so a drag stays far under the relay's message limit
export const SAY_EVERY = 0.1;

// both ends compute the same outcome from the two `have`
export type Outcome =
  | { do: "live" }
  | { do: "open"; by: Side }
  | { do: "ask"; what: "project" | "version" }
  | { do: "snap"; from: Side };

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
  call("coo_editor_cut", ...text(exact(ops)!));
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
