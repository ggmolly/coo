// the wrapper as the site imports it, on the fixtures of the zig tests. bun loads ./coo.wasm when the cwd has one,
// else zig-out/bin/coo.wasm
import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import {
  bake,
  CHILDREN,
  STAGE,
  type Line,
  chart,
  convertFan,
  createJudge,
  decodePhc,
  decodeReplay,
  encodePhc,
  encodeReplay,
  judge,
  outcome,
  replayHeader,
  session,
  timingAccuracy,
  type Judgement,
  type Op,
  type Project,
  type ReplayFrame,
  type Result,
  type Screen,
} from "./index";

const fixture = (path: string) => new Uint8Array(readFileSync(`${import.meta.dir}/../fixtures/${path}`));
const textOf = (path: string) => readFileSync(`${import.meta.dir}/../fixtures/${path}`, "utf8");

const f32 = new Float32Array(1);
const u32 = new Uint32Array(f32.buffer);
const f32Bits = (x: number) => ((f32[0] = x), u32[0]);
const f64 = new Float64Array(1);
const u64 = new BigUint64Array(f64.buffer);
const hexOf = (x: number) => ((f64[0] = x), u64[0]!.toString(16).padStart(16, "0"));
const fromHex = (hex: string) => ((u64[0] = BigInt(`0x${hex}`)), f64[0]!);

// the first place `got` differs from the old phc.c's text, whose numbers are f32 written with 9 digits
function differs(got: unknown, want: unknown, path = ""): string | undefined {
  if (typeof want === "number") return Object.is(got, Math.fround(want)) ? undefined : `${path}: ${got} != ${want}`;
  if (!want || typeof want !== "object") return got === want ? undefined : `${path}: ${got} != ${want}`;
  if (!got || typeof got !== "object") return `${path}: missing`;
  const keys = Object.keys(want);
  if (Array.isArray(want) !== Array.isArray(got) || Object.keys(got).filter((k) => k !== "extras").length !== keys.length)
    return `${path}: other keys`;
  for (const key of keys) {
    const found = differs((got as Record<string, unknown>)[key], (want as Record<string, unknown>)[key], `${path}.${key}`);
    if (found) return found;
  }
}

test("decodePhc gives the old text and encodePhc gives it back", () => {
  const encoded: Uint8Array[] = [];
  for (const name of ["tap", "patched", "blocks", "extras"]) {
    const file = fixture(`phc/${name}.phc`);
    const raw = decodePhc(file);
    expect(differs(raw, JSON.parse(textOf(`phc/${name}.json`)))).toBeUndefined();
    if (name === "blocks") expect(raw.blockAreaList?.length).toBeGreaterThan(0);
    if (name === "extras") expect(raw.extras).toEqual(JSON.parse(textOf("phc/extras.extras.json")));
    const again = encodePhc(raw);
    expect(decodePhc(again)).toEqual(raw);
    encoded.push(again);
  }
  // each result is a copy, not a view the next call writes over
  for (const [k, name] of ["tap", "patched", "blocks", "extras"].entries())
    expect(decodePhc(encoded[k]!)).toEqual(decodePhc(fixture(`phc/${name}.phc`)));
  expect(() => decodePhc(new Uint8Array())).toThrow("unsupported .phc mode -1");
  expect(() => decodePhc(Uint8Array.of(5, 1, 1))).toThrow("broken .phc file");
});

// golden frame: t, dt, udt, scale, real, music, mono, dsp, focus, still, then id, phase, x, y of each touch in 1/1024 px
function expectFrames(frames: ReplayFrame[], rows: number[][]) {
  expect(frames.length).toBe(rows.length);
  frames.forEach((frame, k) => {
    const row = rows[k]!;
    const got = [f32Bits(frame.t), f32Bits(frame.dt), +!!frame.still];
    for (const touch of frame.touches) got.push(touch.id, touch.phase, touch.x * 1024, touch.y * 1024);
    const want = [row[0], row[1], row[9], ...row.slice(10)];
    if (got.some((value, i) => value !== want[i]) || got.length !== want.length)
      expect({ frame: k, got }).toEqual({ frame: k, got: want });
  });
}

