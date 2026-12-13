//! the editor's gestures as ops: each reads the document and appends ops, changing nothing but its table of ids (a new
//! object's id is ids' next, interned). ops are appended with the document's allocator. the readings both editors
//! share (hit tests, grids, a shader's uniforms) are here too
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const Value = base.Value;
const num = base.num;
const easing = @import("ease");
const fan = @import("fan");
const js = @import("js.zig");
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const Ids = doc_zig.Ids;
const Line = doc_zig.Line;
const List = doc_zig.List;
const Note = doc_zig.Note;
const Ev = doc_zig.Ev;
const Bpm = doc_zig.Bpm;
const Vec = doc_zig.Vec;
const Track = doc_zig.Track;
const Where = doc_zig.Where;
const Item = doc_zig.Item;
const TPB = doc_zig.TPB;
const time = @import("time.zig");
const apply_zig = @import("apply.zig");
const Key = apply_zig.Key;
const Op = apply_zig.Op;

const Error = base.Error;

/// a hold lasts at least one official tick (1/32 beat)
pub const HOLD_MIN = TPB / 32;
/// a new hold, half a beat
pub const HOLD = TPB / 2;
pub const DIVISORS = time.DIVISORS;
/// the steps notes are placed across a line at, in line units (a line is 18 of them across the screen)
pub const X_GRIDS = [_]f64{ 1, 0.5, 0.25, 1.8, 0.9, 0.45 };
/// the easings charts use most, in that order
pub const EASES = [_]f64{ 1, 4, 6, 2, 5, 9, 3, 7 };

/// a note or an event of a clip with its line's id as text. v's own id means nothing
pub const Entry = struct { list: List, line: []const u8, v: Item };
/// origin is the first start of its items
pub const Clip = struct { origin: f64, items: []const Entry };
/// what a bpm change leaves where it was: the notes' beats, or their time in seconds
pub const Keep = enum { beat, time };
pub const Edge = enum { start, end };
/// notes on one tick and side are on one spot when their x are about the same
pub const Spot = struct { beat: f64, above: bool };
/// a note of speed 1. hold counts for type 3 only, the id is made when null
pub const Place = struct { type: u8, beat: f64, x: f64, above: bool, hold: f64 = 0, id: ?Id = null };

// x is kept to 4 places: moved and mirrored notes would gather float noise
fn fixX(x: f64) f64 {
    return @floor(x * 1e4 + 0.5) / 1e4;
}

/// of a note or an event
pub fn startOf(v: Item) f64 {
    return switch (v) {
        .note => |n| n.beat,
        .ev => |e| e.start,
        else => unreachable,
    };
}

pub fn endOf(v: Item) f64 {
    return switch (v) {
        .note => |n| n.beat + n.hold,
        .ev => |e| e.end,
        else => unreachable,
    };
}

pub fn spot(n: Note) Spot {
    return .{ .beat = n.beat, .above = n.above };
}

pub fn sameSpot(a: Note, b: Note) bool {
    return a.beat == b.beat and a.above == b.above and @abs(a.x - b.x) < 1e-3;
}

fn newId(doc: *Doc, ids: *Ids) Allocator.Error!Id {
    var buf: [16]u8 = undefined;
    return doc.intern(ids.next(&buf));
}

// the document's order of its notes and events (line, list, index): a total order
fn earlier(_: void, a: Where, b: Where) bool {
    if (a.line != b.line) return a.line < b.line;
    if (a.list != b.list) return @backingInt(a.list) < @backingInt(b.list);
    return a.index < b.index;
}

// where the objects of sel are, in the document's order, each once (edit.lua's items). lines and bpm points are
// left out, and all but notes and events unless `all`
fn items(gpa: Allocator, doc: *const Doc, sel: []const Id, all: bool) Allocator.Error!std.ArrayList(Where) {
    var found: std.ArrayList(Where) = try .initCapacity(gpa, sel.len);
    for (sel) |id| {
        const at = doc.where(id) orelse continue;
        if (at.list != .bpm and at.list != .lines and (all or doc_zig.child(at.list))) found.appendAssumeCapacity(at);
    }
    std.sort.pdq(Where, found.items, {}, earlier);
    var kept: usize = 0;
    for (found.items) |at| {
        if (kept > 0 and std.meta.eql(found.items[kept - 1], at)) continue;
        found.items[kept] = at;
        kept += 1;
    }
    found.shrinkRetainingCapacity(kept);
    return found;
}

fn value(x: anytype) Value {
    return switch (@TypeOf(x)) {
        bool => .{ .bool = x },
        u8 => .{ .float = @floatFromInt(x) },
        else => .{ .float = x },
    };
}

// a set of the field when it changes (edit.lua's sets, one field)
fn set(doc: *Doc, out: *std.ArrayList(Op), id: Id, k: Key, old: anytype, v: @TypeOf(old)) Allocator.Error!void {
    if (old != v) try out.append(doc.gpa, .{ .set = .{ .id = id, .k = k, .v = value(v) } });
}

// deletes the notes of a line where `landing` notes are going
fn cleared(doc: *Doc, line: u32, landing: []const Note, out: *std.ArrayList(Op)) Allocator.Error!void {
    for (doc.lines.items[line].notes.items) |old| {
        for (landing) |n| if (sameSpot(old, n)) {
            try out.append(doc.gpa, .{ .del = old.id });
            break;
        };
    }
}

/// an easing at t from 0 to 1: its RPE number cropped from left to right, or its bezier (ease 0). refused where the
/// TS raises, on no easing of that number
pub fn curve(e: anytype, t: f64) error{Refused}!f64 {
    if (e.ease == 0) {
        const b: fan.curves.Bezier = .of(e.x1, e.y1, e.x2, e.y2);
        return b.eval(t);
    }
    if (!(e.ease >= 1 and e.ease <= easing.NAMES.len and @floor(e.ease) == e.ease)) return error.Refused;
    const n: u8 = @trunc(e.ease);
    if (e.left == 0 and e.right == 1) return easing.ease(n, t);
    const from, const to = .{ easing.ease(n, e.left), easing.ease(n, e.right) };
    if (from == to) return t;
    return (easing.ease(n, e.left + (e.right - e.left) * t) - from) / (to - from);
}

