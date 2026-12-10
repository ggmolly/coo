// convertFan of the wrapper against web's fan/chart.ts official + encodePhc, from coo/ after `zig build wasm`:
// bun parity/fan.ts [--sample|--all] [--from N --count M]
// the packages of parity/cache/pez/index.txt, each with its files then without has and file, both charts decoded
// by the wrapper and compared by value. TS and Lua are two ports, so this only reports (same, within one f32 step,
// different): it fails only when Zig refuses a chart the TS converts. what differs goes to parity/out/fan-ts/<id>.txt
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { official } from "../../web/src/fan/chart";
import { decodePhc, encodePhc } from "../ts/phc";
import { convertFan } from "../ts/fan";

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

const ids = readFileSync(`${CACHE}/index.txt`, "utf8").split("\n").filter(Boolean).sort();
const want = Math.min(ids.length, Math.max(20, Math.ceil(ids.length / 20)));
const picked = all ? ids : Array.from({ length: want }, (_, i) => ids[Math.floor((i * ids.length) / want)]!);
const from = option("--from", 0);
const to = Math.min(picked.length, from + option("--count", Infinity));

const counts = { same: 0, near: 0, different: 0, "ts refuses": 0, "zig refuses": 0 };
const refused: string[] = [];
mkdirSync(OUT, { recursive: true });
for (let i = from; i < to; i++) {
  const id = picked[i]!;
  const bytes = readFileSync(`${CACHE}/${id}/chart`);
  for (const bare of [false, true]) {
    const name = bare ? `${id} without has and file` : id;
    let ts: Uint8Array | undefined;
    let zig: Uint8Array | undefined;
    let why = "";
    try {
      ts = encodePhc(official(bytes, pkg(id, bare)));
    } catch {}
    try {
      zig = convertFan(bytes, pkg(id, bare)).phc;
    } catch (e) {
      why = (e as Error).message;
    }
    if (!ts || !zig) {
      if (ts) {
        counts["zig refuses"]++;
        refused.push(`${name}: ${why}`);
      } else counts["ts refuses"]++;
      continue;
    }
    const state = { near: false };
    const found = compare(decodePhc(ts), decodePhc(zig), "", state);
    if (found) {
      counts.different++;
      writeFileSync(`${OUT}/${name.replaceAll(" ", "-")}.txt`, `${found}\n`);
    } else counts[state.near ? "near" : "same"]++;
  }
  if ((i - from + 1) % 10 === 0) console.error(`${i - from + 1}/${to - from} ${id}`);
}
console.log(Object.entries(counts).map(([k, v]) => `${k} ${v}`).join(", "));
for (const line of refused) console.log(`zig refuses ${line}`);
process.exit(refused.length ? 1 : 0);
