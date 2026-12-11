# coo

The code [Phigros++](https://github.com/ggmolly/PhigrosPlusPlus) and [phigros.tools](https://phigros.tools) share,
written once in Zig: `.phc` charts, replay files, the modifiers' rules, the judge, fan chart conversion (Re:PhiEdit
and PhiEditor to `.phc`), chart sampling and the chart editor's documents.

The game links `libcoo.a` and reaches it from Lua as `phigrospp.phc`, `phigrospp.replayfile`, `phigrospp.rules`,
`phigrospp.fan`, `phigrospp.chart` and `phigrospp.editor`. The site loads `coo.wasm` through the TypeScript of `ts/`.

## Building

Zig 0.17 and Bun, from `shell.nix`:

```sh
nix-shell --run 'zig build test && zig build wasm && bun test ts'
```

| Step | What it does |
|---|---|
| `zig build test` | every package's tests (`zig build test:<package>` for one) |
| `zig build wasm` | `zig-out/bin/coo.wasm`, for `ts/` |
| `zig build lib` | `zig-out/lib/libcoo.a` with the Lua bindings, for the game |
| `zig build cli` | `zig-out/bin/coo`, to decode, encode and convert files from a shell |
| `zig build bench` | times every package against `bench/baseline.json` |
| `zig build ir` | the release builds' LLVM IR, which CI checks with `.github/switches.awk` |

## Layout

- `src/base/`: numbers, text, JSON and the math functions, the same bits on every platform.
- `src/phc/`, `src/replay/`, `src/rules.zig`, `src/judge/`, `src/fan/`, `src/chart/`, `src/editor/`: one package each.
- `src/lua/`: the Lua bindings. `src/wasm/`: the WebAssembly exports, read by `ts/`.
- `fixtures/`: the tests' inputs and the results they must give.

## License

Released under the [AGPL-3.0](LICENSE). Lua, fetched by `build.zig.zon` for the bindings, keeps its own license.