// the value of one layer of a track at a tick: before its first event that event's `from`, without events the
// track's blank on layer 0 and nothing on the others
fn layerValue(line: *const Line, track: Track, layer: u8, tick: f64) error{Refused}!?f64 {
    const evs = line.tracks[@backingInt(track)].items;
    var first: ?Ev = null;
    var last: ?Ev = null;
    // events are sorted by start: the last of the layer starting at or before tick
    for (evs) |e| {
        if (e.layer != layer) continue;
        if (first == null) first = e;
        if (e.start > tick) break;
        last = e;
    }
    const e = last orelse return if (first) |f| f.from else if (layer == 0) doc_zig.BLANK[@backingInt(track)] else null;
    if (tick >= e.end) return e.to;
    // a text holds its value until its end
    if (track == .text) return e.from;
    const t = try curve(e, (tick - e.start) / (e.end - e.start));
    if (track != .color) return e.from + (e.to - e.from) * t;
    // a colour blends each of its channels
    var mixed: f64 = 0;
    for ([_]f64{ 0x10000, 0x100, 1 }) |unit| {
        const a = @mod(@floor(e.from / unit), 256);
        const b = @mod(@floor(e.to / unit), 256);
        mixed += std.math.clamp(@round(a + (b - a) * t), 0, 255) * unit;
    }
    return mixed;
}

fn valueOf(line: *const Line, track: Track, tick: f64) error{Refused}!f64 {
    var sum = (try layerValue(line, track, 0, tick)).?;
    if (@backingInt(track) >= doc_zig.LAYERED) return sum;
    for (1..doc_zig.LAYERS) |layer| sum += (try layerValue(line, track, @intCast(layer), tick)) orelse 0;
    return sum;
}

/// the value of a track of a line at a tick, its layers added up, as bake makes it (before the first event, its
/// `from`). NaN where an event has no easing
pub fn valueAt(line: *const Line, track: Track, tick: f64) f64 {
    return valueOf(line, track, tick) catch std.math.nan(f64);
}

/// the value of one layer, NaN for a layer past 0 without events
pub fn layerAt(line: *const Line, track: Track, layer: u8, tick: f64) f64 {
    return (layerValue(line, track, layer, tick) catch null) orelse std.math.nan(f64);
}

/// a layer's value can be set at a tick unless the tick is inside one of its events
pub fn editableAt(line: *const Line, track: Track, layer: u8, tick: f64) bool {
    for (line.tracks[@backingInt(track)].items) |e| if (e.layer == layer and e.start < tick and tick < e.end) return false;
    return true;
}

// readings ---------------------------------------------------------------------------------------------------------

/// the note of a line nearest (tick, x) within dt ticks and dx across, a hold over its length. null for none
pub fn pick(line: *const Line, tick: f64, x: f64, dt: f64, dx: f64) ?Id {
    var best: ?Id = null;
    var near = std.math.inf(f64);
    for (line.notes.items) |n| {
        const t = if (tick < n.beat) n.beat - tick else if (tick > n.beat + n.hold) tick - n.beat - n.hold else 0;
        const d = num.max(t / dt, @abs(n.x - x) / dx);
        if (d <= 1 and d < near) {
            best, near = .{ n.id, d };
        }
    }
    return best;
}

/// the event of a layer of a track covering a tick, the latest starting when several do
pub fn eventAt(line: *const Line, track: Track, layer: u8, tick: f64) ?Id {
    var found: ?Id = null;
    for (line.tracks[@backingInt(track)].items) |e| {
        if (e.start > tick) break;
        if (e.layer == layer and tick <= e.end) found = e.id;
    }
    return found;
}

/// the events of a line's tracks touching ticks t0 to t1
pub fn eventsIn(arena: Allocator, line: *const Line, t0: f64, t1: f64) Allocator.Error![]Id {
    var out: std.ArrayList(Id) = .empty;
    for (line.tracks) |track| for (track.items) |e| {
        if (e.start <= t1 and e.end >= t0) try out.append(arena, e.id);
    };
    return out.items;
}

/// the nearest x on a grid of `grid` line units
pub fn snapX(x: f64, grid: f64) f64 {
    if (!(grid > 0)) return x;
    return fixX(num.round(x / grid) * grid);
}

/// the next tick on a 1/divisor beat grid after tick (dir 1) or before it (dir -1)
pub fn step(tick: f64, divisor: f64, dir: f64) f64 {
    const size = TPB / divisor;
    const k = tick / size;
    return time.round((if (dir > 0) @floor(k + 1e-9) + 1 else @ceil(k - 1e-9) - 1) * size);
}

/// the ids of a line's notes of a type
pub fn selectType(arena: Allocator, doc: *const Doc, line: Id, @"type": u8) Error![]Id {
    const in = &doc.lines.items[doc.lineAt(line) orelse return error.Refused];
    var out: std.ArrayList(Id) = .empty;
    for (in.notes.items) |n| if (n.type == @"type") try out.append(arena, n.id);
    return out.items;
}

/// a uniform of a shader: its name, its size (1, 2 or 4 floats) and the value it starts from
pub const Uniform = struct { name: []const u8, n: u8, default: Vec, min: ?f64 = null, max: ?f64 = null };

/// the uniform lines of the presets' shaders, which the game and the site ship whole
const PRESETS = .{
    .{ "chromatic", "uniform float sampleCount; // %3% int 1..64\nuniform float power; // %0.01%" },
    .{ "circleBlur", "uniform float size; // %10.0%" },
    .{ "fisheye", "uniform float power; // %-0.1%" },
    .{ "glitch", "uniform float power; // %0.03%\nuniform float rate; // %0.6% 0..1\nuniform float speed; // %5.0%\nuniform float blockCount; // %30.5%\nuniform float colorRate; // %0.01% 0..1" },
    .{ "grayscale", "uniform float factor; // %1.0% 0..1" },
    .{ "noise", "uniform float seed; // %81.0%\nuniform float power; // %0.03% 0..1" },
    .{ "pixel", "uniform float size; // %10.0%" },
    .{ "radialBlur", "uniform float centerX; // %0.5% 0..1\nuniform float centerY; // %0.5% 0..1\nuniform float power; // %0.01% 0..1\nuniform float sampleCount; // %6% int 1..64" },
    .{ "shockwave", "uniform float progress; // %0.2% 0..1\nuniform float centerX; // %0.5% 0..1\nuniform float centerY; // %0.5% 0..1\nuniform float width; // %0.1%\nuniform float distortion; // %0.8%\nuniform float expand; // %10.0%" },
    .{ "vignette", "uniform vec4 color; // %0.0, 0.0, 0.0, 1.0%\nuniform float extend; // %0.25% 0..1\nuniform float radius; // %15.0%" },
};

