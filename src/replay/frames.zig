//! the frames of a replay after its header, coded losslessly as residuals against predictions the decoder repeats.
//! `code` is the format for both directions, replayfile.lua's `frames` statement by statement
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const num = base.num;
const rangecoder = @import("rangecoder");
const root = @import("root.zig");
const Frame = root.Frame;
const Touch = root.Touch;
const Clocks = root.Clocks;
const Event = root.Event;
const Diagnostic = root.Diagnostic;
const Error = root.Error;
const MALFORMED = root.MALFORMED;

const M = rangecoder.Model(15, 0);
// adaptive bits under a value's top one
const MANT = 16;
const MAX = root.MAX_TOUCHES;
// a phase is a byte
const PHASES = 256;
const GRIDS = [_]i64{ 10, 16, 32, 64, 128, 256, 512 };
pub const OFF_GRID = "replay: a touch position isn't on the 1/1024 pixel grid";

/// replayfile.lua's integer contexts, one member per name. a name the lua builds from values has one context per
/// value, counted by `variants`:
///   dt           "dt" .. near(rdt // 8, 6)
///   t            "t" .. signed(fix, 3) .. "." .. signed(fix - fix2, 3)
///   phase_after  "phase" .. last.phase .. last.moves
///   dx           "dx" .. phase
///   dy           "dy" .. phase .. "." .. bucket(f.vx - last.vx, 8)
///   rx_after     "rx" .. near(f.vx, 2) .. (last.rx == 0 and "=" or "")
///   ry_after     "ry" .. near(f.vy, 2) .. (f.rx == 0 and "=" or "")
///   ry           "ry" .. (f.rx == 0 and "=" or ""), of a new finger
///   dsp          "dsp" .. bucket(last.dspStep, 20)
/// its bit contexts ("regular", "moved" .. phase .. last.moves, "focus" .. last.focus) are fields of `Models`
const Name = enum {
    count,
    grid,
    dt,
    t,
    new,
    listed,
    id,
    phase_after,
    dx,
    dy,
    rx_after,
    ry_after,
    newid,
    phase,
    x,
    y,
    rx,
    ry,
    events,
    kind,
    at,
    when,
    udt,
    scale,
    mono,
    real,
    dsp,
    music,

    fn variants(name: Name) usize {
        return switch (name) {
            .dt => 13,
            .t => 7 * 7,
            .phase_after => PHASES * 4,
            .dx => PHASES,
            .dy => PHASES * 9,
            .rx_after, .ry_after => 5 * 2,
            .ry => 2,
            .dsp => 21,
            else => 1,
        };
    }
};

// where each name's contexts start among all, and how many there are after the last
const FIRST = first: {
    const names = std.enums.values(Name);
    var all: [names.len + 1]usize = undefined;
    all[0] = 0;
    for (names, 0..) |name, i| all[i + 1] = all[i] + name.variants();
    break :first all;
};
const CONTEXTS = FIRST[FIRST.len - 1];

inline fn slot(comptime name: Name, variant: usize) usize {
    std.debug.assert(variant < name.variants());
    return FIRST[@backingInt(name)] + variant;
}

// a context's models: the tree of bit lengths with the sign, and for each length where its mantissa models start
const Context = struct { tree: [64]M = @splat(.{}), roots: [64]u32 = @splat(0) };

// the mantissa models of the bits after some bits read and their next one, and where those after each of them are
// (indices in `Models.kids`, 0 for none): the lua keys them by length and bits read so far, which is the path here
const Kids = struct { models: [2]M = @splat(.{}), next: [2]u32 = .{ 0, 0 } };

