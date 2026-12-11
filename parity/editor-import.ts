// importChart and verify of web's editor against the wrapper's, from coo/: bun parity/editor-import.ts [--sample|--all]
// --golden writes fixtures/editor/import.json from fixtures/phc/tap.phc (verify given a 20 s song) with the old TS only, --projects (with
// --golden) the project.json of 100 official charts under parity/cache/projects/ for editor-bake.lua.
// a document keeps its lists sorted (model.lua's order) where importChart leaves events as made: both sides are
// compared sorted, ids renamed to the order they were made in
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { Glob } from "bun";
import type { Ev, Note, Project } from "../../web/src/editor/project";
import { decodePhc } from "../../web/src/player/phc";
import { digest, refs } from "./ref";

// project.ts names ids after 4 random digits when it loads: 0000 then the counter, as Ids of coo. so it is
// imported after Math.random is set, which static imports (hoisted) cannot do
Math.random = () => 0;
const { sortSet, TRACKS } = await import("../../web/src/editor/project");
const { importChart } = await import("../../web/src/editor/import");
const { verify } = await import("../../web/src/editor/verify");

const args = process.argv.slice(2);
const OUT = "parity/out/editor-import";

/** the project as a document holds it: every list in model.lua's order */
function sorted(p: Project): Project {
  sortSet(p.bpm);
  sortSet(p.lines);
  for (const line of p.lines) {
    sortSet(line.notes);
    for (const t of TRACKS) sortSet(line[t]);
  }
  return p;
}

const files: string[] = [];
for (const path of new Glob("**/*.phc").scanSync({ cwd: "../chart-codec/encoded" }))
  files.push(`../chart-codec/encoded/${path}`);
files.sort();

if (args.includes("--golden")) {
  const project = sorted(importChart(decodePhc(new Uint8Array(readFileSync("fixtures/phc/tap.phc")))));
  writeFileSync("fixtures/editor/tap.phc", readFileSync("fixtures/phc/tap.phc"));
  writeFileSync("fixtures/editor/import.json", JSON.stringify({ project, issues: verify(project, 20) }));
  if (args.includes("--projects")) {
    for (let i = 0; i < 100; i++) {
      const path = files[Math.floor((i * files.length) / 100)]!;
      const name = path.slice("../chart-codec/encoded/".length, -".phc".length).replace("/", ".");
      const dir = `parity/cache/projects/${name}`;
      mkdirSync(dir, { recursive: true });
      // as export.ts writes it
      writeFileSync(`${dir}/project.json`, JSON.stringify(importChart(decodePhc(new Uint8Array(readFileSync(path))))));
    }
  }
  process.exit(0);
}

// only when comparing: the wrapper loads the wasm, which --golden must not need
const wrapper = await import("../ts/editor");
const ref = refs("editor-import", [
  "../web/src/editor/import.ts",
  "../web/src/editor/verify.ts",
  "../web/src/editor/project.ts",
  "../web/src/player/phc.ts",
]);

type Tree = Record<string, unknown>;

/**
 * makes copies where every id is its rank among the project's ids, which is the order they were made in: by length
 * first, as the counter outgrows its 4 padded digits after 36^4 ids
 */
function renamer(project: Project) {
  const all: string[] = [project.id, ...project.bpm.map((b) => b.id)];
  for (const line of project.lines) {
    all.push(line.id, ...line.notes.map((n: Note) => n.id));
    for (const t of TRACKS) all.push(...line[t].map((e: Ev) => e.id));
  }
  all.sort((a, b) => a.length - b.length || (a < b ? -1 : a > b ? 1 : 0));
  const rank = new Map(all.map((id, i) => [id, `#${i}`]));
  return <T>(value: T): T =>
    JSON.parse(JSON.stringify(value), (key, v) =>
      typeof v === "string" && (key === "id" || key === "line" || /^\d+$/.test(key)) && rank.has(v) ? rank.get(v) : v,
    );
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

const SECONDS = [undefined, 90];

// the cache keeps the digest of the project and its issues, renamed, of a case found the same
function check(data: Uint8Array, key: string): string | undefined {
  const now = wrapper.importChart(data) as unknown as Project;
  const ours = renamer(now);
  const known = ref.get(key);
  if (known && known === digest([ours(now), ...SECONDS.map((s) => ours(wrapper.verify(now as never, s)))]))
    return void ref.hits++;
  const old = sorted(importChart(decodePhc(data)));
  const theirs = renamer(old);
  const results = [theirs(old)];
  const found = differ(results[0], ours(now), "import: import.ts against coo");
  if (found) return found;
  for (const seconds of SECONDS) {
    results.push(theirs(verify(old, seconds)));
    const issues = differ(
      results.at(-1),
      ours(wrapper.verify(now as never, seconds)),
      `verify(${seconds}): verify.ts against coo`,
    );
    if (issues) return issues;
  }
  ref.put(key, digest(results));
}

const all = args.includes("--all");
// every 20th, 20 at least
const want = all ? files.length : Math.min(files.length, Math.max(20, Math.ceil(files.length / 20)));
let same = 0;
let different = 0;
for (let i = 0; i < want; i++) {
  const path = files[Math.floor((i * files.length) / want)]!;
  let found: string | undefined;
  try {
    found = check(new Uint8Array(readFileSync(path)), ref.key(path, path));
  } catch (error) {
    found = `throws: ${error instanceof Error ? (error.stack ?? error.message) : String(error)}`;
    console.error(`${path}: ${found}`);
  }
  if (!found) same++;
  else {
    different++;
    mkdirSync(OUT, { recursive: true });
    writeFileSync(`${OUT}/${path.replace(/^[./]+/, "").replaceAll("/", "_")}.txt`, `${found}\n`);
  }
  // the wrapper frees a document once its project is collected, which finalizers do only between turns
  if (i % 20 === 19) {
    Bun.gc(true);
    await Bun.sleep(0);
  }
}
console.log(`official charts: ${same} same, ${different} different, 0 skipped`);
ref.report();
process.exit(different ? 1 : 0);
