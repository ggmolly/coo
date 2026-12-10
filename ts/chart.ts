// tracks of linear segments sampled at a time, in the track's own unit (ticks for a chart's). handles are native
// objects kept until `freeChart`

export type Track = number;
export type Curve = number;
export type SpeedTrack = number;

/** 4 numbers per segment: s, e, a, b */
export function track(segments: Float64Array): Track {
  throw new Error("unported");
}

/** segments of `size` numbers each (a colour, a move's x and y) as one track per number: s, e, a..., b... */
export function tween(segments: Float64Array, size: number): Uint32Array {
  throw new Error("unported");
}

/** 2 numbers per point: the distance to the line, the value */
export function points(list: Float64Array): Curve {
  throw new Error("unported");
}

/** 4 numbers per speed event: s, e, value, floorPosition */
export function speedTrack(segments: Float64Array): SpeedTrack {
  throw new Error("unported");
}

/** the first segment with t < e answers, none past the last */
export function valueAt(track: Track, t: number): number | undefined {
  throw new Error("unported");
}

/** `valueAt` of each track into `out`, NaN for none */
export function valuesAt(tracks: Uint32Array, t: number, out: Float64Array): void {
  throw new Error("unported");
}

/** whether t is in a segment */
export function inside(track: Track, t: number): boolean {
  throw new Error("unported");
}

/** an official line, its tracks x, y (`tween` of its move events), rotate, alpha: fills `out` with their values */
export function pose(line: Uint32Array, t: number, out: Float64Array): void {
  throw new Error("unported");
}

export function floorAt(speed: SpeedTrack, t: number): number {
  throw new Error("unported");
}

export function speedAt(speed: SpeedTrack, t: number): number {
  throw new Error("unported");
}

/** linear between the curve's points, held past both ends */
export function curveAt(curve: Curve, d: number): number {
  throw new Error("unported");
}

export function freeChart(handles: Iterable<number>): void {
  throw new Error("unported");
}
