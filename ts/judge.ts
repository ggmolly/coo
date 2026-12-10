import type { ReplayFrame, ReplayHeader, Tally } from "./replay";
import type { RawBlockArea } from "./types";

// perfect, good and bad windows in seconds: normal play's are the modifiers' (src/modifiers.ts), challenge mode
// narrows them to these plus half the average of the last 10 delta times
export const CHALLENGE = [0.03999999910593033, 0.09000000357627869, 0.14000000059604645];

export type Judgement = "perfect" | "good" | "bad" | "miss";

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
  throw new Error("unported");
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

/** a replay judged on its .phc chart, `signed` when it ends with an upload's key and signature */
export function judge(phc: Uint8Array, replay: Uint8Array, signed = false): Judged {
  throw new Error("unported");
}

// fed standalone replay chunks as they come, for a room's live play. `feed` gives back the chunk's frames
export function createJudge(
  phc: Uint8Array,
  screen: Screen,
): { readonly result: Result; feed(chunk: Uint8Array): ReplayFrame[]; free(): void } {
  throw new Error("unported");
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

// scale and rotation move the center around each event's anchor by the change since the previous event only,
// while size and angle are absolute. the play area is centered on the origin, y up, angles counterclockwise
export function blockPose(b: RawBlockArea, t: number, W: number, H: number): BlockPose {
  throw new Error("unported");
}
