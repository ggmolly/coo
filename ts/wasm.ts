// coo.wasm, instantiated once at module load: every export of the wrapper stays synchronous
import { source } from "#coo-wasm";

type Exports = Record<string, (...args: number[]) => number> & { memory: WebAssembly.Memory };

const decoder = new TextDecoder();
const encoder = new TextEncoder();

/** what the wasm asks for during a call: the files of a fan package (`fan.ts` sets them around a conversion) */
export const host = {
  has: (_name: string): boolean => false,
  file: (_name: string): Uint8Array | undefined => undefined,
};

// pointers and lengths come as i32: past 2 GiB of memory they read negative, so `at` takes them as u32
const at = (ptr: number, len: number) => view().subarray(ptr >>> 0, (ptr >>> 0) + (len >>> 0));

const env = {
  coo_has: (ptr: number, len: number) => +host.has(decoder.decode(at(ptr, len))),
  coo_file: (ptr: number, len: number) => {
    const data = host.file(decoder.decode(at(ptr, len)));
    if (!data) return 0;
    wasm.coo_give(...bytes(data));
    return 1;
  },
  coo_random: (ptr: number, len: number) => void crypto.getRandomValues(at(ptr, len)),
};

const { instance } =
  source instanceof Promise
    ? await WebAssembly.instantiateStreaming(source, { env })
    : await WebAssembly.instantiate(source, { env });

export const wasm = instance.exports as Exports;
export const memory = wasm.memory;

let cached = new Uint8Array(memory.buffer);
/** the memory as bytes: made again when it grew, so never kept across a call */
export function view(): Uint8Array {
  if (cached.buffer !== memory.buffer) cached = new Uint8Array(memory.buffer);
  return cached;
}

/** frees what the last one-shot call took: the first thing every one-shot function does */
export function reset(): void {
  wasm.coo_reset();
}

// an empty input has no bytes to copy: its pointer is zig's dangling one, read as a negative i32
function place(data: Uint8Array, ptr: number): [number, number] {
  if (!data.length) return [0, 0];
  if (!ptr) throw new Error("out of memory");
  view().set(data, ptr >>> 0);
  return [ptr >>> 0, data.length];
}

/** copies an input into the call's memory: its pointer and length, the two arguments an export takes for it */
export function bytes(data: Uint8Array): [number, number] {
  return place(data, wasm.coo_alloc(data.length));
}

export function text(value: string): [number, number] {
  return bytes(encoder.encode(value));
}

/** room for `count` f64 in the call's memory, aligned so a Float64Array reads them */
export function floats(count: number): number {
  const ptr = wasm.coo_alloc(count * 8 + 7) >>> 0;
  if (!ptr) throw new Error("out of memory");
  return ptr + (-ptr & 7);
}

/**
 * JSON.stringify keeping -0 as -0.0, which base.json and phc read back. other numbers not finite are null as there,
 * the infinities 1e999 and -1e999 with `infinite`, or refused (malformed) with `finite`
 */
export function json(value: unknown, numbers: "null" | "infinite" | "finite" = "null"): string | undefined {
  if (typeof value === "number") {
    if (Object.is(value, -0)) return "-0.0";
    if (Number.isFinite(value)) return String(value);
    if (numbers === "finite") throw new Error("malformed");
    return numbers === "infinite" && !Number.isNaN(value) ? (value > 0 ? "1e999" : "-1e999") : "null";
  }
  if (Array.isArray(value)) return `[${value.map((item) => json(item, numbers) ?? "null").join(",")}]`;
  if (!value || typeof value !== "object") return JSON.stringify(value);
  const fields = Object.entries(value).flatMap(([key, item]) => {
    const written = json(item, numbers);
    return written === undefined ? [] : [`${JSON.stringify(key)}:${written}`];
  });
  return `{${fields.join(",")}}`;
}

/** an input that outlives the call, until `drop(ptr, len)` */
export function keep(data: Uint8Array): [number, number] {
  return place(data, wasm.coo_keep(data.length));
}

export function drop(ptr: number, len: number): void {
  wasm.coo_drop(ptr, len);
}

/** output slot `i` of the last call, a view of the memory: copy it (`slice`) to keep it past the next call */
export function slot(i: number): Uint8Array {
  return at(wasm.coo_out(i), wasm.coo_len(i));
}

export function string(i: number): string {
  return decoder.decode(slot(i));
}

/** calls a one-shot export, throwing the message it left when it failed */
export function call(name: string, ...args: number[]): void {
  if (wasm[name](...args)) throw new Error(string(0));
}
