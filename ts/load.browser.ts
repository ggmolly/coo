// the browser streams coo.wasm as its own asset
import url from "../zig-out/bin/coo.wasm?url";

export const source: Promise<Response> | Uint8Array = fetch(url);
