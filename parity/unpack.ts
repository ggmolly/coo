// every .pez of the corpus as parity/cache/pez/<id>/: `chart` (its bytes untouched), `info.json` (the manifest
// phira.lua builds), `extra.json`, `names.txt` (the package's paths) and `files/` (what rpe's pkg.file is asked for).
// from coo/: bun parity/unpack.ts [corpus]
import { mkdirSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { files, paths } from "../../web/server/pez";

const CORPUS = process.argv[2] ?? join(homedir(), "Documents/chartreux/data/fan/pez");
const OUT = "parity/cache/pez";
const LIMIT = 1 << 30;
const WORKERS = 6;

// texts are kept as bytes (latin1), as lua reads them
const text = (data: Uint8Array) => Buffer.from(data).toString("latin1");
const bytes = (s: string) => Buffer.from(s, "latin1");

const TXT: Record<string, string> = {
  Chart: "chart",
  Music: "music",
  Song: "music",
  Image: "illustration",
  Picture: "illustration",
  AspectRatio: "aspectRatio",
  BackgroundDim: "backgroundDim",
};
const ESCAPES: Record<string, string> = { n: "\n", r: "\r", t: "\t", "0": "\0" };
const HEX: Record<string, number> = { x: 2, u: 4, U: 8 };
const SPACE = "[ \\t\\n\\v\\f\\r]";
const trim = (s: string) => s.replace(new RegExp(`^${SPACE}*`), "").replace(new RegExp(`${SPACE}*$`), "");

// lua's utf8.char: up to 6 bytes, surrogates as they come
function utf8(code: number) {
  if (code > 0x7fffffff) throw new Error("value out of range");
  if (code < 0x80) return String.fromCharCode(code);
  const tail: number[] = [];
  let first = 0x3f;
  do {
    tail.unshift(0x80 | (code & 0x3f));
    code = Math.floor(code / 64);
    first >>= 1;
  } while (code > first);
  return String.fromCharCode(((~first << 1) & 0xff) | code, ...tail);
}

// phira.lua's scalar, statement for statement
function scalar(v: string): string | undefined {
  const q = v[0];
  if (q !== '"' && q !== "'") {
    v = v.replace(/^#.*/s, "").replace(new RegExp(`${SPACE}+#.*$`, "s"), "");
    if (/^[[{|>&*!%@`]/.test(v) || v === "" || v === "~" || v.toLowerCase() === "null") return;
    return v;
  }
  let out = "";
  let i = 1;
  for (;;) {
    let c = v[i] ?? "";
    if (c === "") return;
    if (c === q && (q === '"' || v[i + 1] !== "'")) break;
    if (c === "'") i++;
    else if (c === "\\" && q === '"') {
      const e = v[i + 1] ?? "";
      const n = HEX[e];
      if (n) {
        const digits = v.slice(i + 2, i + 2 + n);
        if (!/^[0-9a-fA-F]+$/.test(digits)) return;
        c = utf8(Number.parseInt(digits, 16));
      } else c = ESCAPES[e] ?? e;
      i += 1 + (n ?? 0);
    }
    out += c;
    i++;
  }
  const rest = v.slice(i + 1);
  if (new RegExp(`^${SPACE}*$`).test(rest) || new RegExp(`^${SPACE}+#`).test(rest)) return out;
}

// net.lua's encode of a table of strings
const quote = (s: string) =>
  `"${s.replace(/[\x00-\x1f\x7f"\\]/g, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, "0")}`)}"`;

/** phira.lua's manifest: the json text of what it builds, and the chart's path */
function manifest(pez: Uint8Array): { json: Uint8Array; chart: unknown } {
  const { "info.yml": raw, "info.txt": txt } = files(pez, ["info.yml", "info.txt"], LIMIT);
  const yml = raw && text(raw).replace(/^\xef\xbb\xbf/, "");
  // a json manifest is kept as it is: both references parse it themselves
  if (yml !== undefined && new RegExp(`^${SPACE}*{`).test(yml))
    return { json: bytes(yml), chart: JSON.parse(bytes(yml).toString("utf8")).chart };
  if (yml === undefined && !txt) throw new Error("its .pez has no info.yml");
  const info: Record<string, string> = {};
  for (const line of (yml ?? text(txt!)).split(/[\r\n]+/)) {
    if (yml !== undefined) {
      const m = /^([0-9A-Za-z_]+)[ \t\n\v\f\r]*:(.*)$/s.exec(line);
      if (!m || !(m[2] === "" || new RegExp(`^${SPACE}`).test(m[2]!))) continue;
      const value = scalar(trim(m[2]!));
      if (value === undefined) delete info[m[1]!];
      else info[m[1]!] = value;
    } else {
      const at = line.indexOf(": ");
      const key = at < 0 ? undefined : TXT[trim(line.slice(0, at))];
      if (key) info[key] = line.slice(at + 2);
    }
  }
  const json = `{${Object.entries(info)
    .map(([key, value]) => `${quote(key)}:${quote(value)}`)
    .join(",")}}`;
  return { json: bytes(json), chart: info.chart === undefined ? undefined : bytes(info.chart).toString("utf8") };
}

// the textures rpe reads the length of: those of the lines with gifEvents
function gifs(chart: Uint8Array): string[] {
  if (!text(chart).includes("gifEvents")) return [];
  try {
    const lines = JSON.parse(Buffer.from(chart).toString("utf8").replace(/^\ufeff/, "")).judgeLineList;
    return (lines as { Texture?: unknown; extended?: { gifEvents?: unknown } }[]).flatMap((l) =>
      l.extended?.gifEvents != null && typeof l.Texture === "string" ? [l.Texture] : [],
    );
  } catch {
    return [];
  }
}

async function unpack(id: string) {
  const pez = new Uint8Array(await Bun.file(join(CORPUS, `${id}.pez`)).arrayBuffer());
  const info = manifest(pez);
  if (typeof info.chart !== "string") throw new Error("its manifest names no chart");
  const named = files(pez, [info.chart, "extra.json"], LIMIT);
  const chart = named[info.chart];
  if (!chart) throw new Error("its .pez has no chart");
  const names = [...paths(pez)];
  const dir = join(OUT, id);
  rmSync(dir, { recursive: true, force: true });
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "chart"), chart);
  writeFileSync(join(dir, "info.json"), info.json);
  if (named["extra.json"]) writeFileSync(join(dir, "extra.json"), named["extra.json"]);
  writeFileSync(join(dir, "names.txt"), names.map((name) => `${name}\n`).join(""));
  const wanted = gifs(chart).filter((name) => !name.split("/").includes(".."));
  for (const [name, data] of Object.entries(wanted.length ? files(pez, wanted, LIMIT) : {})) {
    mkdirSync(dirname(join(dir, "files", name)), { recursive: true });
    writeFileSync(join(dir, "files", name), data);
  }
}

const ids = readdirSync(CORPUS)
  .filter((name) => name.endsWith(".pez"))
  .map((name) => name.slice(0, -4))
  .sort();

const shard = process.argv[3];
if (shard === undefined) {
  mkdirSync(OUT, { recursive: true });
  const jobs = Array.from({ length: WORKERS }, (_, k) =>
    Bun.spawn(["bun", import.meta.path, CORPUS, String(k)], { stdout: "pipe", stderr: "inherit" }),
  );
  // a worker prints one line per package it could not read
  const failed = (await Promise.all(jobs.map((job) => new Response(job.stdout).text()))).join("").split("\n").filter(Boolean).sort();
  const unreadable = new Set(failed.map((line) => line.split("\t")[0]));
  const read = ids.filter((id) => !unreadable.has(id));
  writeFileSync(join(OUT, "index.txt"), read.map((id) => `${id}\n`).join(""));
  writeFileSync(join(OUT, "unreadable.txt"), failed.map((line) => `${line}\n`).join(""));
  // what the benches convert: the 200 largest charts, the largest first
  const size = new Map(read.map((id) => [id, statSync(join(OUT, id, "chart")).size]));
  const largest = read.toSorted((a, b) => size.get(b)! - size.get(a)! || (a < b ? -1 : 1)).slice(0, 200);
  writeFileSync(join(OUT, "largest.txt"), largest.map((id) => `${id}\n`).join(""));
  console.log(`${read.length} unpacked, ${failed.length} unreadable`);
} else {
  for (let i = Number(shard); i < ids.length; i += WORKERS) {
    try {
      await unpack(ids[i]!);
    } catch (error) {
      console.log(`${ids[i]}\t${String((error as Error).message).replace(/\s+/g, " ")}`);
    }
  }
}
