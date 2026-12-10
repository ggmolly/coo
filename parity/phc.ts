// decodePhc of the wrapper against web's player/phc.ts, from coo/ after `zig build wasm`: bun parity/phc.ts [--sample|--all]
// every .phc of chart-codec, web's chapters and fan charts decoded by both and compared by value (numbers with
// Object.is), then encoded by the wrapper and decoded again
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { Glob } from "bun";
import { decodePhc as old } from "../../web/src/player/phc";
import { decodePhc, encodePhc } from "../ts/phc";

const OUT = "parity/out/phc";
const all = process.argv[2] === "--all";

type Tree = Record<string, unknown>;

// what the text of phc.c says differently from phc.ts (parity/DISAGREEMENTS.md): no note counts, every key of an
// event with 0 for the values its shape lacks, no empty blockAreaList
const told = { floorPosition: 0, start2: 0, blockAreaList: 0 };
function asLua(chart: Tree): Tree {
  delete chart.numOfNotes;
  if (Array.isArray(chart.blockAreaList) && !chart.blockAreaList.length) {
    delete chart.blockAreaList;
    told.blockAreaList++;
  }
  for (const line of chart.judgeLineList as Tree[]) {
    for (const key of ["numOfNotes", "numOfNotesAbove", "numOfNotesBelow"]) delete line[key];
    for (const event of line.speedEvents as Tree[])
      if (!("floorPosition" in event)) {
        event.floorPosition = 0;
        told.floorPosition++;
      }
    for (const key of ["judgeLineMoveEvents", "judgeLineRotateEvents", "judgeLineDisappearEvents"])
      for (const event of line[key] as Tree[])
        if (!("start2" in event)) {
          event.start2 = event.end2 = 0;
          told.start2++;
        }
  }
  return chart;
}

/** undefined when a and b hold the same values, else where they first differ */
function differ(a: unknown, b: unknown, path: string): string | undefined {
  if (typeof a !== "object" || typeof b !== "object" || !a || !b)
    return Object.is(a, b) ? undefined : `${path}: ${String(a)} against ${String(b)}`;
  if (Array.isArray(a) !== Array.isArray(b)) return `${path}: a list against an object`;
  for (const key of new Set([...Object.keys(a), ...Object.keys(b)])) {
    if (!(key in a) || !(key in b)) return `${path}.${key}: only in ${key in a ? "the first" : "the second"}`;
    const found = differ((a as Tree)[key], (b as Tree)[key], `${path}.${key}`);
    if (found) return found;
  }
  return undefined;
}

function check(data: Uint8Array): string | undefined {
  const now = decodePhc(data);
  const found = differ(asLua(old(data) as unknown as Tree), now, "decode: phc.ts against coo");
  if (found) return found;
  const again = encodePhc(now);
  return (
    differ(now, decodePhc(again), "encode: the chart against its file decoded again") ??
    differ(asLua(old(again) as unknown as Tree), now, "encode: phc.ts reading coo's file against the chart")
  );
}

const files: string[] = [];
for (const root of ["../chart-codec/encoded", "../web/data/chapters", "../web/data/fancharts"])
  for (const path of new Glob("**/*.phc").scanSync({ cwd: root })) files.push(`${root}/${path}`);
files.sort();

let failed = false;
for (const mode of [1, 4, 5, 6]) {
  const paths = files.filter((path) => readFileSync(path)[0] === mode);
  // every 20th, 20 at least
  const want = all ? paths.length : Math.min(paths.length, Math.max(20, Math.ceil(paths.length / 20)));
  let same = 0;
  let different = 0;
  for (let i = 0; i < want; i++) {
    const path = paths[Math.floor((i * paths.length) / want)]!;
    const found = check(new Uint8Array(readFileSync(path)));
    if (!found) same++;
    else {
      different++;
      mkdirSync(OUT, { recursive: true });
      writeFileSync(`${OUT}/ts.${path.replace(/^[./]+/, "").replaceAll("/", "_")}.txt`, `${found}\n`);
    }
  }
  console.log(`mode ${mode}: ${same} same, ${different} different, 0 skipped`);
  failed ||= different > 0;
}
console.log(
  `as phc.c tells them: ${told.floorPosition} speed events without floorPosition, ${told.start2} events without start2, ${told.blockAreaList} empty blockAreaList`,
);
process.exit(failed ? 1 : 0);
