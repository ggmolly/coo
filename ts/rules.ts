import { readChart } from "./phc";
import type { RawChart } from "./types";
import { bytes, call, drop, keep, reset, view, wasm } from "./wasm";

// must agree with mod/phigrospp/lua/modifiers.lua on every rule. bits are osu!'s values
// [bit, acronym, name, percent of the score it gives, kind: 0 easier, 1 harder, 2 neither]
export const MODS = [
  [2, "EZ", "Easy", 50, 0],
  [16, "HR", "Hard Rock", 106, 1],
  [256, "HT", "Half Time", 30, 0],
  [512, "NC", "Nightcore", 112, 1],
  [8, "HD", "Hidden", 106, 1],
  [1024, "FL", "Flashlight", 112, 1],
  [32, "SD", "Sudden Death", 100, 1],
  [16384, "PF", "Perfect", 100, 1],
  [2097152, "RD", "Random", 100, 2],
] as const;
export type ModId = (typeof MODS)[number][1];
export const Mod = Object.fromEntries(MODS.map(([bit, id]) => [id, bit])) as Record<ModId, number>;

// known, no pair of opposites, none in challenge mode
export const validMods = (mods: number, challenge: number): boolean => !!wasm.coo_rules_valid(mods, challenge);

export const activeMods = (mods: number) => MODS.filter(([bit]) => mods & bit);

export const multiplierOf = (mods: number): number => wasm.coo_rules_multiplier(mods);

// rounded like the game. the grade stays the score's
export const totalOf = (score: number, mods: number): number => wasm.coo_rules_total(score, mods);

// perfect, good and bad windows in seconds
export const windowsOf = (mods: number) =>
  [0, 1, 2].map((i) => wasm.coo_rules_window(mods, i)) as [number, number, number];
export const WINDOWS = windowsOf(0);

export const rateOf = (mods: number): number => wasm.coo_rules_rate(mods);

// the generator's state is 4 bytes of the wasm's, dropped once the function is collected
const kept = new FinalizationRegistry<number>((ptr) => drop(ptr, 4));

// mulberry32, like the game's
export function random(seed: number): () => number {
  const [ptr] = keep(new Uint8Array(new Uint32Array([seed]).buffer));
  const next = () => wasm.coo_rules_random(ptr) >>> 0;
  kept.register(next, ptr);
  return next;
}

// Random moves every note of a .phc between -7.5 and 7.5 by whole lanes. the game shuffles after mirroring the
// chart but the judge mirrors after this
export function modChart(phc: Uint8Array, mods: number, seed: number, mirror: boolean): RawChart {
  reset();
  call("coo_rules_chart", ...bytes(phc), mods, seed, +mirror);
  return readChart();
}

export const clamp = (x: number) => Math.max(0, Math.min(1, x));

// `d` is in screen heights from the line (a hold's head, 0 once held). Flashlight's range shrinks as the combo grows
export const noteAlpha = (mods: number, d: number, combo: number): number => wasm.coo_rules_alpha(mods, d, combo);
