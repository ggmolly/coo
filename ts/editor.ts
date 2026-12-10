import type { RawBlockArea, RawChart } from "./types";

// the chart editor's document, its gestures as ops, its session, its bake and the pure parts of its link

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

/** padded so ids of one session sort in the order they were made */
export const newId = (): Id => {
  throw new Error("unported");
};

/** sorts a list in its derived order: lines by z, bpm and notes by beat, events by start, then id */
export const sortSet = <T extends Line | Bpm | Note | Ev>(items: T[]): T[] => {
  throw new Error("unported");
};

type List = "lines" | "bpm" | Child;
/** a line in `put` carries only its own fields, its notes and events are put one by one */
export type Head = Omit<Line, Child>;
export type Op =
  | { op: "put"; list: List; in?: Id; v: Head | Bpm | Note | Ev }
  | { op: "del"; id: Id }
  | { op: "set"; id: Id; k: string; v: unknown };

export const head = (line: Head): Head => {
  throw new Error("unported");
};

/** applies ops in order, copying only what they touch; `inv` applied to the result gives `doc` back */
export function apply(doc: Project, ops: Op[]): { doc: Project; inv: Op[] } {
  throw new Error("unported");
}

// time

/** where a BPM starts, in ticks and seconds */
export type Mark = { tick: number; sec: number; bpm: number };

/** the rounding used everywhere, as Lua can write it */
export const round = (x: number): number => {
  throw new Error("unported");
};

/** the marks of a sorted BPM list, the first one starting at tick 0 whatever its beat */
export function tempo(bpm: Bpm[]): Mark[] {
  throw new Error("unported");
}

export function secOf(marks: Mark[], tick: number): number {
  throw new Error("unported");
}

export function tickOf(marks: Mark[], sec: number): number {
  throw new Error("unported");
}

/** the nearest tick on a 1/divisor beat grid */
export function snap(tick: number, divisor: number): number {
  throw new Error("unported");
}

/** the coarsest beat division tick sits on, 0 if none */
export const gridOf = (tick: number): number => {
  throw new Error("unported");
};

// gestures

/** a hold lasts at least one official tick (1/32 beat), a new one a quarter beat */
export const HOLD_MIN = TPB / 32;

/** a note or event with the id of its line */
export type Item = { list: Child; line: Id; v: Note | Ev };
export type Clip = { origin: number; items: Item[] };

/** the clip in pasted text, none when the text is anything else */
export function readClip(text: string): Clip | undefined {
  throw new Error("unported");
}
/** what a gesture made: the ops and the ids of the new objects, to select them */
export type Made = { ops: Op[]; ids: Id[] };
export type Keep = "beat" | "time";

export const startOf = (v: Note | Ev): number => {
  throw new Error("unported");
};
export const endOf = (v: Note | Ev): number => {
  throw new Error("unported");
};

/** notes on one tick and side are on one spot when their x are about the same */
export const spot = (n: Note): string => {
  throw new Error("unported");
};
export const sameSpot = (a: Note, b: Note): boolean => {
  throw new Error("unported");
};

/** the value of a track of a line at a tick, as bake makes it (before the first event, its `from`) */
export function valueAt(line: Line, track: Track, tick: number): number {
  throw new Error("unported");
}

/** a note of speed 1; one already on its spot is deleted, a hold lasts `hold` (at least HOLD_MIN) */
export function placeNote(
  doc: Project,
  lineId: Id,
  at: Pick<Note, "type" | "beat" | "x" | "above"> & { hold?: number; id?: Id },
): Op[] {
  throw new Error("unported");
}

export const setHold = (doc: Project, id: Id, hold: number): Op[] => {
  throw new Error("unported");
};

/**
 * moves the selection in time, what starts at or after tick 0 never before it (official charts start events before);
 * notes also across (`dx`) and to another line
 */
export function move(doc: Project, ids: Iterable<Id>, dTick: number, dx = 0, to?: Id): Op[] {
  throw new Error("unported");
}

export const flipSide = (doc: Project, ids: Iterable<Id>): Op[] => {
  throw new Error("unported");
};
export const mirror = (doc: Project, ids: Iterable<Id>): Op[] => {
  throw new Error("unported");
};
export const setX = (doc: Project, ids: Iterable<Id>, x: number): Op[] => {
  throw new Error("unported");
};
export const setSpeed = (doc: Project, ids: Iterable<Id>, speed: number): Op[] => {
  throw new Error("unported");
};
/** a hold needs a length, the others none (it would still move their bake) */
export const setType = (doc: Project, ids: Iterable<Id>, type: Note["type"]): Op[] => {
  throw new Error("unported");
};

/** a flat linear event holding the track's value at its start */
export const makeEvent = (
  doc: Project,
  lineId: Id,
  track: Track,
  start: number,
  end: number,
  id?: Id,
): Op[] => {
  throw new Error("unported");
};

