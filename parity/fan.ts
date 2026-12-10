// convertFan of the wrapper against web's fan/chart.ts official + encodePhc, from coo/ after `zig build wasm`:
// bun parity/fan.ts [--sample|--all] [--from N --count M] [--fresh]
// the packages of parity/cache/pez/index.txt, each with its files then (--sample only) without has and file, both
// charts decoded by the wrapper and compared by value. TS and Lua are two ports, so this only reports (same, within
// one f32 step, different): it fails only when Zig refuses a chart the TS converts. what differs goes to
// parity/out/fan-ts/<id>.txt. packages are converted by child processes (--child), each leaving once it holds 1 GB
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { official } from "../../web/src/fan/chart";
import { decodePhc, encodePhc } from "../ts/phc";
import { convertFan } from "../ts/fan";
import { bytes as input, call, reset, string } from "../ts/wasm";
import { refs, sha } from "./ref";

// a .phc's chart and extras text as the wrapper decodes it: equal texts are equal charts, no tree needed
function decoded(phc: Uint8Array): string {
  reset();
  call("coo_phc_decode", ...input(phc));
  return `${string(0)}\0${string(1)}`;
}

const CACHE = "parity/cache/pez";
const OUT = "parity/out/fan-ts";
const args = process.argv.slice(2);
const all = args.includes("--all");
const option = (name: string, fallback: number) => {
  const at = args.indexOf(name);
  return at < 0 ? fallback : Number(args[at + 1]);
};

const optional = (path: string) => (existsSync(path) ? readFileSync(path) : undefined);

// what phira.ts unpacks of a cached .pez, without the offset official doesn't take
// bare: its manifest without has and file, as a site's package that gives no files
function pkg(id: string, bare: boolean) {
  const dir = `${CACHE}/${id}`;
  const extra = optional(`${dir}/extra.json`);
  const got = {
    info: JSON.parse(readFileSync(`${dir}/info.json`, "utf8")) as Record<string, unknown>,
    extra: extra && new TextDecoder().decode(extra),
  };
  if (bare) return got;
  const names = new Set(readFileSync(`${dir}/names.txt`, "utf8").split("\n").filter(Boolean));
  return { ...got, file: (name: string) => optional(`${dir}/files/${name}`), has: (name: string) => names.has(name) };
}

// one f32 step apart: the two ports round some value on either side of a tie
function near(a: number, b: number) {
  const f = new Float32Array([a, b]);
  const i = new Int32Array(f.buffer);
  return Math.abs(i[0]! - i[1]!) <= 1;
}

/** "same", "near" or where a and b first differ */
function compare(a: unknown, b: unknown, path: string, state: { near: boolean }): string | undefined {
  if (typeof a === "number" && typeof b === "number") {
    if (Object.is(a, b) || a === b) return;
    if (near(a, b)) {
      state.near = true;
      return;
    }
    return `${path}: ts ${a}, zig ${b}`;
  }
  if (typeof a !== typeof b || Array.isArray(a) !== Array.isArray(b)) return `${path}: ts ${typeof a}, zig ${typeof b}`;
  if (!a || typeof a !== "object") return a === b ? undefined : `${path}: ts ${a}, zig ${b}`;
  const x = a as Record<string, unknown>;
  const y = b as Record<string, unknown>;
  for (const key of new Set([...Object.keys(x), ...Object.keys(y)])) {
    const found = compare(x[key], y[key], `${path}.${key}`, state);
    if (found) return found;
  }
}

