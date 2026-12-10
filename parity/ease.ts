// the golden of bake.lua against web's ease.ts and coo's wasm, from coo/ after parity/ease.lua and `zig build wasm`:
// bun parity/ease.ts (JavaScriptCore) or node parity/ease.ts (V8, the browser's engine: ease.ts only there).
// a curve ease.ts gives other bits for goes to parity/out/ease/ and, once, to parity/DISAGREEMENTS.md: only a wasm
// difference is a port bug and exits 1
import { appendFileSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { EASES, ease as old } from "../../web/src/editor/ease.ts";

const OUT = "parity/out/ease/";
const NOTES = "parity/DISAGREEMENTS.md";
const engine = process.versions.bun ? "JavaScriptCore" : "V8";
const golden = new DataView(new Uint8Array(readFileSync("fixtures/ease/golden.bin")).buffer);
const word = new DataView(new ArrayBuffer(8));
const hex = (value: bigint) => `0x${value.toString(16).padStart(16, "0")}`;

type Curve = { name: string; count: number; ulps: bigint; first: string };

// the curves whose values are not the golden's bits, with how far the worst one is
function against(ease: (n: number, t: number) => number): Curve[] {
  const curves: Curve[] = [];
  EASES.forEach((name, at) => {
    const curve: Curve = { name, count: 0, ulps: 0n, first: "" };
    for (let i = 0; i <= 1000; i++) {
      const want = golden.getBigUint64((at * 1001 + i) * 8, true);
      word.setFloat64(0, ease(at + 1, i / 1000), true);
      const got = word.getBigUint64(0, true);
      if (got === want) continue;
      const far = got > want ? got - want : want - got;
      if (far > curve.ulps) curve.ulps = far;
      curve.first ||= `ease(${at + 1}, ${i} / 1000): lua ${hex(want)}, here ${hex(got)}`;
      curve.count++;
    }
    if (curve.count) curves.push(curve);
  });
  return curves;
}

function report(label: string, curves: Curve[]): number {
  const different = curves.reduce((sum, curve) => sum + curve.count, 0);
  console.log(`${label}: ${EASES.length * 1001 - different} same, ${different} different, 0 skipped`);
  mkdirSync(OUT, { recursive: true });
  for (const curve of curves) {
    console.log(`  ${curve.name}: ${curve.count} values, ${curve.ulps} ulp at most`);
    writeFileSync(`${OUT}${label}.${curve.name}.txt`, `${curve.count} values, first ${curve.first}\n`);
  }
  return different;
}

const curves = against(old);
report(`ease.ts (${engine})`, curves);

const heading = `## ease (P4): \`ease.ts\` under ${engine} against \`bake.lua\``;
if (curves.length && !readFileSync(NOTES, "utf8").includes(heading)) {
  const lines = curves.map(
    (curve) => `- \`${curve.name}\`: ${curve.count} of 1001 values, ${curve.ulps} ulp at most, first ${curve.first}.`,
  );
  appendFileSync(
    NOTES,
    `\n${heading}\nInput: \`ease(n, i / 1000)\` for the 29 curves and \`i\` in 0 to 1000 (\`fixtures/ease/golden.bin\`). Lua: musl's \`cos\`, \`sin\`\nand \`pow\`. TS: the engine's own \`Math.cos\`, \`Math.sin\` and \`**\`, other last bits in the curves below. Zig: Lua's\nbits for all 29,029 values, natively and in the wasm.\n${lines.join("\n")}\n`,
  );
}

// node cannot load the wrapper (its imports have no extensions): the wasm is checked under bun
if (process.versions.bun) {
  const { ease } = await import("../ts/ease");
  process.exit(report("wasm", against(ease)) ? 1 : 0);
}