/// every model of one coding, made when first used as the lua's tables are
const Models = struct {
    gpa: Allocator,
    slots: [CONTEXTS]u16 = @splat(0),
    contexts: std.ArrayList(Context) = .empty,
    // kids 0 stands for none, so a link is an index
    kids: std.ArrayList(Kids) = .empty,
    regular: M = .{},
    moved: [PHASES * 4]M = @splat(.{}),
    focus: [2]M = @splat(.{}),
    // an allocation failed: the coding goes on with these and is thrown away at its end
    failed: bool = false,
    spare: Context = .{},
    spare_kids: Kids = .{},

    fn init(gpa: Allocator) Allocator.Error!Models {
        var self: Models = .{ .gpa = gpa };
        try self.kids.append(gpa, .{});
        return self;
    }

    fn deinit(self: *Models) void {
        self.contexts.deinit(self.gpa);
        self.kids.deinit(self.gpa);
    }

    // valid until the next call
    inline fn context(self: *Models, at: usize) *Context {
        if (self.slots[at] == 0) {
            self.contexts.append(self.gpa, .{}) catch {
                self.failed = true;
                return &self.spare;
            };
            self.slots[at] = @intCast(self.contexts.items.len);
        }
        return &self.contexts.items[self.slots[at] - 1];
    }
};

// rangecoder.residual's kids(n, m), asked for with m = 0 then each m the last one with a bit more. the room for an
// integer's is made before it, so the models given stay where they are while it is coded
const Mantissa = struct {
    models: *Models,
    roots: *[64]u32,
    last: u32 = 0,

    pub inline fn kids(self: *Mantissa, n: u6, m: u32) *[2]M {
        const all = &self.models.kids;
        const link = if (m == 0) &self.roots[n] else &all.items[self.last].next[m & 1];
        if (link.* == 0) {
            if (all.items.len == all.capacity) {
                // only after the room failed. kids 0, whose links nothing reads, stands for the spare
                self.last = 0;
                return &self.models.spare_kids.models;
            }
            all.appendAssumeCapacity(.{});
            link.* = @intCast(all.items.len - 1);
        }
        self.last = link.*;
        const found = &all.items[self.last];
        // those of the next bit: fetched while this one is coded
        for (found.next) |next| @prefetch(&all.items[next], .{});
        return &found.models;
    }
};

fn Pass(comptime dir: rangecoder.Direction) type {
    return struct {
        c: rangecoder.Coder(dir, M),
        models: *Models,
        diag: *Diagnostic,

        const Self = @This();

        // a signed integer in a context: the value when encoding, what was read when decoding
        inline fn int(self: *Self, at: usize, v: i64) i64 {
            const models = self.models;
            const context = models.context(at);
            models.kids.ensureUnusedCapacity(models.gpa, MANT) catch {
                models.failed = true;
            };
            var mant: Mantissa = .{ .models = models, .roots = &context.roots };
            return rangecoder.residual(&self.c, &context.tree, MANT, &mant, v);
        }

        // a f32 coded as the floats between it and a prediction
        inline fn float(self: *Self, at: usize, predicted: f32, v: f32) Error!f32 {
            const o = ordf(predicted);
            return unordf(o +% self.int(at, ordf(v) -% o), self.diag);
        }

        inline fn phase(self: *Self, at: usize, v: u8) Error!u8 {
            return std.math.cast(u8, self.int(at, v)) orelse self.diag.refuse(MALFORMED);
        }

        // the clocks besides the song's: each predicted from the frame's delta time or another clock, so a game
        // running at the wrong speed shows as residuals that keep growing. without `given`, as predicted
        fn clocks(self: *Self, given: ?*const Clocks, last: *Clock, dt: f32) Error!f32 {
            const udt = try self.float(slot(.udt, 0), dt, if (given) |g| g.udt else dt);
            const scale = try self.float(slot(.scale, 0), last.scale, if (given) |g| g.scale else last.scale);
            const passed = try us(udt, self.diag);
            const mono = last.mono +% passed +% self.int(slot(.mono, 0), if (given) |g| g.mono -% last.mono -% passed else 0);
            const real_guess: f32 = @floatCast(@as(f64, last.real) + @as(f64, @floatFromInt(mono -% last.mono)) / 1e6);
            const real = try self.float(slot(.real, 0), real_guess, if (given) |g| g.real else real_guess);
            // the audio clock moves in steps of a buffer
            const step = self.int(slot(.dsp, bucket(last.step, 20)), if (given) |g| g.dsp -% last.dsp else 0);
            // the music plays on the audio clock, a buffer late or early
            const music_guess: f32 = @floatCast(@as(f64, last.music) + @as(f64, @floatFromInt(step)) / 1e6);
            const music = try self.float(slot(.music, 0), music_guess, if (given) |g| g.music else music_guess);
            const focus = self.c.bit(&self.models.focus[last.focus], if (given) |g| @intFromBool(g.focus) else 1);
            last.* = .{ .scale = scale, .mono = mono, .real = real, .dsp = last.dsp +% step, .step = step, .music = music, .focus = focus };
            return udt;
        }
    };
}

