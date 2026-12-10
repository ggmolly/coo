//! `zig build bench -- <row>…`: each row of bench/baseline.json over the same inputs as parity/bench.lua and
//! parity/bench.ts, printed as `row, milliseconds (best of 5), peak bytes`. without a row, all of them
const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const Dir = std.Io.Dir;
const base = @import("base");
const phc = @import("phc");
const replay = @import("replay");
const judge = @import("judge");
const fan = @import("fan");
const editor = @import("editor");

const ROUNDS = 5;
const CHARTS = "../chart-codec/encoded";
const PLAYS = "../saves";
const UPLOADS = "../replay-analysis/replays";
const PEZ = "parity/cache/pez";
const PROJECT = "../fan-charts/altale/project.json";

const ROWS = .{
    .{ "phc.decode", phcDecode },
    .{ "phc.encode", phcEncode },
    .{ "replay.decode", replayDecode },
    .{ "replay.encode", replayEncode },
    .{ "fan.convert", fanConvert },
    .{ "judge", judgeRow },
    .{ "editor.bake", editorBake },
    .{ "editor.apply", editorApply },
};

/// counts the bytes alive under it and the most there were
const Counting = struct {
    live: usize = 0,
    peak: usize = 0,

    const backing = std.heap.smp_allocator;
    const vtable: Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };

    fn allocator(self: *Counting) Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }

    fn grew(self: *Counting, old: usize, new: usize) void {
        self.live = self.live - old + new;
        self.peak = @max(self.peak, self.live);
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ret: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        const memory = backing.rawAlloc(len, alignment, ret) orelse return null;
        self.grew(0, len);
        return memory;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, len: usize, ret: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        if (!backing.rawResize(memory, alignment, len, ret)) return false;
        self.grew(memory.len, len);
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, len: usize, ret: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        const moved = backing.rawRemap(memory, alignment, len, ret) orelse return null;
        self.grew(memory.len, len);
        return moved;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ret: usize) void {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        backing.rawFree(memory, alignment, ret);
        self.live -= memory.len;
    }
};

const Bench = struct {
    io: std.Io,
    /// the inputs, read before the clock starts and kept until the process ends
    inputs: Allocator,
    counting: Counting = .{},
    out: *std.Io.Writer,

    /// what a row works with: every byte it takes is counted
    fn gpa(self: *Bench) Allocator {
        return self.counting.allocator();
    }

    fn read(self: *Bench, path: []const u8) ![]u8 {
        return Dir.cwd().readFileAlloc(self.io, path, self.inputs, .unlimited);
    }

    /// the paths of the files under `root` ending in `suffix`, sorted by their bytes
    fn files(self: *Bench, root: []const u8, suffix: []const u8) ![]const []const u8 {
        var dir = try Dir.cwd().openDir(self.io, root, .{ .iterate = true });
        defer dir.close(self.io);
        var walker = try dir.walk(self.inputs);
        defer walker.deinit();
        var paths: std.ArrayList([]const u8) = .empty;
        while (try walker.next(self.io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.path, suffix)) continue;
            try paths.append(self.inputs, try self.inputs.print("{s}/{s}", .{ root, entry.path }));
        }
        std.mem.sort([]const u8, paths.items, {}, before);
        return paths.items;
    }

    /// the bytes of each of those files
    fn contents(self: *Bench, paths: []const []const u8) ![]const []const u8 {
        const all = try self.inputs.alloc([]const u8, paths.len);
        for (paths, all) |path, *data| data.* = try self.read(path);
        return all;
    }

    /// runs the row's work ROUNDS times and prints its best time and the most bytes it held over what it started with
    fn measure(self: *Bench, name: []const u8, context: anytype, comptime work: anytype) !void {
        var best: f64 = std.math.inf(f64);
        var bytes: usize = 0;
        for (0..ROUNDS) |_| {
            const held = self.counting.live;
            self.counting.peak = held;
            const start = std.Io.Clock.awake.now(self.io);
            try work(self, context);
            const ns: f64 = @floatFromInt(start.durationTo(std.Io.Clock.awake.now(self.io)).toNanoseconds());
            best = @min(best, ns / 1e6);
            bytes = @max(bytes, self.counting.peak - held);
        }
        try self.out.print("{s}, {d:.3}, {d}\n", .{ name, best, bytes });
        try self.out.flush();
    }
};

fn before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

const Texts = struct { chart: []const u8, extras: ?[]const u8 };

/// what phigrospp.phc gives: the chart's json text, its extras apart
fn phcText(arena: Allocator, data: []const u8) !Texts {
    var diag: base.Diagnostic = .{};
    const chart = try phc.decode(arena, data, &diag);
    var text: std.Io.Writer.Allocating = .init(arena);
    try phc.writeJson(&chart, &text.writer);
    return .{ .chart = text.written(), .extras = chart.extras };
}

fn phcDecode(b: *Bench) !void {
    const charts = try b.contents(try b.files(CHARTS, ".phc"));
    try b.measure("phc.decode", charts, struct {
        fn work(bench: *Bench, all: []const []const u8) !void {
            var arena: std.heap.ArenaAllocator = .init(bench.gpa());
            defer arena.deinit();
            for (all) |data| {
                _ = try phcText(arena.allocator(), data);
                _ = arena.reset(.retain_capacity);
            }
        }
    }.work);
}

