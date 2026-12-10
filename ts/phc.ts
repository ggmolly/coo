import type { RawChart } from "./types";
import { bytes, call, reset, slot, string, text } from "./wasm";

const LISTS = [
  "speedEvents",
  "notesAbove",
  "notesBelow",
  "judgeLineMoveEvents",
  "judgeLineRotateEvents",
  "judgeLineDisappearEvents",
] as const;

// every number of a block area, as f32 like every other value of the chart
function rounded(value: unknown): unknown {
  if (typeof value === "number") return Math.fround(value);
  if (!value || typeof value !== "object") return value;
  const items = value as Record<string, unknown>;
  for (const key in items) items[key] = rounded(items[key]);
  return value;
}

/** the chart the last call left in slots 0 and 1, as `coo_phc_decode` gives it */
export function readChart(): RawChart {
  const chart = JSON.parse(string(0)) as RawChart;
  // the text has 9 digits of each f32: the nearest f32 is the value itself, a note's type and time are integers
  chart.offset = Math.fround(chart.offset);
  for (const line of chart.judgeLineList) {
    line.bpm = Math.fround(line.bpm);
    for (const list of LISTS)
      for (const item of line[list] as unknown as Record<string, number>[])
        for (const key in item) if (key !== "type" && key !== "time") item[key] = Math.fround(item[key]!);
  }
  if (chart.blockAreaList) rounded(chart.blockAreaList);
  if (slot(1).length) chart.extras = JSON.parse(string(1));
  return chart;
}

/** the chart of a .phc file, with its block areas and extras when it has them */
export function decodePhc(data: Uint8Array): RawChart {
  reset();
  call("coo_phc_decode", ...bytes(data));
  return readChart();
}

// JSON.stringify writes -0 as 0, the file keeps the f32's sign
function json(value: unknown): string | undefined {
  if (Object.is(value, -0)) return "-0";
  if (Array.isArray(value)) return `[${value.map((item) => json(item) ?? "null").join(",")}]`;
  if (!value || typeof value !== "object") return JSON.stringify(value);
  const fields = Object.entries(value).flatMap(([key, item]) => {
    const written = json(item);
    return written === undefined ? [] : [`${JSON.stringify(key)}:${written}`];
  });
  return `{${fields.join(",")}}`;
}

// the tail texts are web's JSON.stringify, -0 being 0 there
export function encodePhc(raw: RawChart): Uint8Array {
  const { extras, blockAreaList, ...chart } = raw;
  const values = json(chart)!;
  const blocks = blockAreaList ? `${values.slice(0, -1)},"blockAreaList":${JSON.stringify(blockAreaList)}}` : values;
  reset();
  const texts = [...text(blocks), ...(extras ? text(JSON.stringify(extras)) : [0, 0])];
  call("coo_phc_encode", ...texts);
  return slot(0).slice();
}