// the last frame's clocks
const Clock = struct { scale: f32 = 1, mono: i64 = 0, real: f32 = 0, dsp: i64 = 0, step: i64 = 0, music: f32 = 0, focus: u1 = 1 };

// a touch of the last frame: grid steps nx ny, rests rx ry, last move vx vy, whether it moved the last two frames
const Finger = struct { id: i64, phase: u8, moves: u2 = 0, nx: i64, rx: i64, ny: i64, ry: i64, vx: i64 = 0, vy: i64 = 0 };

// a touch to code: after the finger it continues, or a new one whose id is known when ids are listed
const Entry = struct { last: ?*const Finger = null, id: ?i64 = null };

// f32 <-> an integer ordered like the float, so a residual is the number of floats between two values
fn ordf(x: f32) i64 {
    return num.ordf(num.bits(x));
}

// string.pack("<I4") refuses what takes more than 4 bytes, and lua's number of a signaling NaN is a quiet one
fn unordf(o: i64, diag: *Diagnostic) Error!f32 {
    if (o < -0x80000000 or o > 0xFFFFFFFF) return diag.refuse(MALFORMED);
    const bits = num.unordf(o);
    return num.float(if (bits & 0x7FFFFFFF > 0x7F800000) bits | 0x00400000 else bits);
}

// bit length of |v|, at most cap. lua's -v of the least integer stays negative, so it has none
fn bucket(v: i64, cap: u6) u6 {
    return if (v == std.math.minInt(i64)) 0 else @min(cap, num.bitlen(v));
}

fn signed(v: i64, cap: u6) i64 {
    return if (v < 0) -@as(i64, bucket(v, cap)) else bucket(v, cap);
}

fn near(v: i64, cap: i64) i64 {
    return std.math.clamp(v, -cap, cap);
}

// math.floor(seconds * 1e6 + 0.5), refused where lua's floor stays a float
pub fn us(seconds: f32, diag: *Diagnostic) Error!i64 {
    const micros = @floor(@as(f64, seconds) * 1e6 + 0.5);
    if (!(micros >= -0x1p63 and micros < 0x1p63)) return diag.refuse(MALFORMED);
    return @trunc(micros);
}

// touch panels report on a grid coarser than unity's (1/10 pixel on the tablet, 1/256 on a Galaxy S24): a position
// is its step on that grid and what is left, which is 0 for a raw position. null where lua divides by 0
inline fn join(n: i64, rest: i64, grid: i64) ?i64 {
    return (num.idiv(n *% 1024 +% @divFloor(grid, 2), grid) orelse return null) +% rest;
}

inline fn split(v: i64, grid: i64) ?[2]i64 {
    const n = @divFloor(v *% grid +% 512, 1024);
    return .{ n, v -% (join(n, 0, grid) orelse return null) };
}

/// math.tointeger(v * 1024): a position in 1/1024 pixels, refused off that grid
pub fn units(v: f64, diag: *Diagnostic) Error!i64 {
    const scaled = v * 1024;
    if (!(scaled >= -0x1p63 and scaled < 0x1p63) or scaled != @floor(scaled)) return diag.refuse(OFF_GRID);
    return @trunc(scaled);
}

// a position in pixels, null for one that rounds to what `units` refuses
fn pixels(v: i64) ?f64 {
    const wide: f64 = @floatFromInt(v);
    return if (wide < 0x1p63) wide / 1024 else null;
}

// the coarsest grid holding 9 in 10 positions, 1/10 pixel when most are interpolated
fn gridOf(source: *const Source, diag: *Diagnostic) Error!i64 {
    var on: [GRIDS.len]usize = @splat(0);
    var total: usize = 0;
    for (source.frames) |frame| for (source.touches[frame.first..][0..frame.count]) |touch| {
        total += 1;
        const x = try units(touch.x, diag);
        inline for (GRIDS, &on) |grid, *held| held.* += @intFromBool(split(x, grid).?[1] == 0);
    };
    for (GRIDS, on) |grid, held| {
        if (@as(f64, @floatFromInt(held)) >= @as(f64, @floatFromInt(total)) * 0.9) return grid;
    }
    return GRIDS[0];
}

