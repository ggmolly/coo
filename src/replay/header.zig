//! a replay's header: "PIGEON" then `Header`'s fields in their order, little-endian as string.pack writes them
//! (B, s1, s1, I2, I2, i8, i4, f, I2 x 7, f, I4, s1, s1, s1, d, i2, f, s2, f, B, B, I4, I4, s1, s1, s1, s2)
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const root = @import("root.zig");
const Header = root.Header;
const Diagnostic = root.Diagnostic;
const Error = root.Error;

pub const MAGIC = "PIGEON";
pub const LATEST = 8;
pub const UNREADABLE = "replay: not a Phigros++ replay of a version this one reads";
pub const NAMES = std.meta.fieldNames(Header);

/// how many of `Header`'s fields a version holds: 6 added those from `mods`, 7 those from `site`, 8 `skin`
pub fn count(of: u8) usize {
    return switch (of) {
        5 => std.meta.fieldIndex(Header, "mods").?,
        6 => std.meta.fieldIndex(Header, "site").?,
        7 => std.meta.fieldIndex(Header, "skin").?,
        else => NAMES.len,
    };
}

/// the version of a replay's data, null for anything this one does not read
pub fn version(data: []const u8) ?u8 {
    if (data.len <= MAGIC.len or !std.mem.startsWith(u8, data, MAGIC)) return null;
    return switch (data[MAGIC.len]) {
        5...LATEST => |v| v,
        else => null,
    };
}

/// the oldest version that says all of the header, which is the one written
pub fn oldest(h: *const Header) u8 {
    if (h.skin.len != 0) return 8;
    if (h.site.len != 0) return 7;
    if (h.mods != 0) return 6;
    return 5;
}

// the texts whose length takes 2 bytes (s2), the others take 1
fn Length(comptime name: []const u8) type {
    return if (std.mem.eql(u8, name, "files") or std.mem.eql(u8, name, "skin")) u16 else u8;
}

/// string.pack's words for the field `i` of `Header`: its argument follows the format's self and the magic
pub fn argument(comptime i: usize, comptime why: []const u8) []const u8 {
    return std.fmt.comptimePrint("bad argument #{d} to 'pack' ({s})", .{ i + 2, why });
}

fn take(comptime T: type, comptime Size: type, data: []const u8, at: *usize) ?T {
    switch (T) {
        []const u8 => {
            const len = take(Size, void, data, at) orelse return null;
            if (data.len - at.* < len) return null;
            at.* += len;
            return data[at.* - len .. at.*];
        },
        f32 => return @bitCast(take(u32, void, data, at) orelse return null),
        f64 => return @bitCast(take(u64, void, data, at) orelse return null),
        else => {
            if (data.len - at.* < @sizeOf(T)) return null;
            at.* += @sizeOf(T);
            return std.mem.readInt(T, data[at.* - @sizeOf(T) ..][0..@sizeOf(T)], .little);
        },
    }
}

/// the header and where the frames start. its texts are copied into the arena
pub fn read(arena: Allocator, data: []const u8, diag: *Diagnostic) Error!struct { Header, usize } {
    const fields = count(version(data) orelse return diag.refuse(UNREADABLE));
    var h: Header = undefined;
    var at: usize = MAGIC.len;
    inline for (NAMES, 0..) |name, i| {
        const T = @FieldType(Header, name);
        if (i >= fields) {
            @field(h, name) = if (T == []const u8) "" else 0;
        } else {
            const value = take(T, Length(name), data, &at) orelse return diag.refuse(root.MALFORMED);
            @field(h, name) = if (T == []const u8) try arena.dupe(u8, value) else value;
        }
    }
    return .{ h, at };
}

const TOO_LONG = "string length does not fit in given size";

/// appends the header as version `written` (`oldest(h)`, or what `gather` picked). a text too long for its length is
/// refused as string.pack does
pub fn write(gpa: Allocator, h: *const Header, written: u8, out: *std.ArrayList(u8), diag: *Diagnostic) Error!void {
    try out.appendSlice(gpa, MAGIC);
    inline for (NAMES, 0..) |name, i| if (i < count(written)) {
        const value = if (i == 0) written else @field(h, name);
        switch (@TypeOf(value)) {
            []const u8 => {
                const Size = Length(name);
                if (value.len > std.math.maxInt(Size)) return diag.refuse(comptime argument(i, TOO_LONG));
                try out.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToLittle(Size, @intCast(value.len))));
                try out.appendSlice(gpa, value);
            },
            f32 => try out.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToLittle(u32, @bitCast(value)))),
            f64 => try out.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToLittle(u64, @bitCast(value)))),
            else => |T| try out.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToLittle(T, value))),
        }
    };
}

