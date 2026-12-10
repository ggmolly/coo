// ts/judge.ts against web/src/judge.ts, from coo/ after `zig build wasm`: bun parity/judge.ts [--sample|--all|--fixtures] [--jobs N]
// over the uploads of ../replay-analysis/replays (signed), the seeded ones of ../web/data/replays and the device plays
// under ../saves, each on the chart worker.ts would judge it on (a replay without one is skipped), N workers (4):
// 1. judge() gives the old judge's result on modChart's chart, and the same timingAccuracy
// 2. the replay cut into chunks of 30 frames and fed to createJudge gives it too. encodeReplay writes no pause, so
//    the chunks have no still frame: their result is the old judge's on the frames without one
// 3. as many results equal their header's tally for both
// then blockPose of every block area of the game's charts, mirrored or not, at their event times and 100 more.
// --fixtures writes fixtures/judge/ from the old judge
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { judge as oldJudge, timingAccuracy as oldTiming } from "../../web/src/judge";
import { modChart } from "../../web/src/modifiers";
import { decodeReplay as oldDecode, type ReplayFrame, type ReplayHeader } from "../../web/src/pigeon";
import { type BlockPose, blockPose as oldPose, mirrorBlock } from "../../web/src/player/blocks";
import { decodePhc } from "../../web/src/player/phc";
import * as coo from "../ts/judge";
import { encodeReplay } from "../ts/replay";

const OUT = "parity/out/judge";
const WEB = "../web/data";
const CHARTS = `${WEB}/game/chart-data`;
const RESULT = ["score", "maxcombo", "perfect", "good", "bad", "miss", "early", "late"] as const;
const CHUNK = 30;
const all = process.argv.includes("--all");
const jobs = Number(process.argv[process.argv.indexOf("--jobs") + 1]) || 4;

type Item = { name: string; path: string; signed: boolean };
type Checked = { name: string; path: string; status: "same" | "different" | "skipped"; found?: string; tallied?: [boolean, boolean] };

// where a and b first differ, numbers by Object.is so that NaN is itself and -0 is not 0
function differ(a: unknown, b: unknown, path: string): string | undefined {
  if (typeof a !== "object" || typeof b !== "object" || !a || !b)
    return Object.is(a, b) ? undefined : `${path}: ${String(a)} against ${String(b)}`;
  if (Array.isArray(a) && Array.isArray(b) && a.length !== b.length)
    return `${path}: ${a.length} against ${b.length} items`;
  for (const key of new Set([...Object.keys(a), ...Object.keys(b)])) {
    const found = differ((a as Record<string, unknown>)[key], (b as Record<string, unknown>)[key], `${path}.${key}`);
    if (found) return found;
  }
}

// worker.ts's chart of a replay: a fan chart's file, a custom chapter's, or chartOf's of the game
function chartFor(header: ReplayHeader): string | undefined {
  if (header.site === "phira" || header.site === "phizone") {
    const path = `${WEB}/fancharts/${header.hash}.phc`;
    return existsSync(path) ? path : undefined;
  }
  if (header.site === "phigrospp") {
    const path = `${WEB}/chapters/${header.chart}`;
    return existsSync(path) ? path : undefined;
  }
  const dir = `${CHARTS}/${header.id.replace(/\.[^.]*$/, "")}`;
  const level = header.difficulty;
  const notes = header.perfect + header.good + header.bad + header.miss;
  const others = existsSync(dir) ? readdirSync(dir).filter((file) => file.startsWith(`${level}_`)) : [];
  const other = others.find(
    (file) =>
      decodePhc(new Uint8Array(readFileSync(`${dir}/${file}`))).judgeLineList.reduce(
        (n, line) => n + line.notesAbove.length + line.notesBelow.length,
        0,
      ) === notes,
  );
  const path = `${dir}/${other ?? `${level}.phc`}`;
  return existsSync(path) ? path : undefined;
}

const judgedOld = (phc: Uint8Array, header: ReplayHeader, frames: ReplayFrame[]) =>
  oldJudge(modChart(decodePhc(phc), header.mods, header.seed, header.mirror === 1), frames, header);