/// what phigrospp.tophc does: the texts read, then the file written into `out`
fn phcBytes(arena: Allocator, gpa: Allocator, texts: Texts, out: *std.ArrayList(u8)) !void {
    var diag: base.Diagnostic = .{};
    var chart = try phc.parseJson(arena, texts.chart, &diag);
    chart.extras = texts.extras;
    out.clearRetainingCapacity();
    try phc.encode(gpa, &chart, out);
}

fn phcEncode(b: *Bench) !void {
    const charts = try b.contents(try b.files(CHARTS, ".phc"));
    const texts = try b.inputs.alloc(Texts, charts.len);
    for (charts, texts) |data, *text| text.* = try phcText(b.inputs, data);
    try b.measure("phc.encode", @as([]const Texts, texts), struct {
        fn work(bench: *Bench, all: []const Texts) !void {
            var arena: std.heap.ArenaAllocator = .init(bench.gpa());
            defer arena.deinit();
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(bench.gpa());
            for (all) |text| {
                try phcBytes(arena.allocator(), bench.gpa(), text, &out);
                _ = arena.reset(.retain_capacity);
            }
        }
    }.work);
}

fn replayDecode(b: *Bench) !void {
    const plays = try b.contents(try b.files(PLAYS, ".pigeon"));
    try b.measure("replay.decode", plays, struct {
        fn work(bench: *Bench, all: []const []const u8) !void {
            var arena: std.heap.ArenaAllocator = .init(bench.gpa());
            defer arena.deinit();
            for (all) |data| {
                var diag: base.Diagnostic = .{};
                _ = try replay.decode(arena.allocator(), data, &diag);
                _ = arena.reset(.retain_capacity);
            }
        }
    }.work);
}

fn replayEncode(b: *Bench) !void {
    const plays = try b.contents(try b.files(PLAYS, ".pigeon"));
    const decoded = try b.inputs.alloc(replay.Replay, plays.len);
    for (plays, decoded) |data, *play| {
        var diag: base.Diagnostic = .{};
        play.* = try replay.decode(b.inputs, data, &diag);
    }
    try b.measure("replay.encode", @as([]const replay.Replay, decoded), struct {
        fn work(bench: *Bench, all: []const replay.Replay) !void {
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(bench.gpa());
            for (all) |*play| {
                var diag: base.Diagnostic = .{};
                out.clearRetainingCapacity();
                try replay.encode(bench.gpa(), play, &out, &diag);
            }
        }
    }.work);
}

/// a package of parity/cache/pez as unpack.ts wrote it
const Pez = struct {
    io: std.Io,
    dir: []const u8,
    names: std.StringHashMapUnmanaged(void) = .empty,

    fn has(ctx: *anyopaque, name: []const u8) bool {
        const self: *const Pez = @ptrCast(@alignCast(ctx));
        return self.names.contains(name);
    }

    fn file(ctx: *anyopaque, name: []const u8, arena: Allocator) ?[]const u8 {
        const self: *const Pez = @ptrCast(@alignCast(ctx));
        const path = arena.print("{s}/{s}", .{ self.dir, name }) catch return null;
        return Dir.cwd().readFileAlloc(self.io, path, arena, .unlimited) catch null;
    }

    fn extra(ctx: *anyopaque, name: []const u8, arena: Allocator) ?[]const u8 {
        const self: *const Pez = @ptrCast(@alignCast(ctx));
        const path = arena.print("files/{s}", .{name}) catch return null;
        return file(@constCast(self), path, arena);
    }
};

fn fanConvert(b: *Bench) !void {
    var ids = std.mem.tokenizeScalar(u8, try b.read(PEZ ++ "/largest.txt"), '\n');
    var dirs: std.ArrayList([]const u8) = .empty;
    while (ids.next()) |id| try dirs.append(b.inputs, try b.inputs.print(PEZ ++ "/{s}", .{id}));
    // a package is read again each time, as parity/bench.lua does: the 200 charts together would not fit
    try b.measure("fan.convert", dirs.items, struct {
        fn work(bench: *Bench, all: []const []const u8) !void {
            var arena_state: std.heap.ArenaAllocator = .init(bench.gpa());
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(bench.gpa());
            for (all) |dir| {
                defer _ = arena_state.reset(.retain_capacity);
                var pez: Pez = .{ .io = bench.io, .dir = dir };
                var names = std.mem.tokenizeScalar(u8, Pez.file(&pez, "names.txt", arena).?, '\n');
                while (names.next()) |name| try pez.names.put(arena, name, {});
                // a manifest that is no table is none, as rpe.lua reads it
                const info = base.json.parse(arena, Pez.file(&pez, "info.json", arena).?) catch .nil;
                const offset = base.json.arith(if (info == .map) info.map.get("offset") else .nil) orelse 0;
                const files: fan.Files = .{ .ctx = &pez, .has = Pez.has, .read = Pez.extra };
                const pkg: fan.Package = .{
                    .offset = if (offset != 0) offset else null,
                    .info = info,
                    .extra = Pez.file(&pez, "extra.json", arena),
                    .files = &files,
                };
                var diag: base.Diagnostic = .{};
                // a chart the converter refuses is timed too: the old code is
                const chart = fan.official(arena, Pez.file(&pez, "chart", arena).?, &pkg, &diag) catch |err| switch (err) {
                    error.Refused => continue,
                    else => return err,
                };
                out.clearRetainingCapacity();
                try phc.encode(bench.gpa(), &chart, &out);
            }
        }
    }.work);
}