/// a value a binding was given for a field, before string.pack's checks: `other` names the type of anything else
pub const Given = union(enum) { int: i64, float: f64, text: []const u8, other: []const u8 };

// h[name] == 0 or h[name] == "", how replayfile.lua tells a version's fields are not used
fn unset(given: Given) bool {
    return switch (given) {
        .int => |v| v == 0,
        .float => |v| v == 0,
        .text => |v| v.len == 0,
        .other => false,
    };
}

// luaL_checkinteger then string.pack's range, luaL_checknumber or luaL_checklstring then its length
fn checked(comptime name: []const u8, comptime i: usize, arena: Allocator, given: Given, diag: *Diagnostic) Error!@FieldType(Header, name) {
    const T = @FieldType(Header, name);
    const expected = if (T == []const u8) "string" else "number";
    switch (given) {
        .other => |kind| return diag.refusef(arena, "bad argument #{d} to 'pack' ({s} expected, got {s})", .{ i + 2, expected, kind }),
        .text => |text| if (T != []const u8) {
            const number = base.num.tonumber(text) orelse
                return diag.refuse(comptime argument(i, "number expected, got string"));
            return checked(name, i, arena, switch (number) {
                .int => |v| .{ .int = v },
                .float => |v| .{ .float = v },
            }, diag);
        },
        else => {},
    }
    switch (T) {
        // lua_tolstring's text of a number: "%d", or the float's shortest digits with ".0" when it reads as an integer
        []const u8 => {
            var text: std.Io.Writer.Allocating = .init(arena);
            const w = &text.writer;
            switch (given) {
                .text => |v| return if (v.len > std.math.maxInt(Length(name)))
                    diag.refuse(comptime argument(i, TOO_LONG))
                else
                    v,
                .int => |v| w.print("{d}", .{v}) catch return error.OutOfMemory,
                .float => |v| {
                    w.print("{d}", .{v}) catch return error.OutOfMemory;
                    if (std.mem.findNone(u8, text.written(), "-0123456789") == null) w.writeAll(".0") catch return error.OutOfMemory;
                },
                .other => unreachable,
            }
            return text.written();
        },
        f32, f64 => return switch (given) {
            // lua converts the integer to a double first, string.pack then rounds that to a float
            .int => |v| @floatCast(@as(f64, @floatFromInt(v))),
            .float => |v| @floatCast(v),
            else => unreachable,
        },
        else => {
            const v: i64 = switch (given) {
                .int => |v| v,
                .float => |v| whole: {
                    if (!(v >= -0x1p63 and v < 0x1p63) or v != @floor(v))
                        return diag.refuse(comptime argument(i, "number has no integer representation"));
                    break :whole @trunc(v);
                },
                else => unreachable,
            };
            return std.math.cast(T, v) orelse diag.refuse(comptime argument(i, if (@typeInfo(T).int.signedness == .signed) "integer overflow" else "unsigned overflow"));
        },
    }
}

/// a header from loose values, read as replayfile.lua's encode reads its table: `source.get(comptime name)` is the
/// `Given` of a field. only the fields of the version to write are read, and refused in string.pack's words
pub fn gather(arena: Allocator, source: anytype, diag: *Diagnostic) Error!Header {
    var written: u8 = LATEST;
    inline for (.{ "skin", "site", "mods" }) |added| {
        if (count(written - 1) == std.meta.fieldIndex(Header, added).? and unset(source.get(added))) written -= 1;
    }
    var h: Header = undefined;
    inline for (NAMES, 0..) |name, i| {
        const T = @FieldType(Header, name);
        @field(h, name) = if (i == 0)
            written
        else if (i < count(written))
            try checked(name, i, arena, source.get(name), diag)
        else if (T == []const u8) "" else 0;
    }
    return h;
}