/// the names of the presets
pub const SHADERS = names: {
    var all: [PRESETS.len][]const u8 = undefined;
    for (PRESETS, &all) |p, *name| name.* = p[0];
    break :names all;
};

/// a preset's uniform lines, null for no preset of that name
pub fn preset(name: []const u8) ?[]const u8 {
    inline for (PRESETS) |p| if (std.mem.eql(u8, p[0], name)) return p[1];
    return null;
}

/// the uniforms an effect sets of a preset (by its name) or of a shader's text: float, vec2 and vec4 uniforms but
/// time, screenSize and UVScale, which the players give. `// %a, b% lo..hi` gives the default and range, a colour's
/// in 0 to 255 as extra.json counts it
pub fn uniforms(arena: Allocator, shader: []const u8) Allocator.Error![]Uniform {
    const source = preset(shader) orelse shader;
    var out: std.ArrayList(Uniform) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, "uniform ")) continue;
        var words = std.mem.tokenizeAny(u8, line["uniform ".len..], " \t;");
        const kind = words.next() orelse continue;
        const name = words.next() orelse continue;
        const n: u8 = if (std.mem.eql(u8, kind, "float")) 1 else if (std.mem.eql(u8, kind, "vec2")) 2 else if (std.mem.eql(u8, kind, "vec4")) 4 else continue;
        if (std.mem.eql(u8, name, "time") or std.mem.eql(u8, name, "screenSize") or std.mem.eql(u8, name, "UVScale")) continue;
        var u: Uniform = .{ .name = try arena.dupe(u8, name), .n = n, .default = .{ .n = n } };
        if (std.mem.findScalar(u8, line, '%')) |a| if (std.mem.findScalarPos(u8, line, a + 1, '%')) |b| {
            var parts = std.mem.tokenizeAny(u8, line[a + 1 .. b], ", ");
            var i: usize = 0;
            // a colour's channels count 0 to 255 in extra.json, 0 to 1 in the shader
            const unit: f64 = if (n == 4) 255 else 1;
            while (parts.next()) |p| : (i += 1) if (i < 4) {
                u.default.v[i] = (std.fmt.parseFloat(f64, p) catch 0) * unit;
            };
            const rest = std.mem.trim(u8, line[b + 1 ..], " ");
            if (std.mem.find(u8, rest, "..")) |dots| {
                const lo = std.mem.trim(u8, rest[0..dots], " int");
                u.min = std.fmt.parseFloat(f64, lo) catch null;
                u.max = std.fmt.parseFloat(f64, std.mem.trim(u8, rest[dots + 2 ..], " ")) catch null;
            }
        };
        try out.append(arena, u);
    }
    return out.items;
}

// notes ------------------------------------------------------------------------------------------------------------

/// a note already on its spot is deleted
pub fn placeNote(doc: *Doc, ids: *Ids, line: Id, at: Place, out: *std.ArrayList(Op)) Error!void {
    const note: Note = .{
        .id = at.id orelse try newId(doc, ids),
        .type = at.type,
        .beat = at.beat,
        .x = at.x,
        .above = at.above,
        .hold = if (at.type == 3) num.max(HOLD_MIN, at.hold) else 0,
        .speed = 1,
    };
    try cleared(doc, doc.lineAt(line) orelse return error.Refused, &.{note}, out);
    try out.append(doc.gpa, .{ .put = .{ .list = .notes, .in = line, .v = .{ .note = note } } });
}

pub fn setHold(doc: *Doc, ids: *Ids, id: Id, hold: f64, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    const at = doc.where(id) orelse return;
    if (at.list != .notes) return;
    const n = doc.itemAt(at).note;
    try set(doc, out, n.id, .hold, n.hold, num.max(HOLD_MIN, hold));
}

/// moves the selection in time, what starts at or after tick 0 never before it.
/// notes also across (dx) and to another line
pub fn move(doc: *Doc, ids: *Ids, sel: []const Id, d_tick: f64, dx: f64, to: ?Id, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    var found = try items(doc.gpa, doc, sel, false);
    defer found.deinit(doc.gpa);
    var first = std.math.inf(f64);
    for (found.items) |at| {
        const start = startOf(doc.itemAt(at));
        if (start >= 0) first = num.min(first, start);
    }
    const d = num.max(d_tick, -first);
    for (found.items) |at| switch (doc.itemAt(at)) {
        .note => |v| {
            var n = v;
            n.beat = v.beat + d;
            n.x = fixX(v.x + dx);
            if (to == null or to.? == doc.lines.items[at.line].id) {
                try set(doc, out, v.id, .beat, v.beat, n.beat);
                try set(doc, out, v.id, .x, v.x, n.x);
            } else try out.append(doc.gpa, .{ .put = .{ .list = .notes, .in = to, .v = .{ .note = n } } });
        },
        .ev => |v| {
            try set(doc, out, v.id, .start, v.start, v.start + d);
            try set(doc, out, v.id, .end, v.end, v.end + d);
        },
        else => unreachable,
    };
}

pub fn flipSide(doc: *Doc, ids: *Ids, sel: []const Id, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    var found = try items(doc.gpa, doc, sel, false);
    defer found.deinit(doc.gpa);
    for (found.items) |at| if (at.list == .notes) {
        const n = doc.itemAt(at).note;
        try set(doc, out, n.id, .above, n.above, !n.above);
    };
}

pub fn mirror(doc: *Doc, ids: *Ids, sel: []const Id, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    var found = try items(doc.gpa, doc, sel, false);
    defer found.deinit(doc.gpa);
    for (found.items) |at| if (at.list == .notes) {
        const n = doc.itemAt(at).note;
        try set(doc, out, n.id, .x, n.x, fixX(-n.x));
    };
}

/// a hold needs a length, the others none
pub fn setType(doc: *Doc, ids: *Ids, sel: []const Id, @"type": u8, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    var found = try items(doc.gpa, doc, sel, false);
    defer found.deinit(doc.gpa);
    for (found.items) |at| if (at.list == .notes) {
        const n = doc.itemAt(at).note;
        try set(doc, out, n.id, .type, n.type, @"type");
        try set(doc, out, n.id, .hold, n.hold, if (@"type" == 3) num.max(n.hold, HOLD) else 0);
    };
}

