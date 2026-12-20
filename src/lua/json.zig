//! phigrospp.json: json as the server sends it (null is nil), and the tables, lists, strings, numbers and booleans it
//! takes. a list is a table with a [1] or the LIST metatable, which decoded lists carry so an empty one stays a list
const std = @import("std");
const base = @import("base");
const api = @import("api.zig");
const c = api.c;
const State = api.State;

/// the registry key of the metatable `list` gives, which every list coo pushes carries
pub const LIST = "coo.json.list";
const REGISTRY = c.LUA_REGISTRYINDEX;
// how deep a value may nest
const DEPTH = 512;

// decoding ----------------------------------------------------------------------------------------------------------

const Decoder = struct {
    L: ?*State,
    // strings are read here, so the reader never allocates
    r: base.json.Reader,
    /// the message of the error, null for a byte that isn't json
    why: ?[]const u8 = null,

    fn refuse(d: *Decoder, why: []const u8) error{Json} {
        d.why = why;
        return error.Json;
    }

    // `why` when the text ended there, else the byte isn't json
    fn cut(d: *Decoder, why: []const u8) error{Json} {
        if (d.r.at >= d.r.text.len) d.why = why;
        return error.Json;
    }

    fn value(d: *Decoder, depth: u16) error{Json}!void {
        const L = d.L;
        const r = &d.r;
        switch (r.peek()) {
            '"' => try d.string(),
            '[' => try d.list(depth),
            '{' => try d.object(depth),
            't', 'f' => |b| {
                if (b == 't') try r.word("true") else try r.word("false");
                c.lua_pushboolean(L, @intFromBool(b == 't'));
            },
            'n' => {
                try r.word("null");
                c.lua_pushnil(L);
            },
            else => {
                const n = r.number() catch return d.cut("json: the answer ends early");
                // as tonumber: an integer past i64 is a float, -0 is the integer 0
                if (!n.integral) {
                    c.lua_pushnumber(L, n.value);
                } else if (@abs(n.value) < 0x1p53) {
                    c.lua_pushinteger(L, @intFromFloat(n.value));
                } else if (std.fmt.parseInt(i64, n.text, 10)) |i| {
                    c.lua_pushinteger(L, i);
                } else |_| c.lua_pushnumber(L, n.value);
            },
        }
    }

    fn list(d: *Decoder, depth: u16) error{Json}!void {
        if (depth == DEPTH) return d.refuse("json: nested too deep");
        const L = d.L;
        const r = &d.r;
        r.at += 1;
        c.luaL_checkstack(L, 3, null);
        c.lua_createtable(L, 0, 0);
        _ = c.lua_getfield(L, REGISTRY, LIST);
        _ = c.lua_setmetatable(L, -2);
        if (r.peek() == ']') {
            r.at += 1;
            return;
        }
        var n: c.lua_Integer = 1;
        while (true) : (n += 1) {
            try d.value(depth + 1);
            c.lua_rawseti(L, -2, n);
            if (!try d.more(']')) return;
        }
    }

    fn object(d: *Decoder, depth: u16) error{Json}!void {
        if (depth == DEPTH) return d.refuse("json: nested too deep");
        const L = d.L;
        const r = &d.r;
        r.at += 1;
        c.luaL_checkstack(L, 3, null);
        c.lua_createtable(L, 0, 0);
        if (r.peek() == '}') {
            r.at += 1;
            return;
        }
        while (true) {
            if (r.peek() != '"') return d.cut("json: the answer ends early");
            try d.string();
            if (r.peek() != ':') return d.cut("json: a list never ends");
            r.at += 1;
            try d.value(depth + 1);
            c.lua_rawset(L, -3);
            if (!try d.more('}')) return;
        }
    }

    // past a comma (true) or the closing bracket (false)
    fn more(d: *Decoder, close: u8) error{Json}!bool {
        const b = d.r.peek();
        if (b != ',' and b != close) return d.refuse("json: a list never ends");
        d.r.at += 1;
        return b == ',';
    }

    fn string(d: *Decoder) error{Json}!void {
        const text = d.r.text;
        const from = d.r.at + 1;
        var escaped = false;
        var i = from;
        while (true) {
            i = stop(text, i) orelse {
                d.r.at = text.len;
                return d.refuse("json: a string never ends");
            };
            if (text[i] == '"') break;
            escaped = true;
            i += 2;
        }
        d.r.at = i + 1;
        if (escaped) return d.unescape(text[from..i], from);
        api.pushBytes(d.L, text[from..i]);
    }

    // as the lua decoder did: an unknown escape is its byte, a lone surrogate its own 3 bytes as utf8.char gives
    noinline fn unescape(d: *Decoder, raw: []const u8, from: usize) error{Json}!void {
        var b: c.luaL_Buffer = undefined;
        const out = c.luaL_buffinitsize(d.L, &b, raw.len)[0..raw.len];
        var n: usize = 0;
        var i: usize = 0;
        while (std.mem.findScalarPos(u8, raw, i, '\\')) |at| {
            @memcpy(out[n..][0 .. at - i], raw[i..at]);
            n += at - i;
            i = at + 2;
            out[n] = switch (raw[at + 1]) {
                'b' => 8,
                'f' => 12,
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                'u' => {
                    var code = hex(raw, i) orelse {
                        d.r.at = from + i;
                        return error.Json;
                    };
                    i += 4;
                    if (code >= 0xd800 and code <= 0xdbff and std.mem.startsWith(u8, raw[i..], "\\u")) {
                        if (hex(raw, i + 2)) |low| if (low >= 0xdc00 and low <= 0xdfff) {
                            code = 0x10000 + ((code - 0xd800) << 10 | (low - 0xdc00));
                            i += 6;
                        };
                    }
                    n += std.unicode.wtf8Encode(code, out[n..]) catch unreachable;
                    continue;
                },
                else => |e| e,
            };
            n += 1;
        }
        @memcpy(out[n..][0 .. raw.len - i], raw[i..]);
        c.luaL_pushresultsize(&b, n + raw.len - i);
    }
};

