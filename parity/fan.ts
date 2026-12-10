// convertFan of the wrapper against web's fan/chart.ts official + encodePhc, from coo/ after `zig build wasm`:
// bun parity/fan.ts [--sample|--all] [--from N --count M]
// the packages of parity/cache/pez/index.txt, each with its files then without has and file, both charts decoded
// by the wrapper and compared by value. TS and Lua are two ports, so this only reports (same, within one f32 step,
// different): it fails only when Zig refuses a chart the TS converts. what differs goes to parity/out/fan-ts/<id>.txt.
// each package is converted by a process of its own (--one <id> full|bare), which keeps each under 2 GB
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { official } from "../../web/src/fan/chart";
import { decodePhc, encodePhc } from "../ts/phc";
import { convertFan } from "../ts/fan";
import { bytes as input, call, reset, string } from "../ts/wasm";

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

// one package with or without its files, in a process of its own: what TS leaves behind is collected later the
// bigger the wasm memory is, so a long run reached gigabytes. prints the outcome and its detail
function one(id: string, bare: boolean): [keyof typeof counts, string] {
  const bytes = readFileSync(`${CACHE}/${id}/chart`);
  let ts: Uint8Array | undefined;
  let zig: Uint8Array | undefined;
  try {
    ts = encodePhc(official(bytes, pkg(id, bare)));
  } catch {}
  try {
    zig = convertFan(bytes, pkg(id, bare)).phc;
  } catch (e) {
    if (ts) return ["zig refuses", (e as Error).message];
  }
  if (!ts) return ["ts refuses", ""];
  const state = { near: false };
  // two decoded trees of a large chart take gigabytes: build them only when the texts differ
  const found = decoded(ts) === decoded(zig!) ? undefined : compare(decodePhc(ts), decodePhc(zig!), "", state);
  return found ? ["different", found] : [state.near ? "near" : "same", ""];
}

const counts = { same: 0, near: 0, different: 0, "ts refuses": 0, "zig refuses": 0 };
const child = args.indexOf("--one");
if (child >= 0) {
  console.log(JSON.stringify(one(args[child + 1]!, args[child + 2] === "bare")));
  process.exit(0);
}

const ids = readFileSync(`${CACHE}/index.txt`, "utf8").split("\n").filter(Boolean).sort();
const want = Math.min(ids.length, Math.max(20, Math.ceil(ids.length / 20)));
const picked = all ? ids : Array.from({ length: want }, (_, i) => ids[Math.floor((i * ids.length) / want)]!);
const from = option("--from", 0);
const to = Math.min(picked.length, from + option("--count", Infinity));

const refused: string[] = [];
mkdirSync(OUT, { recursive: true });
for (let i = from; i < to; i++) {
  const id = picked[i]!;
  for (const bare of [false, true]) {
    const name = bare ? `${id} without has and file` : id;
    const run = Bun.spawnSync(["bun", import.meta.path, "--one", id, bare ? "bare" : "full"], { stderr: "inherit" });
    if (!run.success) throw new Error(`${name}: the child exited with ${run.exitCode}`);
    const [kind, detail] = JSON.parse(run.stdout.toString()) as [keyof typeof counts, string];
    counts[kind]++;
    if (kind === "zig refuses") refused.push(`${name}: ${detail}`);
    if (kind === "different") writeFileSync(`${OUT}/${name.replaceAll(" ", "-")}.txt`, `${detail}\n`);
  }
  if ((i - from + 1) % 10 === 0) console.error(`${i - from + 1}/${to - from} ${id}`);
}
console.log(Object.entries(counts).map(([k, v]) => `${k} ${v}`).join(", "));
for (const line of refused) console.log(`zig refuses ${line}`);
process.exit(refused.length ? 1 : 0);
