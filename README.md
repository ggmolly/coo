<div align="center">

# coo

**The Zig core shared by [Phigros++](https://github.com/ggmolly/PhigrosPlusPlus) and [phigros.tools](https://phigros.tools), built for the game and for the browser.**

[![Test](https://img.shields.io/github/actions/workflow/status/ggmolly/coo/test.yml?label=test)](https://github.com/ggmolly/coo/actions/workflows/test.yml)
[![Phigros++ release](https://img.shields.io/github/v/release/ggmolly/PhigrosPlusPlus?label=Phigros%2B%2B&color=8e6ff7)](https://github.com/ggmolly/PhigrosPlusPlus/releases/latest)
[![Discord](https://img.shields.io/discord/1571608099385770104?label=Discord&logo=discord&logoColor=white&color=5865f2)](https://discord.gg/SY377cGuAn)
[![License](https://img.shields.io/github/license/ggmolly/coo)](LICENSE)

[Phigros++](https://github.com/ggmolly/PhigrosPlusPlus) · [phigros.tools](https://phigros.tools) · [Docs](https://docs.phigros.tools) · [Discord](https://discord.gg/SY377cGuAn)

</div>

## What it does

- **`.phc` charts**, the compact format of every custom and fan chart, decoded and encoded.
- **Replays**, read, written and judged again from their touches, so the server gives the result the game gave.
- **Modifiers' rules** (speed, shuffled and hidden notes, scoring) applied the same way in the game and on the site.
- **Fan charts** from Re:PhiEdit and PhiEditor converted to `.phc` with their extras.
- **Chart sampling**: where every line and note is at any time, for both players.
- **The chart editor's documents** and their operations, shared by the game's editor and the site's.

The game links `libcoo.a` and reaches it from Lua as `phigrospp.phc`, `phigrospp.replayfile`, `phigrospp.rules`,
`phigrospp.fan`, `phigrospp.chart` and `phigrospp.editor`. The site loads `coo.wasm` through `ts/`:

```ts
import { decodePhc, judge } from "./coo/ts";

const chart = decodePhc(phc);
const { result } = judge(phc, replay);
console.log(chart.judgeLineList.length, result.score, result.maxcombo);
```

## Build

Zig 0.17 and Bun come from `shell.nix`:

```sh
nix-shell --run 'zig build test && zig build wasm && bun test ts'
```

| Step | What it does |
|---|---|
| `zig build test` | every package's tests (`zig build test:<package>` for one) |
| `zig build wasm` | `zig-out/bin/coo.wasm`, for `ts/` |
| `zig build lib` | `zig-out/lib/libcoo.a` with the Lua bindings, for the game |
| `zig build cli` | `zig-out/bin/coo`, to decode, encode and build `.phc` files from a shell |
| `zig build bench` | times every package against `bench/baseline.json` |
| `zig build ir` | the release builds' LLVM IR, which CI checks with `.github/switches.awk` |

## Layout

- `src/base/`: numbers, text, JSON and the math functions, giving the same bits on every platform.
- `src/phc/`, `src/replay/`, `src/rules.zig`, `src/judge/`, `src/fan/`, `src/chart/`, `src/editor/`: one package each.
- `src/lua/`: the Lua bindings. `src/wasm/`: the WebAssembly exports, read by `ts/`.
- `fixtures/`: the tests' inputs and the results they must give.

## License

Released under the [AGPL-3.0](LICENSE). Lua, fetched by `build.zig.zon` for the bindings, keeps its own license.
coo is part of an unofficial fan project, not affiliated with Pigeon Games.
