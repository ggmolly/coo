import type { RawChart } from "./types";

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
export const validMods = (mods: number, challenge: number): boolean => {
  throw new Error("unported");
};

export const activeMods = (mods: number) => MODS.filter(([bit]) => mods & bit);

export function multiplierOf(mods: number): number {
  throw new Error("unported");
}

// rounded like the game. the grade stays the score's
export function totalOf(score: number, mods: number): number {
  throw new Error("unported");
}

const seconds = (...windows: number[]) => windows.map(Math.fround) as [number, number, number];
// perfect, good and bad windows in seconds
export const WINDOWS = seconds(0.08, 0.18, 0.22);
export const windowsOf = (mods: number): [number, number, number] => {
  throw new Error("unported");
};

export const rateOf = (mods: number): number => {
  throw new Error("unported");
};

// mulberry32, like the game's
export function random(seed: number): () => number {
  throw new Error("unported");
}

// Random moves every note of a .phc between -7.5 and 7.5 by whole lanes. the game shuffles after mirroring the
// chart but the judge mirrors after this
export function modChart(phc: Uint8Array, mods: number, seed: number, mirror: boolean): RawChart {
  throw new Error("unported");
}

export const clamp = (x: number) => Math.max(0, Math.min(1, x));

// `d` is in screen heights from the line (a hold's head, 0 once held). Flashlight's range shrinks as the combo grows
export function noteAlpha(mods: number, d: number, combo: number): number {
  throw new Error("unported");
}