/// sets one field of every object of sel that has it, those holding it already left alone. a note's x is kept to
/// 4 places. refused for a value of the wrong type
pub fn setFields(doc: *Doc, ids: *Ids, sel: []const Id, k: Key, v: Value, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    var found = try items(doc.gpa, doc, sel, true);
    defer found.deinit(doc.gpa);
    // the lines of sel too, which no other gesture of a selection takes
    for (sel) |id| if (doc.where(id)) |at| if (at.list == .lines) try found.append(doc.gpa, at);
    for (found.items) |at| switch (doc.itemAt(at)) {
        inline else => |o| {
            const info = @typeInfo(@TypeOf(o)).@"struct";
            inline for (info.field_names, info.field_types) |name, F| {
                if (comptime std.mem.eql(u8, name, "id")) continue;
                if (k == @field(Key, name)) {
                    var x = try doc_zig.readValue(doc, at.list, F, name, v) orelse return error.Refused;
                    if (F == f64 and @TypeOf(o) == Note and k == .x) x = fixX(x);
                    // a vector's value is the caller's, which outlives the ops
                    const given = if (F == Vec) v else try doc_zig.valueOf(doc.gpa, doc, at.list, name, x);
                    if (!doc_zig.eql(@field(o, name), x)) try out.append(doc.gpa, .{ .set = .{ .id = o.id, .k = k, .v = given } });
                }
            }
        },
    };
}

/// the notes and events of sel on a 1/divisor beat grid: notes' starts and ends, events' starts and ends
pub fn quantize(doc: *Doc, ids: *Ids, sel: []const Id, divisor: f64, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    var found = try items(doc.gpa, doc, sel, false);
    defer found.deinit(doc.gpa);
    for (found.items) |at| switch (doc.itemAt(at)) {
        .note => |n| {
            const beat = time.snap(n.beat, divisor);
            try set(doc, out, n.id, .beat, n.beat, beat);
            if (n.type == 3) try set(doc, out, n.id, .hold, n.hold, num.max(HOLD_MIN, time.snap(n.beat + n.hold, divisor) - beat));
        },
        .ev => |e| {
            const start = time.snap(e.start, divisor);
            try set(doc, out, e.id, .start, e.start, start);
            try set(doc, out, e.id, .end, e.end, num.max(start, time.snap(e.end, divisor)));
        },
        else => unreachable,
    };
}

/// a copy of each note of sel mirrored across the line's middle, at its own beat. notes at the middle have none
pub fn twin(doc: *Doc, ids: *Ids, sel: []const Id, made: *std.ArrayList(Id), out: *std.ArrayList(Op)) Error!void {
    var found = try items(doc.gpa, doc, sel, false);
    defer found.deinit(doc.gpa);
    var landing: std.ArrayList(Note) = .empty;
    defer landing.deinit(doc.gpa);
    var line: ?u32 = null;
    for (found.items, 0..) |at, i| {
        if (at.list != .notes) continue;
        var n = doc.itemAt(at).note;
        if (@abs(n.x) < 1e-3) continue;
        n.x = fixX(-n.x);
        n.id = try newId(doc, ids);
        try landing.append(doc.gpa, n);
        line = at.line;
        // a line's twins land together, which clears the notes under them first
        const last = i + 1 == found.items.len or found.items[i + 1].line != at.line or found.items[i + 1].list != .notes;
        if (!last) continue;
        try cleared(doc, line.?, landing.items, out);
        const in = doc.lines.items[line.?].id;
        for (landing.items) |t| {
            try out.append(doc.gpa, .{ .put = .{ .list = .notes, .in = in, .v = .{ .note = t } } });
            try made.append(doc.gpa, t.id);
        }
        landing.clearRetainingCapacity();
    }
}

/// notes of `type` every 1/divisor beat strictly between notes a and b of one line, their x going from a's to b's
/// along `ease`, on a's side
pub fn fill(doc: *Doc, ids: *Ids, a: Id, b: Id, divisor: f64, @"type": u8, ease: f64, made: *std.ArrayList(Id), out: *std.ArrayList(Op)) Error!void {
    const wa = doc.where(a) orelse return error.Refused;
    const wb = doc.where(b) orelse return error.Refused;
    if (wa.list != .notes or wb.list != .notes or wa.line != wb.line or !(divisor >= 1) or @"type" < 1 or @"type" > 4) return error.Refused;
    var na = doc.itemAt(wa).note;
    var nb = doc.itemAt(wb).note;
    if (nb.beat < na.beat) std.mem.swap(Note, &na, &nb);
    const size = TPB / divisor;
    const shape: Ev = .{ .id = .none, .start = 0, .end = 1, .from = 0, .to = 1, .ease = ease };
    var landing: std.ArrayList(Note) = .empty;
    defer landing.deinit(doc.gpa);
    var tick = step(na.beat, divisor, 1);
    while (tick < nb.beat) : (tick = time.round(tick + size)) {
        const y = try curve(shape, (tick - na.beat) / (nb.beat - na.beat));
        try landing.append(doc.gpa, .{
            .id = try newId(doc, ids),
            .type = @"type",
            .beat = tick,
            .hold = if (@"type" == 3) HOLD_MIN else 0,
            .x = fixX(na.x + (nb.x - na.x) * y),
            .above = na.above,
            .speed = 1,
        });
    }
    try cleared(doc, wa.line, landing.items, out);
    const in = doc.lines.items[wa.line].id;
    for (landing.items) |n| {
        try out.append(doc.gpa, .{ .put = .{ .list = .notes, .in = in, .v = .{ .note = n } } });
        try made.append(doc.gpa, n.id);
    }
}

// events -----------------------------------------------------------------------------------------------------------

// a flat linear event of a layer holding the track's value at its start, or going to `to`
fn born(doc: *Doc, line: u32, track: Track, layer: u8, start: f64, end: f64, id: Id, to: ?f64, out: *std.ArrayList(Op)) Error!void {
    const in = &doc.lines.items[line];
    const from = (try layerValue(in, track, layer, start)) orelse 0;
    const v: Ev = .{ .id = id, .start = start, .end = end, .from = from, .to = to orelse from, .ease = 1, .layer = layer };
    if (!doc_zig.valid(doc_zig.listOf(track), .{ .ev = v })) return error.Refused;
    try out.append(doc.gpa, .{ .put = .{ .list = doc_zig.listOf(track), .in = in.id, .v = .{ .ev = v } } });
}

