import { bytes, call, reset, slot } from "./wasm";

/** how hard the chart of a .phc file is on the scale of the game's constants (0 to 20), from its notes alone */
export function difficultyOf(phc: Uint8Array): number {
  reset();
  call("coo_difficulty", ...bytes(phc));
  return new Float64Array(slot(0).slice().buffer)[0]!;
}
