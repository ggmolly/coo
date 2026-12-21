import { bytes, call, reset, slot } from "./wasm";

// a replay (the "PIGEON" file) is a header and range coded frames. uploaded, it ends with the player's public key
// and an ed25519 signature of its version's domain and everything before
export const replayDomain = (version: number) => `phigros++ replay v${version}\0`;
export const REPLAY_SIGNED = 96;

export interface Tally {
  score: number;
  maxcombo: number;
  perfect: number;
  good: number;
  bad: number;
  miss: number;
  early: number;
  late: number;
}

export const NO_TALLY: Tally = {
  score: 0,
  maxcombo: 0,
  perfect: 0,
  good: 0,
  bad: 0,
  miss: 0,
  early: 0,
  late: 0,
};

export interface ReplayHeader extends Tally {
  version: number;
  id: string;
  difficulty: string;
  width: number;
  height: number;
  date: number;
  accuracy: number;
  duration: number;
  game: number;
  phigrospp: string;
  device: string;
  os: string;
  refresh: number;
  fps: number;
  offset: number;
  files: string;
  // the judgement depends on the dpi (flicks), and on mirror and challenge mode
  dpi: number;
  mirror: number;
  challenge: number;
  // `seed` is what Random shuffled the chart from
  mods: number;
  seed: number;
  // a fan chart's site ("phizone" or "phira"), its id there and the sha512 (hex) of its file as published. all ""
  // for a chart of the game
  site: string;
  chart: string;
  hash: string;
  // the mods dressing the game and what each dresses, "" without any: "owner/name@v1.0.0:effect+note,mods/mine:line"
  // (`phigrospp.skins` in mod/phigrospp/lua/skin.lua)
  skin: string;
}

// screen pixels from the bottom left, like Unity reports them
interface ReplayTouch {
  id: number;
  // Unity's TouchPhase: 0 began, 1 moved, 2 stationary, 3 ended, 4 canceled
  phase: number;
  x: number;
  y: number;
}

export interface ReplayFrame {
  t: number;
  dt: number;
  touches: ReplayTouch[];
  // the song stands still during the countdown after a pause
  still?: boolean;
}

// a frame's clocks as the game read them (src/replay/root.zig's Clocks): mono and dsp in microseconds, the rest in
// seconds or as Unity gives them
export interface ReplayClocks {
  mono: number;
  dsp: number;
  udt: number;
  scale: number;
  real: number;
  music: number;
  focus: boolean;
}

export const BEGAN = 0;
const ENDED = 3;
const CANCELED = 4;
export const lifted = (phase: number) => phase === ENDED || phase === CANCELED;

// sizes of the packed structs coo.wasm reads and writes (src/wasm/replay.zig checks their offsets)
const FRAME = 16;
const TOUCH = 24;
const CLOCKS = 40;

// json loses -0 and the infinities: the header's floats cross as f64 before the json of the rest, in this order
const FLOATS = ["accuracy", "duration", "refresh", "offset", "dpi"] as const;
const SKIP = FLOATS.length * 8;
const decoder = new TextDecoder();
const encoder = new TextEncoder();

/** the header a call left in output slot `i` */
export function headerOf(i: number): ReplayHeader {
  const data = slot(i);
  const floats = new DataView(data.buffer, data.byteOffset, SKIP);
  const header = JSON.parse(decoder.decode(data.subarray(SKIP))) as ReplayHeader;
  FLOATS.forEach((name, k) => (header[name] = floats.getFloat64(k * 8, true)));
  return header;
}

function headerBytes(header: ReplayHeader): Uint8Array {
  const json = encoder.encode(JSON.stringify(header));
  const data = new Uint8Array(SKIP + json.length);
  const floats = new DataView(data.buffer);
  FLOATS.forEach((name, k) => floats.setFloat64(k * 8, header[name], true));
  data.set(json, SKIP);
  return data;
}

function viewOf(i: number): DataView {
  const data = slot(i);
  return new DataView(data.buffer, data.byteOffset, data.byteLength);
}

// throws on a format the site can't read
export const replayHeader = (data: Uint8Array): ReplayHeader => {
  reset();
  call("coo_replay_header", ...bytes(data));
  return headerOf(0);
};

export function decodeReplay(
  data: Uint8Array,
  signed = false,
): { header: ReplayHeader; frames: ReplayFrame[]; clocks: ReplayClocks[] } {
  reset();
  call("coo_replay_decode", ...bytes(data), +signed);
  return { header: headerOf(0), frames: framesOf(1, 2), clocks: clocksOf(3) };
}