/// the id is made when null
pub fn makeEvent(doc: *Doc, ids: *Ids, line: Id, track: Track, layer: u8, start: f64, end: f64, id: ?Id, out: *std.ArrayList(Op)) Error!void {
    const made = id orelse try newId(doc, ids);
    const at = doc.lineAt(line) orelse return error.Refused;
    try born(doc, at, track, layer, js.min(start, end), js.max(start, end), made, null, out);
}

/// one edge of an event, stopping at the other
pub fn moveEdge(doc: *Doc, ids: *Ids, id: Id, edge: Edge, tick: f64, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    const at = doc.where(id) orelse return;
    if (!doc_zig.isTrack(at.list)) return;
    const e = doc.itemAt(at).ev;
    switch (edge) {
        .start => try set(doc, out, e.id, .start, e.start, js.min(tick, e.end)),
        .end => try set(doc, out, e.id, .end, e.end, js.max(tick, e.start)),
    }
}

/// a line dragged on the stage at the playhead, a value per track (by @intFromEnum(Track), null for none) of one
/// layer: events of it ending or starting there follow, else a jump
pub fn setValueAt(doc: *Doc, ids: *Ids, line: Id, tick: f64, layer: u8, values: [doc_zig.TRACKS.len]?f64, out: *std.ArrayList(Op)) Error!void {
    for (values, doc_zig.TRACKS) |given, track| {
        const v = given orelse continue;
        const at = doc.lineAt(line) orelse return error.Refused;
        var edges = false;
        for (doc.lines.items[at].tracks[@backingInt(track)].items) |e| {
            if (e.layer != layer or e.start != tick and e.end != tick) continue;
            edges = true;
            if (e.end == tick) try set(doc, out, e.id, .to, e.to, v);
            if (e.start == tick and e.start < e.end) try set(doc, out, e.id, .from, e.from, v);
        }
        if (edges) continue;
        const in = &doc.lines.items[at];
        if (!editableAt(in, track, layer, tick) or try layerValue(in, track, layer, tick) == v) continue;
        try born(doc, at, track, layer, tick, tick, try newId(doc, ids), v, out);
    }
}

// both kinds ---------------------------------------------------------------------------------------------------------

/// deletes the objects of sel but lines and bpm points: an effect or a video with its vars
pub fn remove(doc: *Doc, ids: *Ids, sel: []const Id, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    var found = try items(doc.gpa, doc, sel, true);
    defer found.deinit(doc.gpa);
    for (found.items) |at| {
        const id = doc_zig.idOf(doc.itemAt(at));
        if (at.list == .effects or at.list == .videos) {
            for (doc.vars.items) |x| if (x.of == id) try out.append(doc.gpa, .{ .del = x.id });
        }
        try out.append(doc.gpa, .{ .del = id });
    }
}

/// the clip's texts are the document's
pub fn copy(arena: Allocator, doc: *const Doc, sel: []const Id) Allocator.Error!Clip {
    return clipOf(arena, doc, sel, num.min);
}

// edit.lua's copy takes math.min, clone of edit.ts Math.min
fn clipOf(arena: Allocator, doc: *const Doc, sel: []const Id, comptime min: fn (f64, f64) f64) Allocator.Error!Clip {
    var found = try items(arena, doc, sel, false);
    const entries = try arena.alloc(Entry, found.items.len);
    var origin = std.math.inf(f64);
    for (found.items, entries) |at, *entry| {
        entry.* = .{ .list = at.list, .line = doc.text(doc.lines.items[at.line].id), .v = doc.itemAt(at) };
        origin = min(origin, startOf(entry.v));
    }
    found.deinit(arena);
    return .{ .origin = origin, .items = entries };
}

// a new object of a clip, `to` its line's index
const Made = struct { list: List, to: u32, v: Item };

// puts the clip's objects `shift` later, each on `onto` or its own line when null, if that line exists
fn place(doc: *Doc, ids: *Ids, clip: *const Clip, shift: f64, onto: ?Id, made_ids: *std.ArrayList(Id), out: *std.ArrayList(Op)) Error!void {
    const gpa = doc.gpa;
    var made: std.ArrayList(Made) = try .initCapacity(gpa, clip.items.len);
    defer made.deinit(gpa);
    // the landing lines in the order their first note comes
    var order: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    defer order.deinit(gpa);
    for (clip.items) |i| {
        const line = onto orelse doc.names.get(i.line) orelse continue;
        const to = doc.lineAt(line) orelse continue;
        var v = i.v;
        switch (v) {
            .note => |*n| {
                n.beat = n.beat + shift;
                n.id = try newId(doc, ids);
            },
            .ev => |*e| {
                e.start = e.start + shift;
                e.end = e.end + shift;
                e.id = try newId(doc, ids);
            },
            else => unreachable,
        }
        made.appendAssumeCapacity(.{ .list = i.list, .to = to, .v = v });
        if (i.list == .notes) try order.put(gpa, to, {});
    }
    var landing: std.ArrayList(Note) = .empty;
    defer landing.deinit(gpa);
    for (order.keys()) |line| {
        landing.clearRetainingCapacity();
        for (made.items) |m| if (m.list == .notes and m.to == line) try landing.append(gpa, m.v.note);
        try cleared(doc, line, landing.items, out);
    }
    try out.ensureUnusedCapacity(gpa, made.items.len);
    try made_ids.ensureUnusedCapacity(gpa, made.items.len);
    for (made.items) |m| {
        out.appendAssumeCapacity(.{ .put = .{ .list = m.list, .in = doc.lines.items[m.to].id, .v = m.v } });
        made_ids.appendAssumeCapacity(doc_zig.idOf(m.v));
    }
}

/// pastes at a tick: a clip from one line goes to `line`, else each object to its own line.
/// made takes the ids of the new objects, to select them
pub fn paste(doc: *Doc, ids: *Ids, clip: *const Clip, tick: f64, line: Id, made: *std.ArrayList(Id), out: *std.ArrayList(Op)) Error!void {
    const one = clip.items.len > 0 and for (clip.items[1..]) |i| {
        if (!std.mem.eql(u8, i.line, clip.items[0].line)) break false;
    } else true;
    try place(doc, ids, clip, tick - clip.origin, if (one) line else null, made, out);
}