// one package with or without its files, in a child: what TS leaves behind is collected later the bigger the wasm
// memory is, so a long run reached gigabytes. gives the outcome, its detail, what the cache keeps of it and whether
// the cache gave it. the cache keeps the digest of a chart's text found the same, or near (zig's)
type Outcome = [keyof typeof counts, string, string?, boolean?];
function one(id: string, bare: boolean, known?: string): Outcome {
  const bytes = readFileSync(`${CACHE}/${id}/chart`);
  let zig: Uint8Array | undefined;
  let why = "";
  try {
    zig = convertFan(bytes, pkg(id, bare)).phc;
  } catch (e) {
    why = (e as Error).message;
  }
  const text = zig && decoded(zig);
  const [kind, sum] = known?.split(" ") ?? [];
  if (text !== undefined && sum && sha(text) === sum) return [kind as keyof typeof counts, "", undefined, true];
  let ts: Uint8Array | undefined;
  try {
    ts = encodePhc(official(bytes, pkg(id, bare)));
  } catch {}
  if (!ts) return ["ts refuses", "", "ts refuses"];
  if (!zig) return ["zig refuses", why];
  const state = { near: false };
  // two decoded trees of a large chart take gigabytes: build them only when the texts differ
  const found = decoded(ts) === text ? undefined : compare(decodePhc(ts), decodePhc(zig), "", state);
  if (found) return ["different", found];
  const near = state.near ? "near" : "same";
  return [near, "", `${near} ${sha(text!)}`];
}

const counts = { same: 0, near: 0, different: 0, "ts refuses": 0, "zig refuses": 0 };
type Job = [id: string, bare: boolean, known?: string];
// a child takes jobs from stdin and prints the outcome of each, a line each, until it holds 1 GB
if (args.includes("--child")) {
  for (const [id, bare, known] of JSON.parse(await Bun.stdin.text()) as Job[]) {
    console.log(JSON.stringify(one(id, bare, known)));
    Bun.gc(true);
    if (process.memoryUsage().rss > 2 ** 30) break;
  }
  process.exit(0);
}

const ids = readFileSync(`${CACHE}/index.txt`, "utf8").split("\n").filter(Boolean).sort();
const want = Math.min(ids.length, Math.max(20, Math.ceil(ids.length / 20)));
const picked = all ? ids : Array.from({ length: want }, (_, i) => ids[Math.floor((i * ids.length) / want)]!);
const from = option("--from", 0);
const to = Math.min(picked.length, from + option("--count", Infinity));
const slice = args.includes("--from") || args.includes("--count") ? `${from}+${to - from}` : "";
const ref = refs("fan", ["../web/src/fan/chart.ts", "../web/src/player/phc.ts"], slice);

const refused: string[] = [];
mkdirSync(OUT, { recursive: true });
const jobs: Job[] = [];
const keys: string[] = [];
for (const id of picked.slice(from, to))
  // with --all, the packages without their files are left to --sample
  for (const bare of all ? [false] : [false, true]) {
    const name = bare ? `${id} without has and file` : id;
    const dir = `${CACHE}/${id}`;
    const read = [`${dir}/chart`, `${dir}/info.json`, `${dir}/extra.json`, ...(bare ? [] : [`${dir}/names.txt`])];
    const key = ref.key(name, ...read.filter((path) => existsSync(path)));
    const known = ref.get(key);
    // a package the ts refuses is refused for good: coo has nothing to compare
    if (known === "ts refuses") {
      ref.hits++;
      counts["ts refuses"]++;
    } else {
      jobs.push([id, bare, known]);
      keys.push(key);
    }
  }
let done = 0;
while (done < jobs.length) {
  const rest = jobs.slice(done);
  const run = Bun.spawnSync(["bun", import.meta.path, "--child"], {
    stdin: Buffer.from(JSON.stringify(rest)),
    stderr: "inherit",
  });
  const lines = run.stdout.toString().split("\n").filter(Boolean);
  if (!run.success || !lines.length) throw new Error(`${rest[lines.length]![0]}: the child exited with ${run.exitCode}`);
  for (const line of lines) {
    const [id, bare] = jobs[done]!;
    const key = keys[done]!;
    const name = bare ? `${id} without has and file` : id;
    const [kind, detail, put, cached] = JSON.parse(line) as Outcome;
    counts[kind]++;
    if (cached) ref.hits++;
    if (put) ref.put(key, put);
    if (kind === "zig refuses") refused.push(`${name}: ${detail}`);
    if (kind === "different") writeFileSync(`${OUT}/${name.replaceAll(" ", "-")}.txt`, `${detail}\n`);
    if (++done % 20 === 0) console.error(`${done}/${jobs.length} ${id}`);
  }
}
console.log(Object.entries(counts).map(([k, v]) => `${k} ${v}`).join(", "));
for (const line of refused) console.log(`zig refuses ${line}`);
ref.report();
process.exit(refused.length ? 1 : 0);