/// what `write` codes
pub const Source = struct {
    frames: []const Frame,
    /// the frames' touches, at each frame's `first`
    touches: []const Touch,
    /// one per frame, or null for clocks as predicted
    clocks: ?[]const Clocks,
    events: []const Event,
    /// how many frames of the recording came before `frames`: the events count theirs from its start
    from: u32 = 0,
};

/// what `read` gives
pub const Body = struct { frames: []Frame, touches: []Touch, clocks: []Clocks, events: []Event };

const Sink = struct {
    arena: Allocator,
    frames: std.ArrayList(Frame) = .empty,
    touches: std.ArrayList(Touch) = .empty,
    clocks: std.ArrayList(Clocks) = .empty,
    events: std.ArrayList(Event) = .empty,
};

// codes the source when encoding, fills the sink when decoding
fn code(comptime dir: rangecoder.Direction, pass: *Pass(dir), io: if (dir == .encode) *const Source else *Sink) Error!void {
    const encoding = dir == .encode;
    const models = pass.models;
    const diag = pass.diag;
    const coded = pass.int(slot(.count, 0), if (encoding) @intCast(io.frames.len) else 0);
    if (coded > root.MAX_FRAMES) return diag.refuse(MALFORMED);
    const n: usize = @intCast(@max(coded, 0));
    const grid = pass.int(slot(.grid, 0), if (encoding) try gridOf(io, diag) else 0);
    // without clocks, the predicted ones the events are timed after
    const monos: []i64 = if (encoding and io.clocks == null and io.events.len > 0) try models.gpa.alloc(i64, n) else &.{};
    defer models.gpa.free(monos);
    if (!encoding) {
        // a frame of a play takes more than a byte: what a file can hold of them is taken at once
        const likely = @min(n, pass.c.data.len);
        try io.frames.ensureTotalCapacityPrecise(io.arena, likely);
        try io.clocks.ensureTotalCapacityPrecise(io.arena, likely);
    }

    // the last song time, delta time guess and residual, and two clock corrections
    var t1: f32 = 0;
    var guess: i64 = 0;
    var rdt: i64 = 0;
    var fix: i64 = 0;
    var fix2: i64 = 0;
    var clock: Clock = .{};
    // last frame's touches, in one buffer or the other
    var buffers: [2][MAX]Finger = undefined;
    var fingers: []const Finger = &.{};
    for (0..n) |k| {
        const frame: Frame = if (encoding) io.frames[k] else std.mem.zeroes(Frame);
        // delta times jitter around the frame rate or drift with it: the guess follows them halfway, which suits both
        rdt = pass.int(slot(.dt, @intCast(near(@divFloor(rdt, 8), 6) + 6)), ordf(frame.dt) -% guess);
        const dt = try unordf(guess +% rdt, diag);
        guess +%= @divFloor(rdt, 2);
        // the song time is the last one plus the delta time, plus the correction the game's music clock makes,
        // which changes slowly
        const step = ordf(@floatCast(@as(f64, t1) + dt));
        const correction = pass.int(
            slot(.t, @intCast((signed(fix, 3) + 3) * 7 + signed(fix -% fix2, 3) + 3)),
            ordf(frame.t) -% step -% fix,
        );
        fix2 = fix;
        fix +%= correction;
        const t = try unordf(step +% fix, diag);

        var alive: [MAX]*const Finger = undefined;
        var living: usize = 0;
        var used: [2 * MAX]i64 = undefined;
        var taken: usize = 0;
        for (fingers) |*f| {
            if (root.lifted(f.phase)) continue;
            alive[living] = f;
            living += 1;
            used[taken] = f.id;
            taken += 1;
        }
        // continuing fingers come first and in order nearly always, then the new ones. otherwise ids are listed
        const touches: []const Touch = if (encoding) io.touches[frame.first..][0..frame.count] else &.{};
        var regular: u1 = 1;
        if (encoding) for (alive[0..living], 0..) |f, i| {
            if (i >= touches.len or touches[i].id != f.id) regular = 0;
        };
        var order: [MAX]Entry = undefined;
        var listed: usize = 0;
        if (pass.c.bit(&models.regular, regular) == 1) {
            for (alive[0..living]) |f| {
                order[listed] = .{ .last = f };
                listed += 1;
            }
            const new = pass.int(slot(.new, 0), @as(i64, @intCast(touches.len)) - @as(i64, @intCast(living)));
            if (new > MAX - living) return diag.refuse(MALFORMED);
            for (0..@intCast(@max(new, 0))) |_| {
                order[listed] = .{};
                listed += 1;
            }
        } else {
            const ids = pass.int(slot(.listed, 0), @intCast(touches.len));
            if (ids > MAX) return diag.refuse(MALFORMED);
            while (listed < ids) : (listed += 1) {
                const id = pass.int(slot(.id, 0), if (encoding) touches[listed].id else 0);
                // the last alive finger of that id, as the lua's table by id keeps
                var last: ?*const Finger = null;
                for (alive[0..living]) |f| {
                    if (f.id == id) last = f;
                }
                order[listed] = .{ .last = last, .id = id };
            }
        }

        const first = if (encoding) 0 else io.touches.items.len;
        if (listed > root.MAX_TOUCHES_TOTAL - first) return diag.refuse(MALFORMED);
        const now = &buffers[k & 1];
        for (order[0..listed], 0..) |entry, i| {
            var given = std.mem.zeroes(Finger);
            if (encoding) {
                const touch = touches[i];
                const nx, const rx = split(try units(touch.x, diag), grid).?;
                const ny, const ry = split(try units(touch.y, diag), grid).?;
                given = .{ .id = touch.id, .phase = touch.phase, .nx = nx, .rx = rx, .ny = ny, .ry = ry };
            }
            var f: Finger = undefined;
            if (entry.last) |last| {
                // a finger seen last frame: its phase and whether it moved, both after its last two frames
                const phase = try pass.phase(slot(.phase_after, @as(usize, last.phase) * 4 + last.moves), given.phase);
                const moved = pass.c.bit(
                    &models.moved[@as(usize, phase) * 4 + last.moves],
                    @intFromBool(given.nx != last.nx or given.rx != last.rx or given.ny != last.ny or given.ry != last.ry),
                );
                f = last.*;
                f.phase = phase;
                f.moves = @truncate(@as(u3, last.moves) << 1 | moved);
                if (moved == 1) {
                    // fingers keep their speed: the move is coded after the last one, the y one in the context of
                    // the x one. a slow move leaves about the same rest every time
                    f.vx = last.vx +% pass.int(slot(.dx, phase), given.nx -% last.nx -% last.vx);
                    f.vy = last.vy +% pass.int(
                        slot(.dy, @as(usize, phase) * 9 + bucket(f.vx -% last.vx, 8)),
                        given.ny -% last.ny -% last.vy,
                    );
                    f.nx = last.nx +% f.vx;
                    f.ny = last.ny +% f.vy;
                    f.rx = pass.int(slot(.rx_after, @intCast((near(f.vx, 2) + 2) * 2 + @intFromBool(last.rx == 0))), given.rx);
                    f.ry = pass.int(slot(.ry_after, @intCast((near(f.vy, 2) + 2) * 2 + @intFromBool(f.rx == 0))), given.ry);
                }
            } else {
                // a new finger: its id after the smallest free one, then where it is
                const id = entry.id orelse id: {
                    var free: i64 = 0;
                    while (std.mem.findScalar(i64, used[0..taken], free) != null) free += 1;
                    break :id free +% pass.int(slot(.newid, 0), given.id -% free);
                };
                const phase = try pass.phase(slot(.phase, 0), given.phase);
                const nx = pass.int(slot(.x, 0), given.nx);
                const ny = pass.int(slot(.y, 0), given.ny);
                const rx = pass.int(slot(.rx, 0), given.rx);
                const ry = pass.int(slot(.ry, @intFromBool(rx == 0)), given.ry);
                f = .{ .id = id, .phase = phase, .nx = nx, .rx = rx, .ny = ny, .ry = ry };
            }
            used[taken] = f.id;
            taken += 1;
            now[i] = f;
            if (!encoding) {
                const x = join(f.nx, f.rx, grid) orelse return diag.refuse(MALFORMED);
                const y = join(f.ny, f.ry, grid) orelse return diag.refuse(MALFORMED);
                try io.touches.append(io.arena, .{
                    .x = pixels(x) orelse return diag.refuse(MALFORMED),
                    .y = pixels(y) orelse return diag.refuse(MALFORMED),
                    .id = std.math.cast(i32, f.id) orelse return diag.refuse(MALFORMED),
                    .phase = f.phase,
                });
            }
        }
        fingers = now[0..listed];

        const udt = try pass.clocks(if (encoding and io.clocks != null) &io.clocks.?[k] else null, &clock, dt);
        if (encoding) {
            if (monos.len != 0) monos[k] = clock.mono;
        } else {
            if (models.failed) return error.OutOfMemory;
            // a file cut short reads as zeros without end
            if (pass.c.overrun()) return diag.refuse(MALFORMED);
            try io.frames.append(io.arena, .{ .t = t, .dt = dt, .first = @intCast(first), .count = @intCast(listed), .still = false });
            try io.clocks.append(io.arena, .{
                .mono = clock.mono,
                .dsp = clock.dsp,
                .udt = udt,
                .scale = clock.scale,
                .real = clock.real,
                .music = clock.music,
                .focus = clock.focus == 1,
            });
        }
        t1 = t;
    }

    // events after the last one, at a time after their frame's. there are never more than frames
    var at: i64 = 0;
    var mono: i64 = 0;
    const happened = pass.int(slot(.events, 0), if (encoding) @intCast(io.events.len) else 0);
    if (happened > root.MAX_FRAMES) return diag.refuse(MALFORMED);
    for (0..@intCast(@max(happened, 0))) |k| {
        const event: Event = if (encoding) io.events[k] else std.mem.zeroes(Event);
        const kind = pass.int(slot(.kind, 0), if (event.kind == root.PAUSE) root.PAUSE else root.RESUME);
        at +%= pass.int(slot(.at, 0), (if (encoding) @as(i64, event.frame) - io.from else 0) -% at);
        if (at < 0 or at > n) return diag.refuse(MALFORMED);
        const frame: usize = @intCast(at);
        const after = if (frame == 0)
            mono
        else if (!encoding)
            io.clocks.items[frame - 1].mono
        else if (io.clocks) |all| all[frame - 1].mono else monos[frame - 1];
        mono = after +% pass.int(slot(.when, 0), event.mono -% after);
        if (!encoding) {
            if (kind != root.PAUSE and kind != root.RESUME or pass.c.overrun()) return diag.refuse(MALFORMED);
            try io.events.append(io.arena, .{ .mono = mono, .frame = @intCast(frame), .kind = @intCast(kind) });
        }
    }
}

