// bun reads coo.wasm from disk: next to the server in a release (its cwd), else where `zig build wasm` put it
import { existsSync, readFileSync } from "node:fs";

export const source: Promise<Response> | Uint8Array = readFileSync(
  existsSync("./coo.wasm") ? "./coo.wasm" : new URL("../zig-out/bin/coo.wasm", import.meta.url),
);
