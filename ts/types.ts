// the official chart format and the extras a fan chart adds to it, as the json of a decoded .phc says them

/** 1 = tap, 2 = drag, 3 = hold, 4 = flick */
export type NoteType = 1 | 2 | 3 | 4;

export type RawSegment = {
  startTime: number;
  endTime: number;
  start: number;
  end: number;
  start2?: number;
  end2?: number;
};
export type RawNote = {
  type: NoteType;
  time: number;
  positionX: number;
  holdTime: number;
  speed: number;
  floorPosition: number;
};
export type RawLine = {
  bpm: number;
  notesAbove: RawNote[];
  notesBelow: RawNote[];
  speedEvents: { startTime: number; endTime: number; value: number; floorPosition?: number }[];
  judgeLineMoveEvents: RawSegment[];
  judgeLineRotateEvents: RawSegment[];
  judgeLineDisappearEvents: RawSegment[];
};
export type Vec = { x: number; y: number };
export type RawBlockArea = {
  topRightPercentage: Vec;
  bottomLeftPercentage: Vec;
  appearTime: number;
  enableTime: number;
  disableTime: number;
  disappearTime: number;
  isSubtract: boolean;
  rotateEvents: { anchor: Vec; time: number; easeType: number; rotation: number }[];
  moveEvents: { endPosition: Vec; time: number; easeTypeX: number; easeTypeY: number }[];
  scaleEvents: { anchor: Vec; time: number; easeTypeX: number; easeTypeY: number; scale: Vec }[];
};
/** how a note looks when it isn't the default: alpha 0 to 1, `size` times its width, shown from `visibleTime`
 * seconds before its time only, `yOffset` floor units further from its line, `tint` and `hitTint` (its hit
 * effects') as [r, g, b] 0 to 1. a real note's `reach` divides a touch's distance to it, `sound` is its hit's:
 * "tap", "drag", "flick" or a file of the chart */
export type RawLook = {
  alpha?: number;
  size?: number;
  visibleTime?: number;
  yOffset?: number;
  tint?: number[];
  hitTint?: number[];
  reach?: number;
  sound?: string;
};
export type RawTint = { startTime: number; endTime: number; start: number[]; end: number[] };
/** a number that may change: itself, or official events of it */
export type RawValue = number | RawSegment[];
/** [distance to the line in floor units, value] points, linear between them and held past both ends */
export type RawCurve = [number, number][];
export type UiPart = "pause" | "combonumber" | "combo" | "score" | "bar" | "name" | "level";
/** what the official format can't say of a line. `looks` name a note by its place in `notesAbove` or
 * `notesBelow` as written. a line with an `alpha` here is drawn by these keys, its official alpha is 0 */
export type RawLineExtras = {
  fakeAbove?: (RawNote & RawLook)[];
  fakeBelow?: (RawNote & RawLook)[];
  looks?: (RawLook & { above: 0 | 1; i: number })[];
  texture?: string;
  text?: { time: number; text: string }[];
  /** the radius of the disc Phira's brush stamps where the line stands each frame, kept until it's 0 or below */
  brush?: RawSegment[];
  ui?: UiPart;
  z?: number;
  alpha?: RawSegment[];
  color?: RawTint[];
  scaleX?: RawSegment[];
  scaleY?: RawSegment[];
  hide?: { startTime: number; endTime: number }[];
  /** 1: its notes are drawn behind it too */
  below?: 1;
  /** how many times its GIF `texture` has played */
  gif?: RawSegment[];
  /** its tilt in degrees: a note's x is multiplied by 1 - 1.5 * sin(tilt) * its distance (not a hold's) */
  incline?: RawSegment[];
  /** what a note's alpha, size, x and speed are multiplied by at its distance to the line */
  control?: { alpha?: RawCurve; size?: RawCurve; x?: RawCurve; speed?: RawCurve };
};
/** a full-screen shader pass from `start` to `end`: a preset of Phira's (`shader`) or a GLSL file of the chart */
export type RawEffect = {
  shader?: string;
  file?: string;
  start: number;
  end: number;
  global?: 1;
  vars?: Record<string, number | number[] | RawSegment[] | RawTint[]>;
};
/** a video under the lines from `time`, cropped to fill without a `scale` */
export type RawVideo = {
  file: string;
  time: number;
  scale?: "inside" | "fit";
  alpha?: RawValue;
  dim?: RawValue;
};
/** one entry per line of `judgeLineList`, times in the line's ticks like the chart's own, which every line of a
 * chart with the keys past `lines` shares */
export type RawExtras = {
  lines: RawLineExtras[];
  effects?: RawEffect[];
  videos?: RawVideo[];
  /** how dark the background is, 0.6 when absent */
  dim?: number;
  /** the play area's width over height, with `forceAspect` even when the screen is narrower */
  aspect?: number;
  forceAspect?: 1;
  /** a line's part of the screen scales about the point it turns about */
  uiFix?: 1;
};
export type RawChart = {
  formatVersion: number;
  offset: number;
  judgeLineList: RawLine[];
  blockAreaList?: RawBlockArea[];
  extras?: RawExtras;
};
