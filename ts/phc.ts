import type { RawChart } from "./types";

/** the chart of a .phc file, with its block areas and extras when it has them */
export function decodePhc(data: Uint8Array): RawChart {
  throw new Error("unported");
}

export function encodePhc(raw: RawChart): Uint8Array {
  throw new Error("unported");
}
