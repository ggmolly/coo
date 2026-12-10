import { wasm } from "./wasm";

/** the easings by RPE number: EASES[n - 1] */
export const EASES =
  "linear out-sine in-sine out-quad in-quad io-sine io-quad out-cubic in-cubic out-quart in-quart io-cubic io-quart out-quint in-quint out-expo in-expo out-circ in-circ out-back in-back io-circ io-back out-elastic in-elastic out-bounce in-bounce io-bounce io-elastic".split(
    " ",
  );

/** easing n (RPE number) at progress t, 0 to 1 */
export const ease = (n: number, t: number): number => wasm.coo_ease(n, t);