/// copies the selection to start `step` ticks after its last tick, on its own lines
pub fn clone(doc: *Doc, ids: *Ids, sel: []const Id, gap: f64, made: *std.ArrayList(Id), out: *std.ArrayList(Op)) Error!void {
    var scratch: std.heap.ArenaAllocator = .init(doc.gpa);
    defer scratch.deinit();
    const clip = try clipOf(scratch.allocator(), doc, sel, js.min);
    var last = -std.math.inf(f64);
    for (clip.items) |i| last = js.max(last, endOf(i.v));
    try place(doc, ids, &clip, last - clip.origin + gap, null, made, out);
}

/// the ids of every note and event of a line, refused for a line the document lacks
pub fn selectAll(arena: Allocator, doc: *const Doc, line: Id) Error![]Id {
    const in = &doc.lines.items[doc.lineAt(line) orelse return error.Refused];
    var count = in.notes.items.len;
    for (in.tracks) |track| count += track.items.len;
    const out = try arena.alloc(Id, count);
    var i: usize = 0;
    for (in.notes.items) |n| {
        out[i] = n.id;
        i += 1;
    }
    for (in.tracks) |track| for (track.items) |e| {
        out[i] = e.id;
        i += 1;
    };
    return out;
}

/// the notes touching a box, its ranges in order
pub fn notesIn(arena: Allocator, line: *const Line, t0: f64, t1: f64, x0: f64, x1: f64) Allocator.Error![]Id {
    var out: std.ArrayList(Id) = .empty;
    for (line.notes.items) |n| {
        if (n.beat <= t1 and endOf(.{ .note = n }) >= t0 and n.x >= x0 and n.x <= x1) try out.append(arena, n.id);
    }
    return out.items;
}

// lines and timing ---------------------------------------------------------------------------------------------------

/// a line after the last, returns its id. one made `like` another starts where that one is at `tick`, its parent
/// the same
pub fn addLine(doc: *Doc, ids: *Ids, like: ?Id, tick: f64, out: *std.ArrayList(Op)) Error!Id {
    const id = try newId(doc, ids);
    const lines = doc.lines.items;
    const z = (if (lines.len > 0) lines[lines.len - 1].z else -1) + 1;
    var line: doc_zig.Head = .{ .id = id, .z = z };
    const from: ?*const Line = if (like) |l| &lines[doc.lineAt(l) orelse return error.Refused] else null;
    if (from) |l| {
        line.parent = l.parent;
        line.turns = l.turns;
    }
    try out.append(doc.gpa, .{ .put = .{ .list = .lines, .in = null, .v = .{ .line = line } } });
    const l = from orelse return id;
    for (doc_zig.TRACKS[0..doc_zig.LAYERED]) |track| {
        const v = try valueOf(l, track, tick);
        if (v == doc_zig.BLANK[@backingInt(track)]) continue;
        const e: Ev = .{ .id = try newId(doc, ids), .start = tick, .end = tick, .from = v, .to = v, .ease = 1 };
        try out.append(doc.gpa, .{ .put = .{ .list = doc_zig.listOf(track), .in = id, .v = .{ .ev = e } } });
    }
    return id;
}

/// the line goes with its notes and events, the lines moving with it move alone from then on
pub fn removeLine(doc: *Doc, ids: *Ids, id: Id, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    for (doc.lines.items) |l| if (l.parent == id) try out.append(doc.gpa, .{ .set = .{ .id = l.id, .k = .parent, .v = .{ .string = "" } } });
    try out.append(doc.gpa, .{ .del = id });
}

/// moves a line to `index` among the others, with a z between its new neighbours
pub fn reorder(doc: *Doc, ids: *Ids, id: Id, index: usize, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    const lines = doc.lines.items;
    const self = doc.lineAt(id) orelse return error.Refused;
    // rest, the lines without it: rest[i] is lines[i] before it, lines[i + 1] from it on
    const rest = lines.len - 1;
    const before: ?f64 = if (index >= 1 and index - 1 < rest) lines[skip(self, index - 1)].z else null;
    const after: ?f64 = if (index < rest) lines[skip(self, index)].z else null;
    const to = if (before != null and after != null)
        (before.? + after.?) / 2
    else if (before) |b| b + 1 else (after orelse 1) - 1;
    try set(doc, out, id, .z, lines[self].z, to);
}

fn skip(self: u32, i: usize) usize {
    return if (i < self) i else i + 1;
}

// effects, videos and files --------------------------------------------------------------------------------------------

/// an effect from start to end of a preset or a shader file, returns its id
pub fn addEffect(doc: *Doc, ids: *Ids, start: f64, end: f64, shader: []const u8, out: *std.ArrayList(Op)) Error!Id {
    const id = try newId(doc, ids);
    const e: doc_zig.Effect = .{ .id = id, .start = js.min(start, end), .end = js.max(start, end), .shader = try doc.intern(shader) };
    try out.append(doc.gpa, .{ .put = .{ .list = .effects, .in = null, .v = .{ .effect = e } } });
    return id;
}

/// a video playing from a beat, returns its id
pub fn addVideo(doc: *Doc, ids: *Ids, beat: f64, file: []const u8, out: *std.ArrayList(Op)) Error!Id {
    const id = try newId(doc, ids);
    try out.append(doc.gpa, .{ .put = .{ .list = .videos, .in = null, .v = .{ .video = .{ .id = id, .beat = beat, .file = try doc.intern(file) } } } });
    return id;
}

// the span a var of an effect or a video covers: the effect's, or the video's start on
fn spanOf(doc: *const Doc, of: Id) ?[2]f64 {
    const at = doc.where(of) orelse return null;
    return switch (doc.itemAt(at)) {
        .effect => |e| .{ e.start, e.end },
        .video => |v| .{ v.beat, v.beat },
        else => null,
    };
}

