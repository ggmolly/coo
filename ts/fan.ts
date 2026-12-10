/**
 * the .pez a chart came in: `info` its manifest, `extra` its extra.json, file(name) a file of it, has(name) whether
 * it has one. `pec` for a PEC chart, which a site may say without a package
 */
export type Package = {
  pec?: boolean;
  /** written over the chart's own */
  offset?: number;
  info?: Record<string, unknown>;
  extra?: string;
  file?: (name: string) => Uint8Array | undefined;
  has?: (name: string) => boolean;
};

/** a fan chart's file (RPE json, PEC, or an official chart) as a .phc, and the files of its package its extras name */
export function convertFan(bytes: Uint8Array, pkg: Package = {}): { phc: Uint8Array; files: string[] } {
  throw new Error("unported");
}
