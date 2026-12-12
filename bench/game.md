# coo in the game

`phigrospp.json` moved from Lua (`net.lua`) to coo's Lua bindings (`src/lua/json.zig`), and `editor.doc(text, id)`
now reads a project's `project.json` directly, without decoding and encoding it again in Lua to set its id. Encode
writes the same bytes as the Lua encoder it replaced. Decode reads them back the same way, but refuses text that isn't
JSON, which the Lua decoder sometimes let through.

Measured in the game on the tablet (Xiaomi, Phigros 4.1.0.1, Phigros++ 1.5.0-beta.7), before and after the change,
at the same CPU speed (a 1000-addition Lua loop timed 6694 ns before, 6628 ns after). A call is the median of 4 runs.

| Call | Lua | coo |
|---|---|---|
| `json.decode`, 433 B | 115 µs | 5.1 µs |
| `json.decode`, 21 KB | 5.75 ms | 0.20 ms |
| `json.decode`, 4.8 KB message with base64 | 1.19 ms | 3.6 µs |
| `json.encode`, 21 KB | 1.50 ms | 0.16 ms |
| Lua memory per 21 KB decode | 376 KB | 41 KB |

Loading the tablet's editor project (`project.json`, 2.2 MB), as `mods/editor/projects.lua` does for every project:

| Step | Before | After |
|---|---|---|
| read the file | 10 ms | 16 ms |
| Lua `json.decode` | 565 ms | |
| Lua `json.encode` to set the id | 410 ms | |
| `editor.doc` | 40 ms | 45 ms |
| **total** | **1025 ms** | **61 ms** |

The editor mod, which loads its projects when Phigros++ starts, took 1067 ms of a hot reload before and 55 ms after.