test("decodeReplay gives the old lua's decode and encodeReplay keeps it", () => {
  for (const version of [5, 6, 7, 8]) {
    const file = fixture(`replay/v${version}.pigeon`);
    const text = textOf(`replay/v${version}.json`);
    const golden = JSON.parse(text) as { header: Record<string, number | string>; frames: number[][] };
    const { header, frames } = decodeReplay(file);
    expect(replayHeader(file)).toEqual(header);
    for (const [key, want] of Object.entries(golden.header)) {
      const got = header[key as keyof typeof header];
      if (key === "refresh") expect(hexOf(got as number)).toBe(BigInt(text.match(/"refresh":(\d+)/)![1]!).toString(16));
      else if (["accuracy", "duration", "offset", "dpi"].includes(key)) expect([key, f32Bits(got as number)]).toEqual([key, want]);
      else expect([key, got]).toEqual([key, want]);
    }
    expectFrames(frames, golden.frames);
    // an upload's last 96 bytes are its key and signature, which `signed` leaves out
    const signed = new Uint8Array(file.length + 96);
    signed.set(file);
    const { clocks, ...decoded } = decodeReplay(signed, true);
    expect(decoded).toEqual({ header, frames });
    expect(clocks).toHaveLength(frames.length);
    // the version is the oldest that holds the header, the clocks are written again, events are not kept
    const again = decodeReplay(encodeReplay(header, frames));
    expect({ ...again.header, version: 0 }).toEqual({ ...header, version: 0 });
    expect(again.frames).toEqual(frames.map(({ still: _, ...frame }) => frame));
    // clocks given to the encoder are kept as they are
    expect(decodeReplay(encodeReplay(header, frames, clocks)).clocks).toEqual(clocks);
  }
  expect(() => decodeReplay(new TextEncoder().encode("PIGEO"))).toThrow();
});

type Golden = {
  files: string;
  screen: Omit<Screen, "dpi"> & { dpi: string };
  tally: string[];
  timing: string | null;
  hits: [number, number, number, number, string, string | null, string | null][];
  timeline: string[][];
};
const JUDGEMENTS: Judgement[] = ["perfect", "good", "bad", "miss"];

function expectGolden(result: Result, golden: Golden) {
  const tally = [result.score, result.maxcombo, result.perfect, result.good, result.bad, result.miss, result.early, result.late];
  expect(tally.map(hexOf)).toEqual(golden.tally);
  const timing = timingAccuracy(result.hits, golden.screen.mods);
  expect(timing === null ? null : hexOf(timing)).toBe(golden.timing);
  expect(result.hits.length).toBe(golden.hits.length);
  result.hits.forEach((hit, k) => {
    const [line, below, index, judgement, t, at, offset] = golden.hits[k]!;
    const want = { line, below: below === 1, index, judgement: JUDGEMENTS[judgement], t: fromHex(t), hit: at === null ? undefined : fromHex(at), offset: offset === null ? undefined : fromHex(offset) };
    if (!Bun.deepEquals(hit, want, true)) expect({ at: k, ...hit }).toEqual({ at: k, ...want });
  });
  expect(result.timeline.map((point) => point.map(hexOf))).toEqual(golden.timeline);
}

test("judge whole and through createJudge in chunks of 30 frames", () => {
  const goldens = ["plain", "mods", "challenge", "blocks"].map((name) => JSON.parse(textOf(`judge/${name}.json`)) as Golden);
  let grown = false;
  for (const golden of goldens) {
    const phc = fixture(`judge/${golden.files}.phc`);
    const play = fixture(`judge/${golden.files}.pigeon`);
    const screen: Screen = { ...golden.screen, dpi: fromHex(golden.screen.dpi) };
    const plain = golden.screen.mods === 0 && golden.screen.challenge === 0;
    if (plain) {
      const judged = judge(phc, play);
      expect(judged).toMatchObject({ header: screen });
      const { clocks: _, ...decoded } = decodeReplay(play);
      expect(judged).toMatchObject(decoded);
      expectGolden(judged.result, golden);
    }
    // encodeReplay keeps no pause, so a play with one is fed as its own file in one chunk
    const { header, frames } = decodeReplay(play);
    const paused = frames.some((frame) => frame.still);
    const chunks: Uint8Array[] = [play];
    if (!paused) for (let from = 0; from < frames.length; from += 30) chunks[from / 30] = encodeReplay(header, frames.slice(from, from + 30));
    const judging = createJudge(phc, screen);
    const fed: ReplayFrame[] = [];
    chunks.forEach((chunk, k) => {
      fed.push(...judging.feed(chunk));
      // midway the result is read, and memory grows: what is read after must be neither that result nor an old view
      if (!grown && k > chunks.length / 2) {
        expect(judging.result.hits.length).toBeLessThan(golden.hits.length);
        expect(() => replayHeader(new Uint8Array(64 << 20))).toThrow();
        grown = true;
      }
    });
    expect(fed).toEqual(paused ? frames : frames.map(({ still: _, ...frame }) => frame));
    expectGolden(judging.result, golden);
    // freed twice, its memory would be given twice: to the judges of the next goldens
    judging.free();
    judging.free();
  }
});

