import type { NoteType, RawChart, RawLine, RawNote, RawSegment } from "./types";
import { bytes, call, reset, slot, text } from "./wasm";

// every number of a block area, as f32 like every other value of the chart
function rounded(value: unknown): unknown {
  if (typeof value === "number") return Math.fround(value);
  if (!value || typeof value !== "object") return value;
  const items = value as Record<string, unknown>;
  for (const key in items) items[key] = rounded(items[key]);
  return value;
}

const decoder = new TextDecoder();

/** the chart the last call left in its 4 slots, packed as `coo_phc_decode` gives it (src/wasm/abi.zig) */
export function readChart(): RawChart {
  const floats = <T>(i: number, Kind: new (buffer: ArrayBufferLike, at: number, length: number) => T, size: number) => {
    const bytes = slot(i);
    return new Kind(bytes.buffer, bytes.length ? bytes.byteOffset : 0, bytes.length / size);
  };
  const head = floats(0, Float64Array, 8);
  const note = floats(1, Float64Array, 8);
  const event = floats(2, Float32Array, 4);
  let h = 4;
  let n = 0;
  let e = 0;
  const notes = (count: number) => {
    const list = new Array<RawNote>(count);
    for (let i = 0; i < count; i++, n += 6)
      list[i] = {
        type: note[n]! as NoteType,
        time: note[n + 1]!,
        positionX: note[n + 2]!,
        holdTime: note[n + 3]!,
        speed: note[n + 4]!,
        floorPosition: note[n + 5]!,
      };
    return list;
  };
  const events = (count: number) => {
    const list = new Array<Required<RawSegment>>(count);
    for (let i = 0; i < count; i++, e += 6)
      list[i] = {
        startTime: event[e]!,
        endTime: event[e + 1]!,
        start: event[e + 2]!,
        end: event[e + 3]!,
        start2: event[e + 4]!,
        end2: event[e + 5]!,
      };
    return list;
  };
  const judgeLineList = new Array<RawLine>(head[2]!);
  for (let j = 0; j < judgeLineList.length; j++, h += 7) {
    const speedEvents = new Array<RawLine["speedEvents"][number]>(head[h + 1]!);
    for (let i = 0; i < speedEvents.length; i++, e += 4)
      speedEvents[i] = { startTime: event[e]!, endTime: event[e + 1]!, value: event[e + 2]!, floorPosition: event[e + 3]! };
    judgeLineList[j] = {
      bpm: head[h]!,
      speedEvents,
      notesAbove: notes(head[h + 2]!),
      notesBelow: notes(head[h + 3]!),
      judgeLineMoveEvents: events(head[h + 4]!),
      judgeLineRotateEvents: events(head[h + 5]!),
      judgeLineDisappearEvents: events(head[h + 6]!),
    };
  }
  const chart: RawChart = { formatVersion: head[0]!, offset: head[1]!, judgeLineList };
  const texts = slot(3);
  const blocks = head[3]!;
  if (blocks) {
    Object.assign(chart, JSON.parse(`{${decoder.decode(texts.subarray(1, blocks))}`));
    rounded(chart.blockAreaList);
  }
  if (texts.length > blocks) chart.extras = JSON.parse(decoder.decode(texts.subarray(blocks)));
  return chart;
}

/** the chart of a .phc file, with its block areas and extras when it has them */
export function decodePhc(data: Uint8Array): RawChart {
  reset();
  call("coo_phc_decode", ...bytes(data));
  return readChart();
}

// what is not a number is refused by the wasm as a value that is not finite is
const number = (x: unknown): number => (typeof x === "number" ? x : NaN);

type Counted = { numOfNotes?: number; numOfNotesAbove?: number; numOfNotesBelow?: number };
const NOTES = ["notesAbove", "notesBelow"] as const;
const EVENTS = ["judgeLineMoveEvents", "judgeLineRotateEvents", "judgeLineDisappearEvents"] as const;

/** the .phc file of a chart: its numbers cross packed as `coo_phc_encode` takes them, its tails as JSON.stringify's text */
export function encodePhc(raw: RawChart): Uint8Array {
  const lines = raw.judgeLineList as (RawLine & Counted)[];
  let notes = 0;
  let events = 0;
  for (const line of lines) {
    for (const key of NOTES) notes += 6 * line[key].length;
    events += 5 * line.speedEvents.length;
    for (const key of EVENTS) events += 7 * line[key].length;
  }
  const head = new Float64Array(5 + 11 * lines.length);
  const note = new Float64Array(notes);
  const event = new Float32Array(events);
  const blocks = raw.blockAreaList;
  const total = (raw as Counted).numOfNotes;
  head.set([number(raw.formatVersion), number(raw.offset), lines.length, total !== undefined ? 1 : blocks && !blocks.length ? 2 : 0, total === undefined ? 0 : number(total)]);
  let h = 5;
  let n = 0;
  let e = 0;
  for (const line of lines) {
    const counts = [line.numOfNotes, line.numOfNotesAbove, line.numOfNotesBelow];
    const counted = counts.some((count) => count !== undefined);
    head[h] = number(line.bpm);
    head[h + 1] = line.speedEvents.length;
    head[h + 2] = line.notesAbove.length;
    head[h + 3] = line.notesBelow.length;
    for (let k = 0; k < 3; k++) {
      head[h + 4 + k] = line[EVENTS[k]!].length;
      head[h + 8 + k] = counted ? number(counts[k]) : 0;
    }
    head[h + 7] = +counted;
    h += 11;
    for (const key of NOTES)
      for (const q of line[key]) {
        note[n] = number(q.type);
        note[n + 1] = number(q.time);
        note[n + 2] = number(q.positionX);
        note[n + 3] = number(q.holdTime);
        note[n + 4] = number(q.speed);
        note[n + 5] = number(q.floorPosition);
        n += 6;
      }
    for (const s of line.speedEvents) {
      const own = s.floorPosition !== undefined;
      event[e] = number(s.startTime);
      event[e + 1] = number(s.endTime);
      event[e + 2] = number(s.value);
      event[e + 3] = own ? number(s.floorPosition) : 0;
      event[e + 4] = +own;
      e += 5;
    }
    for (const key of EVENTS)
      for (const s of line[key]) {
        const both = s.start2 !== undefined || s.end2 !== undefined;
        event[e] = number(s.startTime);
        event[e + 1] = number(s.endTime);
        event[e + 2] = number(s.start);
        event[e + 3] = number(s.end);
        event[e + 4] = both ? number(s.start2) : 0;
        event[e + 5] = both ? number(s.end2) : 0;
        event[e + 6] = +both;
        e += 7;
      }
  }
  reset();
  const packed = [head, note, event].flatMap((array) => bytes(new Uint8Array(array.buffer)));
  const tail = blocks?.length ? text(`,"blockAreaList":${JSON.stringify(blocks)}}`) : [0, 0];
  call("coo_phc_encode", ...packed, ...tail, ...(raw.extras ? text(JSON.stringify(raw.extras)) : [0, 0]));
  return slot(0).slice();
}
