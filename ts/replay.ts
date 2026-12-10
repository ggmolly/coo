// a replay (the "PIGEON" file) is a header and range coded frames. uploaded, it ends with the player's public key
// and an ed25519 signature of its version's domain and everything before
export const replayDomain = (version: number) => `phigros++ replay v${version}\0`;
export const REPLAY_SIGNED = 96;

export interface Tally {
  score: number;
  maxcombo: number;
  perfect: number;
  good: number;
  bad: number;
  miss: number;
  early: number;
  late: number;
}

export const NO_TALLY: Tally = {
  score: 0,
  maxcombo: 0,
  perfect: 0,
  good: 0,
  bad: 0,
  miss: 0,
  early: 0,
  late: 0,
};

export interface ReplayHeader extends Tally {
  version: number;
  id: string;
  difficulty: string;
  width: number;
  height: number;
  date: number;
  accuracy: number;
  duration: number;
  game: number;
  phigrospp: string;
  device: string;
  os: string;
  refresh: number;
  fps: number;
  offset: number;
  files: string;
  // the judgement depends on the dpi (flicks), and on mirror and challenge mode
  dpi: number;
  mirror: number;
  challenge: number;
  // `seed` is what Random shuffled the chart from
  mods: number;
  seed: number;
  // a fan chart's site ("phizone" or "phira"), its id there and the sha512 (hex) of its file as published. all ""
  // for a chart of the game
  site: string;
  chart: string;
  hash: string;
  // the mods dressing the game and what each dresses, "" without any: "owner/name@v1.0.0:effect+note,mods/mine:line"
  // (`phigrospp.skins` in mod/phigrospp/lua/skin.lua)
  skin: string;
}

// screen pixels from the bottom left, like Unity reports them
interface ReplayTouch {
  id: number;
  // Unity's TouchPhase: 0 began, 1 moved, 2 stationary, 3 ended, 4 canceled
  phase: number;
  x: number;
  y: number;
}

export interface ReplayFrame {
  t: number;
  dt: number;
  touches: ReplayTouch[];
  // the song stands still during the countdown after a pause
  still?: boolean;
}

export const BEGAN = 0;
const ENDED = 3;
const CANCELED = 4;
export const lifted = (phase: number) => phase === ENDED || phase === CANCELED;

export const replayHeader = (bytes: Uint8Array): ReplayHeader => {
  throw new Error("unported");
};

export function decodeReplay(
  bytes: Uint8Array,
  signed = false,
): { header: ReplayHeader; frames: ReplayFrame[] } {
  throw new Error("unported");
}

export function encodeReplay(header: ReplayHeader, frames: ReplayFrame[]): Uint8Array {
  throw new Error("unported");
}
