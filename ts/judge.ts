import { framesOf, headerOf, type ReplayFrame, type ReplayHeader, type Tally } from "./replay";
import { WINDOWS, windowsOf } from "./rules";
import type { RawBlockArea } from "./types";
import { bytes, call, keep, reset, slot, string, text, view, wasm } from "./wasm";

// perfect, good and bad windows in seconds: normal play's are the modifiers' (src/modifiers.ts), challenge mode
// narrows them to these plus half the average of the last 10 delta times
export const CHALLENGE = [0.03999999910593033, 0.09000000357627869, 0.14000000059604645];

export type Judgement = "perfect" | "good" | "bad" | "miss";
const JUDGEMENTS: Judgement[] = ["perfect", "good", "bad", "miss"];

export interface Hit {
  line: number;
  below: boolean;
  index: number;
  judgement: Judgement;
  t: number;
  // a hold's head hit, even if the hold is dropped later and missed
  hit?: number;
  // seconds late, negative when early. drags and flicks are scored on time and have none
  offset?: number;
}

// 100 when all hits are exactly on time, 0 when all are at the edge of a bad. uses normal play's windows so challenge
// mode compares, or Easy's wider ones. hits without an offset are left out
export function timingAccuracy(hits: Hit[], mods = 0): number | null {
  const timed = hits.filter((hit) => hit.offset !== undefined);
  if (!timed.length) return null;
  const bad = Math.max(WINDOWS[2], windowsOf(mods)[2]);
  const sum = timed.reduce((total, hit) => total + 1 - Math.abs(hit.offset!) / bad, 0);
  return (sum / timed.length) * 100;
}

export interface Result extends Tally {
  hits: Hit[];
  // [song time, combo, score] after each frame that changed them, for the viewer
  timeline: [number, number, number][];
}

export type Judged = { header: ReplayHeader; frames: ReplayFrame[]; result: Result };
export type Screen = Pick<
  ReplayHeader,
  "mods" | "seed" | "mirror" | "challenge" | "width" | "height" | "dpi"
>;

// the packed result src/wasm/judge.zig leaves: the tally, the counts of hits and of the timeline as 10 f64, then
// hits of 40 bytes, then the timeline as 3 f64 each
const TALLY = ["score", "maxcombo", "perfect", "good", "bad", "miss", "early", "late"] as const;
const HIT = 40;

function resultOf(i: number): Result {
  const data = slot(i);
  const packed = new DataView(data.buffer, data.byteOffset, data.byteLength);
  const hits = new Array<Hit>(packed.getFloat64(64, true));
  const timeline = new Array<[number, number, number]>(packed.getFloat64(72, true));
  let at = 80;
  for (let k = 0; k < hits.length; k++, at += HIT)
    hits[k] = {
      line: packed.getUint32(at + 24, true),
      below: packed.getUint8(at + 33) === 1,
      index: packed.getUint32(at + 28, true),
      judgement: JUDGEMENTS[packed.getUint8(at + 32)]!,
      t: packed.getFloat64(at, true),
      offset: packed.getUint8(at + 35) ? packed.getFloat64(at + 16, true) : undefined,
      hit: packed.getUint8(at + 34) ? packed.getFloat64(at + 8, true) : undefined,
    };
  for (let k = 0; k < timeline.length; k++, at += 24)
    timeline[k] = [
      packed.getFloat64(at, true),
      packed.getFloat64(at + 8, true),
      packed.getFloat64(at + 16, true),
    ];
  const result = { hits, timeline } as Result;
  TALLY.forEach((name, k) => (result[name] = packed.getFloat64(k * 8, true)));
  return result;
}

/** a replay judged on its .phc chart, `signed` when it ends with an upload's key and signature */
export function judge(phc: Uint8Array, replay: Uint8Array, signed = false): Judged {
  reset();
  call("coo_judge", ...bytes(phc), ...bytes(replay), +signed);
  return { header: headerOf(0), frames: framesOf(2, 3), result: resultOf(1) };
}