/// the uniform (or a video's alpha or dim) `name` of an effect or a video going from `from` to `to` along `ease`
/// over its whole time, held when they are the same. the vars it had are replaced
pub fn setVar(doc: *Doc, ids: *Ids, of: Id, name: []const u8, from: Vec, to: Vec, ease: f64, out: *std.ArrayList(Op)) Error!void {
    const span = spanOf(doc, of) orelse return error.Refused;
    if (from.n != to.n) return error.Refused;
    try clearVar(doc, ids, of, name, out);
    const v: doc_zig.Var = .{ .id = try newId(doc, ids), .of = of, .name = try doc.intern(name), .start = span[0], .end = span[1], .from = from, .to = to, .ease = ease };
    try out.append(doc.gpa, .{ .put = .{ .list = .vars, .in = null, .v = .{ .variable = v } } });
}

/// an effect's or a video's var back to its default
pub fn clearVar(doc: *Doc, ids: *Ids, of: Id, name: []const u8, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    const named = doc.names.get(name) orelse return;
    for (doc.vars.items) |x| if (x.of == of and x.name == named) try out.append(doc.gpa, .{ .del = x.id });
}

/// a file of the project by its name, the one of that name replaced
pub fn putFile(doc: *Doc, ids: *Ids, name: []const u8, hash: []const u8, size: f64, mime: []const u8, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    const id = try doc.intern(name);
    if (!doc_zig.owned(id)) return error.Refused;
    if (doc.where(id)) |at| if (at.list != .files) return error.Refused;
    const f: doc_zig.File = .{ .id = id, .hash = try doc.intern(hash), .size = size, .mime = try doc.intern(mime) };
    try out.append(doc.gpa, .{ .put = .{ .list = .files, .in = null, .v = .{ .file = f } } });
}

/// the stage's keys (dim, aspect, forceAspect, uiFix, legacy, rpe) that change
pub fn setStage(doc: *Doc, ids: *Ids, k: Key, v: Value, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    inline for (@typeInfo(doc_zig.Stage).@"struct".field_names) |name| if (k == @field(Key, name)) {
        const old = @field(doc.stage, name);
        const x = try doc_zig.readValue(doc, .bpm, @TypeOf(old), name, v) orelse return error.Refused;
        if (!doc_zig.eql(old, x)) try out.append(doc.gpa, .{ .set = .{ .id = .root, .k = k, .v = value(x) } });
        return;
    };
    return error.Refused;
}

// with `next` as the bpm list, sets every note, event and later bpm point to the tick that keeps its time in seconds.
// `edited` is the point the caller changed, which keeps what it was given. next is sorted and changed
fn keepTime(doc: *Doc, next: []Bpm, edited: ?Id, out: *std.ArrayList(Op)) Error!void {
    const gpa = doc.gpa;
    const old = try time.tempo(gpa, doc.bpm.items);
    defer gpa.free(old);
    const secs = try gpa.alloc(f64, doc.bpm.items.len);
    defer gpa.free(secs);
    for (doc.bpm.items, secs) |b, *sec| sec.* = time.secOf(old, b.beat);
    // sortSet, a total order but for two points of one id (sort.block is stable as the TS's sort)
    std.sort.block(Bpm, next, doc, struct {
        fn lessThan(d: *Doc, a: Bpm, b: Bpm) bool {
            return a.beat < b.beat or (a.beat == b.beat and std.mem.lessThan(u8, d.text(a.id), d.text(b.id)));
        }
    }.lessThan);
    // the marks of next[0..j] are marks[0..j], made as its beats are set
    const marks = try gpa.alloc(time.Mark, next.len);
    defer gpa.free(marks);
    for (next, 0..) |*b, j| {
        if (j == 0) {
            marks[0] = .{ .tick = 0, .sec = 0, .bpm = b.bpm };
            continue;
        }
        if (b.id != edited) {
            var sec = std.math.nan(f64);
            for (doc.bpm.items, secs) |o, s| if (o.id == b.id) {
                sec = s;
            };
            const beat = time.tickOf(marks[0..j], sec);
            try set(doc, out, b.id, .beat, b.beat, beat);
            b.beat = beat;
        }
        marks[j] = .{ .tick = b.beat, .sec = time.secOf(marks[0..j], b.beat), .bpm = b.bpm };
    }
    const At = struct {
        old: []const time.Mark,
        marks: []const time.Mark,
        // markAt of the TS reads a mark of an empty list and raises
        fn of(self: @This(), tick: f64) error{Refused}!f64 {
            if (self.old.len == 0 or self.marks.len == 0) return error.Refused;
            return time.tickOf(self.marks, time.secOf(self.old, tick));
        }
    };
    const at: At = .{ .old = old, .marks = marks };
    for (doc.lines.items) |*line| {
        for (line.notes.items) |n| {
            const beat = try at.of(n.beat);
            // js `n.hold && …`: 0 and NaN stay
            const hold = if (n.hold == 0 or std.math.isNan(n.hold)) n.hold else try at.of(n.beat + n.hold) - beat;
            try set(doc, out, n.id, .beat, n.beat, beat);
            try set(doc, out, n.id, .hold, n.hold, hold);
        }
        for (line.tracks) |track| for (track.items) |e| try spans(doc, at, e, out);
    }
    for (doc.effects.items) |e| try spans(doc, at, e, out);
    for (doc.vars.items) |x| try spans(doc, at, x, out);
    for (doc.videos.items) |v| try set(doc, out, v.id, .beat, v.beat, try at.of(v.beat));
}

// an object's start and end at the ticks keeping their time
fn spans(doc: *Doc, at: anytype, o: anytype, out: *std.ArrayList(Op)) Error!void {
    const start = try at.of(o.start);
    const end = try at.of(o.end);
    try set(doc, out, o.id, .start, o.start, start);
    try set(doc, out, o.id, .end, o.end, end);
}

// a bpm change: keepTime when keep is .time, of the document's points as `change(next, len)` leaves them (next has
// room for one more point, change gives the count)
fn retimed(doc: *Doc, keep: Keep, edited: ?Id, out: *std.ArrayList(Op), change: anytype, arg: anytype) Error!void {
    if (keep != .time) return;
    const next = try doc.gpa.alloc(Bpm, doc.bpm.items.len + 1);
    defer doc.gpa.free(next);
    @memcpy(next[0..doc.bpm.items.len], doc.bpm.items);
    try keepTime(doc, next[0..change(next, doc.bpm.items.len, arg)], edited, out);
}

fn added(next: []Bpm, len: usize, b: Bpm) usize {
    next[len] = b;
    return len + 1;
}