// the next quote or backslash from i, 16 bytes at a time
fn stop(text: []const u8, from: usize) ?usize {
    const Chunk = @Vector(16, u8);
    var i = from;
    while (i + 16 <= text.len) : (i += 16) {
        const chunk: Chunk = text[i..][0..16].*;
        const hit: u16 = @as(u16, @bitCast(chunk == @as(Chunk, @splat('"')))) |
            @as(u16, @bitCast(chunk == @as(Chunk, @splat('\\'))));
        if (hit != 0) return i + @ctz(hit);
    }
    return std.mem.findAnyPos(u8, text, i, "\"\\");
}

fn hex(raw: []const u8, i: usize) ?u21 {
    if (raw.len < i + 4) return null;
    var code: u21 = 0;
    for (raw[i..][0..4]) |h| code = code << 4 | (std.fmt.charToDigit(h, 16) catch return null);
    return code;
}

// decode(text) -> the value, nil for null. text past the value is ignored
fn decode(L: ?*State) callconv(.c) c_int {
    const text = api.bytes(L, 1);
    var d: Decoder = .{ .L = L, .r = .{ .text = text, .arena = undefined } };
    d.value(0) catch {
        if (d.why) |why| return api.raise(L, why);
        _ = c.lua_pushfstring(L, "json: not json at byte %I", @as(c.lua_Integer, @intCast(d.r.at)));
        return c.lua_error(L);
    };
    return 1;
}

// encoding ----------------------------------------------------------------------------------------------------------