export const moveEdge = (doc: Project, id: Id, edge: "start" | "end", tick: number): Op[] => {
  throw new Error("unported");
};

export const setEvents = (
  doc: Project,
  ids: Iterable<Id>,
  k: "from" | "to" | "ease",
  v: number,
): Op[] => {
  throw new Error("unported");
};

/** a track's value can be set at a tick unless the tick is inside an event */
export const editableAt = (line: Line, track: Track, tick: number): boolean => {
  throw new Error("unported");
};

/** a line dragged on the stage at the playhead, a value per track: events ending or starting there follow, else a jump */
export function setValueAt(
  doc: Project,
  lineId: Id,
  tick: number,
  values: Partial<Record<Track, number>>,
): Op[] {
  throw new Error("unported");
}

export const remove = (doc: Project, ids: Iterable<Id>): Op[] => {
  throw new Error("unported");
};

export function copy(doc: Project, ids: Iterable<Id>): Clip {
  throw new Error("unported");
}

/** pastes at a tick: a clip from one line goes to `lineId`, else each object to its own line */
export function paste(doc: Project, clip: Clip, tick: number, lineId: Id): Made {
  throw new Error("unported");
}

/** copies the selection to start `step` ticks after its last tick, on its own lines */
export function clone(doc: Project, ids: Iterable<Id>, step: number): Made {
  throw new Error("unported");
}

export const selectAll = (doc: Project, lineId: Id): Id[] => {
  throw new Error("unported");
};

/** the notes touching a box, its ranges in order */
export const notesIn = (line: Line, t0: number, t1: number, x0: number, x1: number): Id[] => {
  throw new Error("unported");
};

export function addLine(doc: Project): { ops: Op[]; id: Id } {
  throw new Error("unported");
}

export const removeLine = (id: Id): Op[] => {
  throw new Error("unported");
};

/** moves a line to `index` among the others, with a z between its new neighbours */
export function reorder(doc: Project, id: Id, index: number): Op[] {
  throw new Error("unported");
}

/** a tempo point fits at a beat strictly between its neighbours, the first point staying at the start */
export function bpmFits(doc: Project, beat: number, id?: Id): boolean {
  throw new Error("unported");
}

/** a BPM change; `keep` says what stays put: the notes' beats, or their time in seconds */
export function addBpm(doc: Project, beat: number, bpm: number, keep: Keep, id?: Id): Op[] {
  throw new Error("unported");
}

export const moveBpm = (doc: Project, id: Id, beat: number, keep: Keep): Op[] => {
  throw new Error("unported");
};

export const setBpm = (doc: Project, id: Id, bpm: number, keep: Keep): Op[] => {
  throw new Error("unported");
};

export const removeBpm = (doc: Project, id: Id, keep: Keep): Op[] => {
  throw new Error("unported");
};

export const setOffset = (doc: Project, offset: number): Op[] => {
  throw new Error("unported");
};

/** the BPM of taps (ms) once there are four: the first two are ignored, the rest averaged */
export const tapBpm = (taps: number[]): number | undefined => {
  throw new Error("unported");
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

// a gesture's previews each replace the last, then commit as one undo step. each committed step is
// told to `heard`, and ops from elsewhere come in through `remote`, outside the history
export function session(start: Project, heard: (ops: Op[]) => void): Session {
  throw new Error("unported");
}

// bake, verify, import

/** the BPM lasting longest between tick 0 and the last note's end */
export function baseBpm(project: Project): number {
  throw new Error("unported");
}

// a tick in official time, the nearest 1/32 beat at `base` BPM. all lines use `base` because the game
// bursts a held note every half beat of its line, so a faster BPM would shower holds with bursts
export function officialClock(bpm: Bpm[], base: number): (tick: number) => number {
  throw new Error("unported");
}

/** the project in the official chart format (version 3) */
export function bake(project: Project): RawChart {
  throw new Error("unported");
}

export const exportPhc = (doc: Project): Uint8Array => {
  throw new Error("unported");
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
  throw new Error("unported");
}

/** a project from a .phc or an official chart's json, at the BPM of its line with the most notes */
export function importChart(source: Uint8Array, meta: Partial<Meta> = {}): Project {
  throw new Error("unported");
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
  throw new Error("unported");
}

// ops that build the whole project from an empty one
export function snapshot(doc: Project): Op[] {
  throw new Error("unported");
}

// parts of at most 12000 bytes of json, a longer op alone: each message must be valid alone
export function cut(ops: Op[]): Op[][] {
  throw new Error("unported");
}

/** where the song should be when the game's clock says `now` ms */
export function transportTarget(transport: Transport, now: number): number {
  throw new Error("unported");
}

/** whether a clock at `clock` seconds is too far from it: more than JUMP while playing, 0.001 paused */
export function transportOff(transport: Transport, clock: number, now: number): boolean {
  throw new Error("unported");
}
