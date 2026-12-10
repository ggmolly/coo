import { bytes, call, host, reset, slot, string, text } from "./wasm";

/**
 * the .pez a chart came in: `info` its manifest, `extra` its extra.json, file(name) a file of it, has(name) whether
 * it has one. `pec` for a PEC chart, which a site may say without a package
 */
export type Package = {
  pec?: boolean;
  /** seconds added to the offset the chart's text carries (written again with "%.9g"), as the game does */
  offset?: number;
  info?: Record<string, unknown>;
  extra?: string;
  file?: (name: string) => Uint8Array | undefined;
  has?: (name: string) => boolean;
};

/** a fan chart's file (RPE json, PEC, or an official chart) as a .phc, and the files of its package its extras name */
export function convertFan(data: Uint8Array, pkg: Package = {}): { phc: Uint8Array; files: string[] } {
  const { file, has, ...rest } = pkg;
  const { has: hadHas, file: hadFile } = host;
  reset();
  if (has) host.has = has;
  if (file) host.file = file;
  try {
    call("coo_fan_convert", ...bytes(data), ...text(JSON.stringify({ ...rest, has: !!has, file: !!file })));
  } finally {
    host.has = hadHas;
    host.file = hadFile;
  }
  return { phc: slot(0).slice(), files: JSON.parse(string(1)) as string[] };
}
