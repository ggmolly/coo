// the old code timed on the inputs of bench/bench.zig, written once to bench/baseline.json. from coo/, after
// `zig build parity`: bun parity/bench.ts [row…] (every row without one, else those, the others kept as they are)
// `judge` is timed here (only the site judges a replay), every other row by parity/bench.lua in plua.
// bytes is the most heapUsed grew to over the row, read after each input
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { createJudge } from "../../web/src/judge";
import { modChart } from "../../web/src/modifiers";
import { decodeReplay, replayHeader } from "../../web/src/pigeon";
import { decodePhc } from "../../web/src/player/phc";

const ROUNDS = 5;
const UPLOADS = "../replay-analysis/replays";
const CHARTS = "../chart-codec/encoded";

type Row = { ms: number; bytes: number; by: "lua" | "ts" | "c" };
const OUT = "bench/baseline.json";
const ORDER = ["phc.decode", "phc.encode", "replay.decode", "replay.encode", "fan.convert", "judge", "editor.bake", "editor.apply"];
const wanted = process.argv.length > 2 ? process.argv.slice(2) : ORDER;
const rows: Record<string, Row> = {};

if (wanted.includes("judge")) {
  // the first 100 uploads by name, each with the chart its header names (a song's id ends in ".0", its folder not)
  const names = readdirSync(UPLOADS)
    .filter((name) => name.endsWith(".pigeon"))
    .map((name) => Buffer.from(name))
    .sort(Buffer.compare)
    .slice(0, 100);
  const uploads = names.map((name) => {
    const play = new Uint8Array(readFileSync(`${UPLOADS}/${name}`));
    const head = replayHeader(play);
    const chart = new Uint8Array(readFileSync(`${CHARTS}/${head.id.replace(/\.[^.]*$/, "")}/${head.difficulty}.phc`));
    return { play, chart };
  });

  let best = Infinity;
  let bytes = 0;
  for (let round = 0; round < ROUNDS; round++) {
    Bun.gc(true);
    const held = process.memoryUsage().heapUsed;
    let peak = held;
    const start = performance.now();
    for (const { play, chart } of uploads) {
      const { header, frames } = decodeReplay(play, true);
      const judging = createJudge(modChart(decodePhc(chart), header.mods, header.seed, header.mirror === 1), header);
      judging.feed(frames);
      if (judging.result.hits.length < 0) throw new Error("unreachable");
      peak = Math.max(peak, process.memoryUsage().heapUsed);
    }
    best = Math.min(best, performance.now() - start);
    bytes = Math.max(bytes, peak - held);
  }
  rows.judge = { ms: Number(best.toFixed(3)), bytes, by: "ts" };
}

const lua = wanted.filter((row) => row !== "judge");
if (lua.length) {
  const plua = Bun.spawnSync(["zig-out/bin/plua", "parity/bench.lua", ...lua], { stderr: "inherit" });
  if (plua.exitCode !== 0) throw new Error("parity/bench.lua failed");
  for (const line of plua.stdout.toString().trim().split("\n")) {
    const [row, ms, size, by] = line.split(", ");
    rows[row!] = { ms: Number(ms), bytes: Number(size), by: by as Row["by"] };
  }
}

// read now, not before the minutes above: another run may have written its rows meanwhile
const all: Record<string, Row> = { ...(existsSync(OUT) ? JSON.parse(readFileSync(OUT, "utf8")) : {}), ...rows };
const kept = ORDER.filter((row) => all[row]).map((row) => [row, all[row]]);
writeFileSync(OUT, `${JSON.stringify(Object.fromEntries(kept), null, 2)}\n`);
console.log(rows);
