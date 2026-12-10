// ts/replay.ts against web/src/pigeon.ts, from coo/ after `zig build wasm`: bun parity/replay.ts [--sample|--all]
// the uploads of ../replay-analysis/replays (signed), the seeded ones of ../web/data/replays and the device plays
// under ../saves: replayHeader and decodeReplay give the same values, and what encodeReplay writes of them reads
// back as what pigeon.ts's encodeReplay writes does
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import * as old from "../../web/src/pigeon";
import * as coo from "../ts/replay";
import { digest, refs } from "./ref";

const OUT = "parity/out/replay";
const all = process.argv.includes("--all");
const ref = refs("replay", ["../web/src/pigeon.ts"]);

// where a and b first differ, numbers by Object.is so that NaN is itself and -0 is not 0
function differ(a: unknown, b: unknown, path: string): string | undefined {
  if (typeof a !== "object" || typeof b !== "object" || !a || !b)
    return Object.is(a, b) ? undefined : `${path}: ${String(a)} against ${String(b)}`;
  const keys = new Set([...Object.keys(a), ...Object.keys(b)]);
  if (Array.isArray(a) && Array.isArray(b) && a.length !== b.length)
    return `${path}: ${a.length} against ${b.length} items`;
  for (const key of keys) {
    const found = differ(
      (a as Record<string, unknown>)[key],
      (b as Record<string, unknown>)[key],
      `${path}.${key}`,
    );
    if (found) return found;
  }
}

function attempt<T>(run: () => T): { value?: T; error?: string } {
  try {
    return { value: run() };
  } catch (error) {
    return { error: String(error) };
  }
}

// the seeder's frames are on whole pixels: only those are encoded, as pigeon.ts's encoder supposes
const whole = (frames: coo.ReplayFrame[]) =>
  frames.every((frame) => frame.touches.every((touch) => Number.isInteger(touch.x) && Number.isInteger(touch.y)));

// what coo gives of a file: decoded, its header alone and its frames encoded then decoded, as digests
function digests(data: Uint8Array, signed: boolean): string {
  const read = attempt(() => coo.decodeReplay(data, signed));
  if (!read.value) return "fails";
  const { header, frames } = read.value;
  const encoded = whole(frames) ? digest(coo.decodeReplay(coo.encodeReplay(header, frames)), true) : "-";
  return `${digest(read.value, true)} ${digest(coo.replayHeader(data), true)} ${encoded}`;
}

function check(data: Uint8Array, signed: boolean, key: string): string | undefined {
  const known = ref.get(key);
  if (known && attempt(() => digests(data, signed)).value === known) return void ref.hits++;
  const was = attempt(() => old.decodeReplay(data, signed));
  const is = attempt(() => coo.decodeReplay(data, signed));
  if (!was.value || !is.value) {
    if (was.value || is.value) return `pigeon.ts ${was.error ?? "reads it"}, coo ${is.error ?? "reads it"}`;
    return void ref.put(key, "fails");
  }
  const header = old.replayHeader(data);
  const found = differ(was.value, is.value, "decoded") ?? differ(header, coo.replayHeader(data), "header alone");
  if (found) return found;
  let encoded = "-";
  if (whole(was.value.frames)) {
    const wrote = attempt(() => coo.decodeReplay(coo.encodeReplay(was.value!.header, was.value!.frames)));
    if (!wrote.value) return `encodeReplay: ${wrote.error}`;
    const back = old.decodeReplay(old.encodeReplay(was.value.header, was.value.frames));
    const differs = differ(back, wrote.value, "encoded");
    if (differs) return differs;
    encoded = digest(back, true);
  }
  ref.put(key, `${digest(was.value, true)} ${digest(header, true)} ${encoded}`);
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

let failed = false;
for (const [name, dir, signed] of [
  ["uploads", "../replay-analysis/replays", true],
  ["seeded", "../web/data/replays", false],
  ["plays", "../saves", false],
] as const) {
  let same = 0;
  let different = 0;
  for (const path of sample(walk(dir))) {
    const found = check(new Uint8Array(readFileSync(path)), signed, ref.key(`${name} ${path}`, path));
    if (!found) {
      same++;
      continue;
    }
    different++;
    mkdirSync(OUT, { recursive: true });
    writeFileSync(
      `${OUT}/${path.replace(/^\.\.\//, "").replaceAll("/", "_")}.ts.txt`,
      `${found}\n`,
    );
  }
  console.log(`${name}: ${same} same, ${different} different, 0 skipped`);
  failed ||= different > 0;
}
ref.report();
// json would make -0 into 0 and the infinities into NaN: the header's floats keep their bits both ways
const odd: coo.ReplayHeader = {
  ...coo.NO_TALLY,
  version: 8,
  id: "a",
  difficulty: "IN",
  width: 1,
  height: 1,
  date: 0,
  accuracy: -0,
  duration: Infinity,
  game: 0,
  phigrospp: "",
  device: "",
  os: "",
  refresh: -Infinity,
  fps: 0,
  offset: -0,
  files: "",
  dpi: -Infinity,
  mirror: 0,
  challenge: 0,
  mods: 0,
  seed: 0,
  site: "",
  chart: "",
  hash: "",
  skin: "",
};
const kept = attempt(() => coo.replayHeader(coo.encodeReplay(odd, [])));
const lost =
  kept.error ??
  (["accuracy", "duration", "refresh", "offset", "dpi"] as const)
    .map((name) => differ(odd[name], kept.value?.[name], `header.${name}`))
    .find(Boolean);
console.log(`floats: ${lost ?? "kept"}`);
failed ||= lost !== undefined;
process.exit(failed ? 1 : 0);