function check({ name, path, signed }: Item): Checked {
  const data = new Uint8Array(readFileSync(path));
  const { header, frames } = oldDecode(data, signed);
  const chart = chartFor(header);
  if (!chart) return { name, path, status: "skipped" };
  const phc = new Uint8Array(readFileSync(chart));
  const was = judgedOld(phc, header, frames);
  const is = coo.judge(phc, data, signed);
  const live = coo.createJudge(phc, header);
  for (let i = 0; i < frames.length; i += CHUNK) live.feed(encodeReplay(header, frames.slice(i, i + CHUNK)));
  const chunked = live.result;
  live.free();
  const found =
    differ(was, is.result, "result") ??
    differ(oldTiming(was.hits, header.mods), coo.timingAccuracy(is.result.hits, header.mods), "timing") ??
    differ({ header, frames }, { header: is.header, frames: is.frames }, "decoded") ??
    differ(
      frames.some((frame) => frame.still)
        ? judgedOld(phc, header, frames.map(({ still, ...frame }) => frame))
        : was,
      chunked,
      "chunked",
    );
  const tallied = (result: coo.Result) => RESULT.every((field) => header[field] === result[field]);
  return { name, path, status: found ? "different" : "same", found, tallied: [tallied(was), tallied(is.result)] };
}

function walk(dir: string, into: string[] = []): string[] {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (entry.isDirectory()) walk(`${dir}/${entry.name}`, into);
    else if (entry.name.endsWith(".pigeon")) into.push(`${dir}/${entry.name}`);
  }
  return into;
}

// every 20th file in the order of their bytes, 20 at least
function sample(paths: string[]): string[] {
  const sorted = paths
    .map((path) => Buffer.from(path))
    .sort(Buffer.compare)
    .map(String);
  const step = all ? 1 : Math.max(1, Math.min(20, Math.floor(sorted.length / 20)));
  return sorted.filter((_, i) => i % step === 0);
}

// the old judge's result with every number as the hex of its f64 bits
const hex = (x: number) => {
  const view = new DataView(new ArrayBuffer(8));
  view.setFloat64(0, x, true);
  return view.getBigUint64(0, true).toString(16).padStart(16, "0");
};
const JUDGEMENTS = ["perfect", "good", "bad", "miss"];

function fixtures() {
  const dir = "fixtures/judge";
  const plain = "../saves/tablet-2026-12-06/phigrosplusplus/phigros++/replays/ColorfulDays.P4koofeatつゆり花鈴.0.IN/1796340242.pigeon";
  const blocks = "../replay-analysis/replays/5338926c93f999fd4db0d886c4c319ac62bc44ea0dc7d044228b57cd7987064f.pigeon";
  const cases = [
    { name: "plain", play: plain, signed: false, files: "plain", screen: {} },
    { name: "mods", play: plain, signed: false, files: "plain", screen: { mods: 2097152, seed: 2654435769, mirror: 1 } },
    { name: "challenge", play: plain, signed: false, files: "plain", screen: { challenge: 1 } },
    { name: "blocks", play: blocks, signed: true, files: "blocks", screen: {} },
  ];
  for (const { name, play, signed, files, screen } of cases) {
    const data = new Uint8Array(readFileSync(play));
    const decoded = oldDecode(data, signed);
    const header = { ...decoded.header, ...screen };
    const phc = new Uint8Array(readFileSync(chartFor(decoded.header)!));
    if (files === name) {
      writeFileSync(`${dir}/${name}.phc`, phc);
      writeFileSync(`${dir}/${name}.pigeon`, signed ? data.subarray(0, data.length - 96) : data);
    }
    const result = judgedOld(phc, header, decoded.frames);
    const timing = oldTiming(result.hits, header.mods);
    const golden = {
      files,
      screen: {
        mods: header.mods,
        seed: header.seed,
        mirror: header.mirror,
        challenge: header.challenge,
        width: header.width,
        height: header.height,
        dpi: hex(header.dpi),
      },
      tally: RESULT.map((field) => hex(result[field])),
      timing: timing === null ? null : hex(timing),
      hits: result.hits.map((hit) => [
        hit.line,
        +hit.below,
        hit.index,
        JUDGEMENTS.indexOf(hit.judgement),
        hex(hit.t),
        hit.hit === undefined ? null : hex(hit.hit),
        hit.offset === undefined ? null : hex(hit.offset),
      ]),
      timeline: result.timeline.map((entry) => entry.map(hex)),
    };
    writeFileSync(`${dir}/${name}.json`, JSON.stringify(golden));
  }
}