const Upload = struct { chart: []const u8, play: []const u8 };

/// the first 100 uploads by name, each with the chart its header names
fn uploads(b: *Bench) ![]const Upload {
    const paths = try b.files(UPLOADS, ".pigeon");
    const all = try b.inputs.alloc(Upload, @min(paths.len, 100));
    for (paths[0..all.len], all) |path, *upload| {
        var diag: base.Diagnostic = .{};
        upload.play = try b.read(path);
        const head = try replay.header(b.inputs, upload.play, &diag);
        // a song's id ends in ".0", its folder does not
        const song = head.id[0 .. std.mem.lastIndexOfScalar(u8, head.id, '.') orelse head.id.len];
        upload.chart = try b.read(try b.inputs.print(CHARTS ++ "/{s}/{s}.phc", .{ song, head.difficulty }));
    }
    return all;
}

fn judgeRow(b: *Bench) !void {
    try b.measure("judge", try uploads(b), struct {
        fn work(bench: *Bench, all: []const Upload) !void {
            var arena: std.heap.ArenaAllocator = .init(bench.gpa());
            defer arena.deinit();
            for (all) |upload| {
                defer _ = arena.reset(.retain_capacity);
                var diag: base.Diagnostic = .{};
                const chart = try phc.decode(arena.allocator(), upload.chart, &diag);
                const play = try replay.decode(arena.allocator(), upload.play[0 .. upload.play.len - replay.SIGNED], &diag);
                const head = play.header;
                var judging: judge.Judge = try .init(bench.gpa(), &chart, .{
                    .mods = head.mods,
                    .seed = head.seed,
                    .mirror = head.mirror == 1,
                    .challenge = head.challenge,
                    .width = @floatFromInt(head.width),
                    .height = @floatFromInt(head.height),
                    .dpi = head.dpi,
                });
                defer judging.deinit();
                try judging.feed(play.frames, play.touches);
                std.mem.doNotOptimizeAway(judging.result().score);
            }
        }
    }.work);
}

fn project(b: *Bench) !editor.Doc {
    var diag: base.Diagnostic = .{};
    return editor.parse(b.gpa(), try b.read(PROJECT), &diag);
}

fn editorBake(b: *Bench) !void {
    var doc = try project(b);
    defer doc.deinit();
    try b.measure("editor.bake", &doc, struct {
        fn work(bench: *Bench, document: *const editor.Doc) !void {
            var arena: std.heap.ArenaAllocator = .init(bench.gpa());
            defer arena.deinit();
            var cache: editor.Cache = .init(bench.gpa());
            defer cache.deinit();
            for (0..100) |_| {
                // every bake is a whole one
                editor.forget(&cache, null);
                _ = try editor.bake(arena.allocator(), document, &cache);
                _ = arena.reset(.retain_capacity);
            }
        }
    }.work);
}

fn editorApply(b: *Bench) !void {
    var session: editor.Session = .init(b.gpa(), try project(b));
    defer session.deinit();
    try b.measure("editor.apply", &session, struct {
        fn work(bench: *Bench, s: *editor.Session) !void {
            const gpa = bench.gpa();
            var ids: editor.Ids = .{ .prefix = "bnch".* };
            var selection: std.ArrayList(editor.Id) = .empty;
            defer selection.deinit(gpa);
            for (s.doc.lines.items[0].notes.items) |note| try selection.append(gpa, note.id);
            var ops: std.ArrayList(editor.Op) = .empty;
            defer ops.deinit(gpa);
            // a drag of the first line's notes: each preview is made of the document as it was before the drag
            for (0..10000) |i| {
                try s.cancel();
                ops.clearRetainingCapacity();
                const ticks: f64 = @floatFromInt((i % 64 + 1) * 105);
                const across: f64 = @floatFromInt(@as(i64, @intCast(i % 5)) - 2);
                try editor.edit.move(&s.doc, &ids, selection.items, ticks, across * 0.01, null, &ops);
                try s.preview(ops.items);
            }
            try s.cancel();
        }
    }.work);
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buffer: [256]u8 = undefined;
    var stdout: std.Io.File.Writer = .init(.stdout(), init.io, &buffer);
    var bench: Bench = .{ .io = init.io, .inputs = init.arena.allocator(), .out = &stdout.interface };
    inline for (ROWS) |row| {
        const wanted = args.len < 2 or for (args[1..]) |arg| {
            if (std.mem.eql(u8, arg, row[0])) break true;
        } else false;
        if (wanted) try row[1](&bench);
    }
}
