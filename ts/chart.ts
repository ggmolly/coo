// tracks of linear segments sampled at a time, in the track's own unit (ticks for a chart's). handles are native
// objects kept until `freeChart`
import { bytes, memory, reset, wasm } from "./wasm";

export type Track = number;
export type Curve = number;
export type SpeedTrack = number;
export type Line = number;

function handle(made: number): number {
  if (!made) throw new Error("out of memory");
  return made >>> 0;
}

// a list copied into the call's memory: its pointer and how many items of `size` numbers it holds
function place(list: Float64Array | Uint32Array, size = 1): [number, number] {
  const [ptr] = bytes(new Uint8Array(list.buffer, list.byteOffset, list.byteLength));
  return [ptr, list.length / size];
}

// room for `count` f64 in the call's memory, aligned so a Float64Array reads them
function floats(count: number): number {
  const ptr = wasm.coo_alloc(count * 8 + 7) >>> 0;
  if (!ptr) throw new Error("out of memory");
  return ptr + (-ptr & 7);
}

/** 4 numbers per segment: s, e, a, b */
export function track(segments: Float64Array): Track {
  reset();
  return handle(wasm.coo_chart_track(...place(segments, 4)));
}

/** an official line: its move events (6 numbers each: s, e, x from a to b, y from a2 to b2), rotate and alpha
 * (4 numbers per segment, as `track`) */
export function tween(move: Float64Array, rotate: Float64Array, alpha: Float64Array): Line {
  reset();
  return handle(wasm.coo_chart_tween(...place(move, 6), ...place(rotate, 4), ...place(alpha, 4)));
}

/** 2 numbers per point: the distance to the line, the value */
export function points(list: Float64Array): Curve {
  reset();
  return handle(wasm.coo_chart_points(...place(list, 2)));
}

/** 4 numbers per speed event: s, e, value, floorPosition */
export function speedTrack(segments: Float64Array): SpeedTrack {
  reset();
  return handle(wasm.coo_chart_speed(...place(segments, 4)));
}

/** the first segment with t < e answers (the next one at t == e), the last past its end, none without a segment */
export function valueAt(track: Track, t: number): number | undefined {
  const value = wasm.coo_chart_value(track, t);
  return Number.isNaN(value) ? undefined : value;
}

/** `valueAt` of each track into `out`, NaN for none */
export function valuesAt(tracks: Uint32Array, t: number, out: Float64Array): void {
  reset();
  const [ptr, count] = place(tracks);
  const at = floats(count);
  wasm.coo_chart_values(ptr, count, t, at);
  out.set(new Float64Array(memory.buffer, at, count));
}

/** whether t is in a segment: s <= t < e */
export function inside(track: Track, t: number): boolean {
  return !!wasm.coo_chart_inside(track, t);
}

/** an official line at t: x and y (fractions of the screen, y down), rotate (radians), alpha into `out` */
export function pose(line: Line, t: number, out: Float64Array): void {
  reset();
  const at = floats(4);
  wasm.coo_chart_pose(line, t, at);
  out.set(new Float64Array(memory.buffer, at, 4));
}

/** the floor position at t, 0 without events */
export function floorAt(speed: SpeedTrack, t: number): number {
  return wasm.coo_chart_floor(speed, t);
}

/** the speed at t, 0 without events */
export function speedAt(speed: SpeedTrack, t: number): number {
  return wasm.coo_chart_speed_at(speed, t);
}

/** linear between the curve's points, held past both ends, 1 without a point */
export function curveAt(curve: Curve, d: number): number {
  return wasm.coo_chart_curve(curve, d);
}

/** frees handles of any kind of this module */
export function freeChart(handles: Iterable<number>): void {
  reset();
  wasm.coo_chart_free(...place(Uint32Array.from(handles)));
}