// blockPose of both on every block of the game's charts. musl's sine and cosine differ from the engines' in their
// last bit (parity/DISAGREEMENTS.md), up to 2^-46 once turned about a far anchor: a pose only that far off is told apart
function poses(): [number, number, number, string[]] {
  let same = 0;
  let trig = 0;
  let different = 0;
  const found: string[] = [];
  const W = (10 * 16) / 9;
  const near = (a: BlockPose, b: BlockPose) =>
    (Object.keys(a) as (keyof BlockPose)[]).every(
      (key) => Math.abs(a[key] - b[key]) <= 2 ** -46 * Math.max(1, Math.abs(a[key])),
    );
  for (const song of readdirSync(CHARTS).sort())
    for (const file of readdirSync(`${CHARTS}/${song}`).sort()) {
      const raw = decodePhc(new Uint8Array(readFileSync(`${CHARTS}/${song}/${file}`)));
      for (const [k, area] of (raw.blockAreaList ?? []).entries())
        for (const b of [area, mirrorBlock(area)]) {
          const events = [...b.rotateEvents, ...b.moveEvents, ...b.scaleEvents].map((e) => e.time);
          const times = [b.appearTime, b.enableTime, b.disableTime, b.disappearTime, ...events];
          const from = Math.min(...times);
          const to = Math.max(...times);
          for (let i = 0; i <= 100; i++) times.push(from + ((to - from) * i) / 100);
          let off = false;
          let missed: string | undefined;
          for (const t of times) {
            const [was, is] = [oldPose(b, t, W, 10), coo.blockPose(b, t, W, 10)];
            const gap = differ(was, is, `${song}/${file} block ${k} at ${t}`);
            if (gap && !near(was, is)) missed ??= gap;
            off ||= gap !== undefined;
          }
          if (missed) {
            different++;
            found.push(missed);
          } else if (off) trig++;
          else same++;
        }
    }
  return [same, trig, different, found];
}

declare const self: Worker;
if (!Bun.isMainThread) {
  // a message posted before the module finished loading (the wasm) would be lost: it asks once ready
  self.onmessage = (event: MessageEvent<Item[]>) => postMessage(event.data.map(check));
  postMessage("ready");
} else if (process.argv.includes("--fixtures")) {
  fixtures();
} else {
  const items: Item[] = [];
  const classes = [
    ["uploads", "../replay-analysis/replays", true],
    ["seeded", `${WEB}/replays`, false],
    ["plays", "../saves", false],
  ] as const;
  for (const [name, dir, signed] of classes)
    for (const path of sample(walk(dir))) items.push({ name, path, signed });
  const count = Math.min(jobs, items.length);
  const checked = (
    await Promise.all(
      Array.from({ length: count }, (_, w) => {
        const worker = new Worker(import.meta.url);
        const { promise, resolve, reject } = Promise.withResolvers<Checked[]>();
        worker.onmessage = (event: MessageEvent<Checked[] | "ready">) => {
          if (event.data === "ready") return worker.postMessage(items.filter((_, i) => i % count === w));
          worker.terminate();
          resolve(event.data);
        };
        worker.onerror = (event) => reject(event.error ?? new Error(event.message));
        return promise;
      }),
    )
  ).flat();
  let failed = false;
  mkdirSync(OUT, { recursive: true });
  for (const [name] of classes) {
    const mine = checked.filter((item) => item.name === name);
    const count = (status: Checked["status"]) => mine.filter((item) => item.status === status).length;
    const tallied = (k: number) => mine.filter((item) => item.tallied?.[k]).length;
    console.log(
      `${name}: ${count("same")} same, ${count("different")} different, ${count("skipped")} skipped, ` +
        `tally matched ${tallied(0)} by the old judge, ${tallied(1)} by coo`,
    );
    for (const item of mine)
      if (item.found)
        writeFileSync(`${OUT}/${item.path.replace(/^\.\.\//, "").replaceAll("/", "_")}.txt`, `${item.found}\n`);
    failed ||= count("different") > 0 || tallied(0) !== tallied(1);
  }
  const [same, trig, different, found] = poses();
  console.log(`blocks: ${same} same, ${different} different, 0 skipped, ${trig} off by sine and cosine`);
  if (found.length) writeFileSync(`${OUT}/blocks.txt`, `${found.join("\n")}\n`);
  process.exit(failed || different > 0 ? 1 : 0);
}