test("convertFan gives the old path's charts", () => {
  for (const name of ["rpe", "rpe-extras", "pec"]) {
    const info = JSON.parse(textOf(`fan/${name}/info.json`)) as Record<string, unknown>;
    const { phc, files } = convertFan(fixture(`fan/${name}/chart`), { info, offset: Number(info.offset) });
    expect(files).toEqual([]);
    expect(decodePhc(phc)).toEqual(decodePhc(fixture(`fan/${name}/golden.phc`)));
  }
});

test("an editor session of steps.json gives the lua's document, undone gives altale which bakes as bake.lua", () => {
  const start = JSON.parse(textOf("editor/altale.json")) as Project;
  const steps = JSON.parse(textOf("editor/steps.json")) as {
    steps: { do: string; ops?: string; ids?: string[]; line?: string }[];
    final: string;
  };
  // a mirror holds every list and the stage's keys of version 2
  const full = (p: Project): Project =>
    ({
      ...STAGE,
      effects: [],
      videos: [],
      vars: [],
      files: [],
      ...(p as Partial<Project>),
      lines: p.lines.map((l) => ({ ...Object.fromEntries(CHILDREN.map((c) => [c, []])), ...l }) as Line),
    }) as Project;
  const s = session(start, () => {});
  const first = s.state.doc;
  expect(first).toEqual(full(start));
  for (const step of steps.steps) {
    const ops = step.ops === undefined ? undefined : (JSON.parse(step.ops) as Op[]);
    if (step.do === "preview") s.preview(ops!);
    else if (step.do === "commit") s.commit();
    else if (step.do === "commit ops") s.commit(ops);
    else if (step.do === "cancel") s.cancel();
    else if (step.do === "undo") s.undo();
    else if (step.do === "redo") s.redo();
    else s.select(step.ids!, step.line);
  }
  expect(s.state.doc).toEqual(full(JSON.parse(steps.final) as Project));
  s.cancel();
  while (s.state.canUndo) s.undo();
  expect(s.state.doc).toEqual(full(start));
  const want = decodePhc(fixture("editor/altale.phc"));
  delete want.blockAreaList;
  if (start.blocks) want.blockAreaList = start.blocks;
  expect(bake(s.state.doc)).toEqual(want);
});

test("two ends of the link agree on stamps of the server's clock", () => {
  const have = { id: "a", name: "A", edited: 1, count: 3, n: 1766666666004, dirty: false, ahead: 0, v: 2 };
  expect(outcome(have, have)).toEqual({ do: "live" });
  expect(outcome(have, { ...have, n: have.n + 1 })).toEqual({ do: "snap", from: "window" });
});

test("valueAt and pose follow the lua's tracks in both orders", () => {
  const golden = JSON.parse(textOf("chart/golden.json")) as {
    tracks: { segments: number[][]; samples: number[][]; shuffled: number[][] }[];
  };
  const none = chart.track(new Float64Array());
  expect(chart.valueAt(none, 0)).toBeUndefined();
  const out = new Float64Array(4);
  for (const { segments, samples, shuffled } of golden.tracks) {
    const flat = new Float64Array(segments.flat());
    const track = chart.track(flat);
    const twin = chart.track(flat);
    const line = chart.tween(new Float64Array(segments.flatMap(([s, e, a, b]) => [s!, e!, a!, b!, a!, b!])), flat, flat);
    const both = Uint32Array.of(twin, none);
    for (const [t, , inside, value] of [...samples, ...shuffled]) {
      const got = [chart.valueAt(track, t!), chart.inside(track, t!) ? 1 : 0];
      chart.valuesAt(both, t!, out);
      got.push(out[0]!, out[1]!);
      chart.pose(line, t!, out);
      got.push(...out);
      expect([t, ...got]).toEqual([t, value, inside, value, NaN, value, 1 - value!, (-value! * Math.PI) / 180, value]);
    }
    chart.freeChart([track, twin, line]);
  }
  chart.freeChart([none]);
});
