// the reference cache of the ts scripts: the old side's result of a case is a constant, so a run keeps its sha256 in
// parity/cache/ref/<script>.ts[.<slice>].tsv and later runs compare the new side to it. --fresh ignores and rewrites it
import { appendFileSync, mkdirSync, readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";

const DIR = "parity/cache/ref";
const fresh = process.argv.includes("--fresh");

export const sha = (data: string | Uint8Array) => new Bun.CryptoHasher("sha256").update(data).digest("hex");

const buffer = new Uint8Array(1 << 16);
const view = new DataView(buffer.buffer);
const encoder = new TextEncoder();
// the keys of an object of each shape met, sorted and encoded as text() writes them
const shapes = new Map<string, (readonly [string, Uint8Array])[]>();

/**
 * the sha256 of a value, equal only for values every differ of the scripts finds equal: numbers by their bits (all
 * NaN one), keys sorted. loose drops keys holding undefined, for the differs that take them as missing
 */
export function digest(value: unknown, loose = false): string {
  const hasher = new Bun.CryptoHasher("sha256");
  let at = 0;
  const room = (n: number) => {
    if (at + n <= buffer.length) return;
    hasher.update(buffer.subarray(0, at));
    at = 0;
  };
  const tag = (byte: number) => {
    room(1);
    buffer[at++] = byte;
  };
  // a string as its length then its utf-8 bytes
  const text = (s: string) => {
    room(4 + s.length * 3);
    if (4 + s.length * 3 > buffer.length) {
      const bytes = encoder.encode(s);
      view.setUint32(at, bytes.length);
      hasher.update(buffer.subarray(0, at + 4));
      hasher.update(bytes);
      at = 0;
      return;
    }
    const { written } = encoder.encodeInto(s, buffer.subarray(at + 4));
    view.setUint32(at, written);
    at += 4 + written;
  };
  const walk = (v: unknown) => {
    if (typeof v === "number") {
      room(9);
      buffer[at] = 1;
      view.setFloat64(at + 1, Number.isNaN(v) ? NaN : v);
      at += 9;
    } else if (typeof v === "string") {
      tag(2);
      text(v);
    } else if (typeof v === "bigint") {
      tag(3);
      text(String(v));
    } else if (!v || typeof v !== "object") {
      tag(4);
      text(String(v));
    } else if (Array.isArray(v) || ArrayBuffer.isView(v)) {
      const list = v as unknown as ArrayLike<unknown>;
      tag(Array.isArray(v) ? 5 : 6);
      for (let i = 0; i < list.length; i++) walk(list[i]);
      tag(7);
    } else {
      tag(8);
      const fields = v as Record<string, unknown>;
      const names = Object.keys(fields);
      // objects used as maps have keys of their own: only small shapes are kept
      const shape = names.length <= 16 ? names.join("\0") : "";
      let sorted = shape ? shapes.get(shape) : undefined;
      if (!sorted) {
        sorted = names.sort().map((name) => {
          const bytes = encoder.encode(name);
          const out = new Uint8Array(4 + bytes.length);
          new DataView(out.buffer).setUint32(0, bytes.length);
          out.set(bytes, 4);
          return [name, out] as const;
        });
        if (shape) shapes.set(shape, sorted);
      }
      for (const [name, bytes] of sorted) {
        if (loose && fields[name] === undefined) continue;
        room(bytes.length);
        buffer.set(bytes, at);
        at += bytes.length;
        walk(fields[name]);
      }
      tag(7);
    }
  };
  walk(value);
  hasher.update(buffer.subarray(0, at));
  return hasher.digest("hex");
}

// the old side's files: the entries and every file they import, transitively
function sources(entries: string[]): string {
  const ts = new Bun.Transpiler({ loader: "ts" });
  const tsx = new Bun.Transpiler({ loader: "tsx" });
  const seen = new Set<string>();
  const stack = entries.map((path) => Bun.resolveSync(path, process.cwd()));
  while (stack.length) {
    const path = stack.pop()!;
    if (seen.has(path)) continue;
    seen.add(path);
    if (!path.startsWith("/") || !/\.[cm]?[jt]sx?$/.test(path)) continue;
    for (const { path: spec } of (path.endsWith("x") ? tsx : ts).scanImports(readFileSync(path, "utf8")))
      stack.push(Bun.resolveSync(spec, dirname(path)));
  }
  const files = [...seen].filter((path) => path.startsWith("/")).sort();
  return sha(files.map((path) => `${path}\0${sha(readFileSync(path))}`).join("\n"));
}

export interface Refs {
  /** cases resolved from the cache, the old side never run */
  hits: number;
  /** a case and the files it reads: an edit of one or of the old side misses */
  key(id: string, ...paths: string[]): string;
  get(key: string): string | undefined;
  put(key: string, value: string): void;
  report(): void;
}

/** the cache of a script, whose old side loads the entries (paths from coo/). a slice is its own file */
export function refs(script: string, entries: string[], slice = ""): Refs {
  mkdirSync(DIR, { recursive: true });
  const own = `${script}.ts${slice && `.${slice}`}.tsv`;
  const source = sources(entries);
  const table = new Map<string, string>();
  if (fresh) writeFileSync(`${DIR}/${own}`, "");
  else {
    // its own file last: its lines are the newest
    const names = readdirSync(DIR).filter((name) => name.startsWith(`${script}.ts.`) && name.endsWith(".tsv"));
    for (const name of names.sort((a, b) => +(a === own) - +(b === own)))
      for (const line of readFileSync(`${DIR}/${name}`, "utf8").split("\n")) {
        const tab = line.lastIndexOf("\t");
        if (tab > 0) table.set(line.slice(0, tab), line.slice(tab + 1));
      }
  }
  return {
    hits: 0,
    key(id, ...paths) {
      const stamps = paths.map((path) => {
        const { size, mtimeMs } = statSync(path);
        return `${size}:${mtimeMs}`;
      });
      return [id, ...stamps, source].join("\t");
    },
    get: (key) => table.get(key),
    put(key, value) {
      if (table.get(key) === value) return;
      table.set(key, value);
      appendFileSync(`${DIR}/${own}`, `${key}\t${value}\n`);
    },
    report() {
      console.log(`${this.hits} references from the cache`);
    },
  };
}