// fed standalone replay chunks as they come, for a room's live play. `feed` gives back the chunk's frames
export function createJudge(
  phc: Uint8Array,
  screen: Screen,
): { readonly result: Result; feed(chunk: Uint8Array): ReplayFrame[]; free(): void } {
  reset();
  const handle = wasm.coo_judge_new!(
    ...bytes(phc),
    screen.mods,
    screen.seed,
    +(screen.mirror === 1),
    +(screen.challenge === 1),
    screen.width,
    screen.height,
    screen.dpi,
  );
  if (!handle) throw new Error(string(0));
  let result: Result | undefined;
  return {
    get result() {
      if (!result) {
        reset();
        call("coo_judge_result", handle);
        result = resultOf(0);
      }
      return result;
    },
    feed(chunk) {
      reset();
      call("coo_judge_feed", handle, ...bytes(chunk));
      result = undefined;
      return framesOf(1, 2);
    },
    free() {
      wasm.coo_judge_free!(handle);
    },
  };
}

// GameInformation.BlockArea and PreviewBlockControl: positions are fractions of the play area with y up, times are
// seconds on the notes' clock

export type BlockPose = { x: number; y: number; w: number; h: number; rot: number };

const flipX = <T extends { x: number }>(point: T, from = point.x): T => ({ ...point, x: 1 - from });

// BlockArea.Mirror: runs before anything else
export function mirrorBlock(b: RawBlockArea): RawBlockArea {
  return {
    ...b,
    topRightPercentage: flipX(b.topRightPercentage, b.bottomLeftPercentage.x),
    bottomLeftPercentage: flipX(b.bottomLeftPercentage, b.topRightPercentage.x),
    rotateEvents: b.rotateEvents.map((e) => ({
      ...e,
      anchor: flipX(e.anchor),
      rotation: -e.rotation,
    })),
    moveEvents: b.moveEvents.map((e) => ({
      ...e,
      endPosition: flipX(e.endPosition),
    })),
    scaleEvents: b.scaleEvents.map((e) => ({ ...e, anchor: flipX(e.anchor) })),
  };
}

export const visible = (b: RawBlockArea, t: number) => b.appearTime <= t && t < b.disappearTime;
export const enabled = (b: RawBlockArea, t: number) => b.enableTime <= t && t < b.disableTime;

// a block as json keeping every number's bits: JSON.stringify writes -0 as 0 and the infinities as null
function blockJson(value: unknown): string {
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
  if (Array.isArray(value)) return `[${value.map(blockJson).join(",")}]`;
  if (!value || typeof value !== "object") return JSON.stringify(value) ?? "null";
  const fields = Object.entries(value).map(([key, item]) => `${JSON.stringify(key)}:${blockJson(item)}`);
  return `{${fields.join(",")}}`;
}

// each block is handed to the wasm once, freed with it
const blocks = new WeakMap<RawBlockArea, number>();
const freed = new FinalizationRegistry<number>((handle) => wasm.coo_block_free!(handle));
let pose = 0;

// scale and rotation move the center around each event's anchor by the change since the previous event only,
// while size and angle are absolute. the play area is centered on the origin, y up, angles counterclockwise
export function blockPose(b: RawBlockArea, t: number, W: number, H: number): BlockPose {
  let handle = blocks.get(b);
  if (handle === undefined) {
    reset();
    handle = wasm.coo_block_new!(...text(blockJson(b)));
    if (!handle) throw new Error(string(0));
    blocks.set(b, handle);
    freed.register(b, handle);
  }
  pose ||= keep(new Uint8Array(40))[0];
  wasm.coo_block_pose!(handle, t, W, H, pose);
  const out = new DataView(view().buffer, pose, 40);
  return {
    x: out.getFloat64(0, true),
    y: out.getFloat64(8, true),
    w: out.getFloat64(16, true),
    h: out.getFloat64(24, true),
    rot: out.getFloat64(32, true),
  };
}