fn moved(next: []Bpm, len: usize, b: Bpm) usize {
    for (next[0..len]) |*o| if (o.id == b.id) {
        o.beat = b.beat;
    };
    return len;
}

fn retuned(next: []Bpm, len: usize, b: Bpm) usize {
    for (next[0..len]) |*o| if (o.id == b.id) {
        o.bpm = b.bpm;
    };
    return len;
}

fn dropped(next: []Bpm, len: usize, id: Id) usize {
    var n: usize = 0;
    for (next[0..len]) |o| if (o.id != id) {
        next[n] = o;
        n += 1;
    };
    return n;
}

/// a bpm point fits at a beat strictly between its neighbours, the first point staying at the start.
/// id names the point being moved, null for a new one
pub fn bpmFits(doc: *const Doc, beat: f64, id: ?Id) bool {
    const bpm = doc.bpm.items;
    // i is a js index: -1 for an unknown id
    var i: isize = -1;
    if (id) |want| {
        for (bpm, 0..) |b, k| if (b.id == want) {
            i = @intCast(k);
            break;
        };
    } else {
        var k = bpm.len;
        while (k > 0) : (k -= 1) if (bpm[k - 1].beat < beat) break;
        i = @intCast(k);
    }
    if (i < 1) return false;
    const before = bpm[@intCast(i - 1)];
    const a: usize = @intCast(if (id == null) i else i + 1);
    return beat > before.beat and (a >= bpm.len or beat < bpm[a].beat);
}

/// nothing where it does not fit. the id is made when null
pub fn addBpm(doc: *Doc, ids: *Ids, beat: f64, bpm: f64, keep: Keep, id: ?Id, out: *std.ArrayList(Op)) Error!void {
    const b: Bpm = .{ .id = id orelse try newId(doc, ids), .beat = beat, .bpm = bpm };
    if (!bpmFits(doc, beat, null)) return;
    try out.append(doc.gpa, .{ .put = .{ .list = .bpm, .in = null, .v = .{ .bpm = b } } });
    try retimed(doc, keep, b.id, out, added, b);
}

pub fn moveBpm(doc: *Doc, ids: *Ids, id: Id, beat: f64, keep: Keep, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    if (!bpmFits(doc, beat, id)) return;
    try out.append(doc.gpa, .{ .set = .{ .id = id, .k = .beat, .v = .{ .float = beat } } });
    try retimed(doc, keep, id, out, moved, Bpm{ .id = id, .beat = beat, .bpm = 0 });
}

pub fn setBpm(doc: *Doc, ids: *Ids, id: Id, bpm: f64, keep: Keep, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    try out.append(doc.gpa, .{ .set = .{ .id = id, .k = .bpm, .v = .{ .float = bpm } } });
    try retimed(doc, keep, id, out, retuned, Bpm{ .id = id, .beat = 0, .bpm = bpm });
}

pub fn removeBpm(doc: *Doc, ids: *Ids, id: Id, keep: Keep, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    try out.append(doc.gpa, .{ .del = id });
    try retimed(doc, keep, null, out, dropped, id);
}

pub fn setOffset(doc: *Doc, ids: *Ids, offset: f64, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    if (offset == doc.offset) return;
    try out.append(doc.gpa, .{ .set = .{ .id = .root, .k = .offset, .v = .{ .float = offset } } });
}

/// the bpm of taps (ms) once there are four: the first two are ignored, the rest averaged
pub fn tapBpm(taps: []const f64) ?f64 {
    if (taps.len < 4) return null;
    const n: f64 = @floatFromInt(taps.len - 3);
    return (60000 * n) / (taps[taps.len - 1] - taps[2]);
}

// clips --------------------------------------------------------------------------------------------------------------

// the clip is read as strictly as JSON.parse reads it, numbers rounded once from their text
const Json = base.Value;

fn field(o: Json, key: []const u8) ?Json {
    return if (o == .object) o.object.get(key) else null;
}

fn finite(v: ?Json) ?f64 {
    const x = base.number(v orelse return null) orelse return null;
    return if (std.math.isFinite(x)) x else null;
}

fn string(v: ?Json) ?[]const u8 {
    const j = v orelse return null;
    return if (j == .string) j.string else null;
}

// valibot's schema of edit.ts: an object of the fields, other keys left out
fn readEntry(doc: *Doc, v: Json) Allocator.Error!?Entry {
    const list = std.meta.stringToEnum(List, string(field(v, "list")) orelse return null) orelse return null;
    if (!doc_zig.child(list)) return null;
    const line = string(field(v, "line")) orelse return null;
    const item = doc_zig.readItem(doc, list, field(v, "v") orelse return null, .root) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Malformed => return null,
    };
    // json holds no infinity but as 1e999
    if (!std.math.isFinite(startOf(item)) or !std.math.isFinite(endOf(item))) return null;
    return .{ .list = list, .line = line, .v = item };
}

/// the clip in pasted text, null when the text is anything else. a text event's words are interned in the document
pub fn readClip(arena: Allocator, doc: *Doc, text: []const u8) Allocator.Error!?Clip {
    const root = base.parse(arena, text) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Json => return null,
    };
    const origin = finite(field(root, "origin")) orelse return null;
    const list = field(root, "items") orelse return null;
    if (list != .array) return null;
    const entries = try arena.alloc(Entry, list.array.items.len);
    for (list.array.items, entries) |v, *entry| entry.* = try readEntry(doc, v) orelse return null;
    return .{ .origin = origin, .items = entries };
}

fn number(w: *Writer, comptime key: []const u8, x: f64) Writer.Error!void {
    try w.writeAll(key ++ ":");
    try base.writeNumber(w, x);
}

/// edit.ts's clip as JSON.stringify writes it, without the ids of its notes and events
pub fn writeClip(doc: *const Doc, clip: *const Clip, w: *Writer) Writer.Error!void {
    try number(w, "{\"origin\"", clip.origin);
    try w.writeAll(",\"items\":[");
    for (clip.items, 0..) |i, k| {
        if (k > 0) try w.writeByte(',');
        try w.print("{{\"list\":\"{s}\",\"line\":", .{@tagName(i.list)});
        try std.json.Stringify.encodeJsonString(i.line, .{}, w);
        try w.writeAll(",\"v\":");
        try doc_zig.writeItem(doc, i.list, i.v, w, true);
        try w.writeByte('}');
    }
    try w.writeAll("]}");
}