/** the clocks a call left packed in output slot `i` (Clocks[]) */
function clocksOf(i: number): ReplayClocks[] {
  const packed = viewOf(i);
  const out = new Array<ReplayClocks>(packed.byteLength / CLOCKS);
  for (let k = 0; k < out.length; k++) {
    const at = k * CLOCKS;
    out[k] = {
      mono: Number(packed.getBigInt64(at, true)),
      dsp: Number(packed.getBigInt64(at + 8, true)),
      udt: packed.getFloat32(at + 16, true),
      scale: packed.getFloat32(at + 20, true),
      real: packed.getFloat32(at + 24, true),
      music: packed.getFloat32(at + 28, true),
      focus: packed.getUint8(at + 32) !== 0,
    };
  }
  return out;
}

/** the frames a call left packed in output slots `frames` (Frame[]) and `touches` (Touch[]) */
export function framesOf(frames: number, touches: number): ReplayFrame[] {
  const packed = viewOf(frames);
  const touched = viewOf(touches);
  const out = new Array<ReplayFrame>(packed.byteLength / FRAME);
  for (let k = 0; k < out.length; k++) {
    const at = k * FRAME;
    const first = packed.getUint32(at + 8, true) * TOUCH;
    const list = new Array<ReplayTouch>(packed.getUint16(at + 12, true));
    for (let i = 0; i < list.length; i++) {
      const touch = first + i * TOUCH;
      list[i] = {
        id: touched.getInt32(touch + 16, true),
        phase: touched.getUint8(touch + 20),
        x: touched.getFloat64(touch, true),
        y: touched.getFloat64(touch + 8, true),
      };
    }
    const frame: ReplayFrame = {
      t: packed.getFloat32(at, true),
      dt: packed.getFloat32(at + 4, true),
      touches: list,
    };
    if (packed.getUint8(at + 14)) frame.still = true;
    out[k] = frame;
  }
  return out;
}

/** an uploaded replay (with its 96 last bytes) keeping only what plays and judges it, without those 96 bytes */
export function publicReplay(data: Uint8Array): Uint8Array {
  reset();
  call("coo_replay_public", ...bytes(data));
  return slot(0).slice();
}

// for the seeder (server/seed.ts): without `clocks`, they are written as predicted from the delta times, which the
// site refuses as rebuilt. a position off the 1/1024 pixel grid is refused
export function encodeReplay(
  header: ReplayHeader,
  frames: ReplayFrame[],
  clocks: ReplayClocks[] = [],
): Uint8Array {
  let count = 0;
  for (const frame of frames) count += frame.touches.length;
  const packed = new DataView(new ArrayBuffer(frames.length * FRAME));
  const touches = new DataView(new ArrayBuffer(count * TOUCH));
  let next = 0;
  frames.forEach((frame, k) => {
    const at = k * FRAME;
    packed.setFloat32(at, frame.t, true);
    packed.setFloat32(at + 4, frame.dt, true);
    packed.setUint32(at + 8, next, true);
    packed.setUint16(at + 12, frame.touches.length, true);
    for (const touch of frame.touches) {
      const to = next++ * TOUCH;
      touches.setFloat64(to, touch.x, true);
      touches.setFloat64(to + 8, touch.y, true);
      touches.setInt32(to + 16, touch.id, true);
      touches.setUint8(to + 20, touch.phase);
    }
  });
  const timed = new DataView(new ArrayBuffer(clocks.length * CLOCKS));
  clocks.forEach((clock, k) => {
    const at = k * CLOCKS;
    timed.setBigInt64(at, BigInt(clock.mono), true);
    timed.setBigInt64(at + 8, BigInt(clock.dsp), true);
    timed.setFloat32(at + 16, clock.udt, true);
    timed.setFloat32(at + 20, clock.scale, true);
    timed.setFloat32(at + 24, clock.real, true);
    timed.setFloat32(at + 28, clock.music, true);
    timed.setUint8(at + 32, +clock.focus);
  });
  reset();
  call(
    "coo_replay_encode",
    ...bytes(headerBytes(header)),
    ...bytes(new Uint8Array(packed.buffer)),
    ...bytes(new Uint8Array(touches.buffer)),
    ...bytes(new Uint8Array(timed.buffer)),
  );
  return slot(0).slice();
}