/// appends the coded frames and events to `out`
pub fn write(gpa: Allocator, source: *const Source, out: *std.ArrayList(u8), diag: *Diagnostic) Error!void {
    if (source.frames.len > root.MAX_FRAMES) return diag.refuse(MALFORMED);
    if (source.clocks) |clocks| if (clocks.len != source.frames.len) return diag.refuse(MALFORMED);
    for (source.frames) |frame| {
        if (frame.count > MAX or frame.first > source.touches.len or frame.count > source.touches.len - frame.first) return diag.refuse(MALFORMED);
    }
    var models: Models = try .init(gpa);
    defer models.deinit();
    var pass: Pass(.encode) = .{ .c = .init(out, gpa), .models = &models, .diag = diag };
    try code(.encode, &pass, source);
    try pass.c.finish();
    if (models.failed) return error.OutOfMemory;
}

/// the frames and events of `data`, a replay after its header
pub fn read(arena: Allocator, data: []const u8, diag: *Diagnostic) Error!Body {
    var models: Models = try .init(arena);
    defer models.deinit();
    var sink: Sink = .{ .arena = arena };
    var pass: Pass(.decode) = .{ .c = .init(data), .models = &models, .diag = diag };
    try code(.decode, &pass, &sink);
    if (models.failed) return error.OutOfMemory;
    return .{ .frames = sink.frames.items, .touches = sink.touches.items, .clocks = sink.clocks.items, .events = sink.events.items };
}