const Encoder = struct {
    L: ?*State,
    w: *std.Io.Writer,

    const Error = error{ WriteFailed, Deep, NotFinite };

    /// the value at the absolute index i, as the lua encoder wrote it
    fn value(e: Encoder, i: c_int, depth: u16) Error!void {
        const L = e.L;
        switch (c.lua_type(L, i)) {
            c.LUA_TSTRING => {
                var len: usize = 0;
                const s = c.lua_tolstring(L, i, &len);
                try e.string(s[0..len]);
            },
            c.LUA_TNUMBER => try e.number(i),
            c.LUA_TTABLE => try e.table(i, depth),
            else => {
                var len: usize = 0;
                const s = c.luaL_tolstring(L, i, &len);
                try e.w.writeAll(s[0..len]);
                c.lua_settop(L, -2);
            },
        }
    }

    // control bytes (with 0x7f, as %c matches), quote and backslash as \u00XX
    fn string(e: Encoder, s: []const u8) Error!void {
        const w = e.w;
        try w.writeByte('"');
        var from: usize = 0;
        for (s, 0..) |b, i| if (b < 0x20 or b == 0x7f or b == '"' or b == '\\') {
            try w.writeAll(s[from..i]);
            try w.print("\\u{x:0>4}", .{b});
            from = i + 1;
        };
        try w.writeAll(s[from..]);
        try w.writeByte('"');
    }

    // tostring's text when it reads back as the same float, else %.17g. nan and infinities have no json, written
    // they'd break every later read of the text
    fn number(e: Encoder, i: c_int) Error!void {
        const L = e.L;
        if (c.lua_isinteger(L, i) != 0) return e.w.print("{d}", .{c.lua_tointegerx(L, i, null)});
        const x = c.lua_tonumberx(L, i, null);
        if (!std.math.isFinite(x)) return error.NotFinite;
        var buf: [64]u8 = undefined;
        var len: usize = @intCast(c.snprintf(&buf, buf.len, "%.14g", x));
        if ((std.fmt.parseFloat(f64, buf[0..len]) catch unreachable) != x) {
            len = @intCast(c.snprintf(&buf, buf.len, "%.17g", x));
        } else if (std.mem.findNone(u8, buf[0..len], "-0123456789") == null) {
            buf[len..][0..2].* = ".0".*;
            len += 2;
        }
        try e.w.writeAll(buf[0..len]);
    }

    fn table(e: Encoder, t: c_int, depth: u16) Error!void {
        if (depth == DEPTH) return error.Deep;
        const L = e.L;
        const w = e.w;
        c.luaL_checkstack(L, 3, null);
        if (c.lua_geti(L, t, 1) != c.LUA_TNIL or isList(L, t)) {
            c.lua_settop(L, -2);
            try w.writeByte('[');
            var n: c.lua_Integer = 1;
            while (c.lua_geti(L, t, n) != c.LUA_TNIL) : (n += 1) {
                if (n > 1) try w.writeByte(',');
                try e.value(c.lua_gettop(L), depth + 1);
                c.lua_settop(L, -2);
            }
            c.lua_settop(L, -2);
            return w.writeByte(']');
        }
        c.lua_settop(L, -2);
        try w.writeByte('{');
        c.lua_pushnil(L);
        var first = true;
        while (c.lua_next(L, t) != 0) : (first = false) {
            if (!first) try w.writeByte(',');
            const top = c.lua_gettop(L);
            try e.value(top - 1, depth + 1);
            try w.writeByte(':');
            try e.value(top, depth + 1);
            c.lua_settop(L, -2);
        }
        try w.writeByte('}');
    }
};

fn isList(L: ?*State, t: c_int) bool {
    if (c.lua_getmetatable(L, t) == 0) return false;
    _ = c.lua_getfield(L, REGISTRY, LIST);
    const same = c.lua_rawequal(L, -1, -2) != 0;
    c.lua_settop(L, -3);
    return same;
}

// encode(value) -> its json
fn encode(L: ?*State) callconv(.c) c_int {
    c.lua_settop(L, 1);
    const scope = api.scope(L);
    var out: std.Io.Writer.Allocating = .init(scope.allocator());
    (Encoder{ .L = L, .w = &out.writer }).value(1, 0) catch |err| return api.raise(L, switch (err) {
        error.WriteFailed => "not enough memory",
        error.Deep => "json: nested too deep",
        error.NotFinite => "json: nan and infinities aren't json",
    });
    api.pushBytes(L, out.written());
    return 1;
}

// list(t) -> t (a new table when absent) marked as a list
fn list(L: ?*State) callconv(.c) c_int {
    if (c.lua_toboolean(L, 1) == 0) c.lua_createtable(L, 0, 0) else {
        c.luaL_checktype(L, 1, c.LUA_TTABLE);
        c.lua_settop(L, 1);
    }
    _ = c.lua_getfield(L, REGISTRY, LIST);
    _ = c.lua_setmetatable(L, -2);
    return 1;
}

/// decode(text): json -> lua values, null as nil, integers as integers, lists carrying the LIST metatable. raises
/// "json: the answer ends early", "json: a string never ends" or "json: a list never ends" for a cut text
/// encode(value): tables, strings, numbers and booleans -> json, a table being a list when it has a [1] or LIST.
/// raises "json: nan and infinities aren't json" for a number without json
/// list(t): marks t (or a new table) as a list, so an empty one encodes as []
pub fn open(L: *c.lua_State) void {
    c.lua_createtable(L, 0, 0);
    c.lua_setfield(L, REGISTRY, LIST);
    api.table(L, "json");
    api.set(L, "decode", decode);
    api.set(L, "encode", encode);
    api.set(L, "list", list);
    c.lua_settop(L, -2);
}
