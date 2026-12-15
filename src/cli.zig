//! the coo command: `coo phc decode|encode|build`, what chart-codec's python did
const std = @import("std");
const Allocator = std.mem.Allocator;
const Dir = std.Io.Dir;
const phc = @import("phc");

const USAGE =
    \\usage: coo phc decode <in.phc> <out.json>   the chart's json, its extras in <out without .json>.extras.json
    \\       coo phc encode <in.json> <out.phc>   with the extras of <in without .json>.extras.json when it exists
    \\       coo phc build <raw dir> <encoded dir>   every <raw>/<id>/<LEVEL>.json to <encoded>/<id>/<LEVEL>.phc
    \\
;

const Cli = struct {
    io: std.Io,
    arena: Allocator,
    diag: phc.Diagnostic = .{},

    fn read(cli: *Cli, path: []const u8) ![]u8 {
        return Dir.cwd().readFileAlloc(cli.io, path, cli.arena, .unlimited);
    }

    fn write(cli: *Cli, path: []const u8, data: []const u8) !void {
        if (std.fs.path.dirname(path)) |dir| try Dir.cwd().createDirPath(cli.io, dir);
        try Dir.cwd().writeFile(cli.io, .{ .sub_path = path, .data = data });
    }

    // chart.json's extras are in chart.extras.json
    fn sibling(cli: *Cli, path: []const u8) ![]const u8 {
        const stem = if (std.mem.endsWith(u8, path, ".json")) path[0 .. path.len - ".json".len] else path;
        return cli.arena.print("{s}.extras.json", .{stem});
    }

    fn decode(cli: *Cli, in: []const u8, out: []const u8) !void {
        const chart = try phc.decode(cli.arena, try cli.read(in), &cli.diag);
        var text: std.Io.Writer.Allocating = .init(cli.arena);
        try phc.writeJson(&chart, &text.writer);
        try cli.write(out, text.written());
        const extras_path = try cli.sibling(out);
        if (chart.extras) |extras| return cli.write(extras_path, extras);
        // a stale sibling would be embedded again on encode
        Dir.cwd().deleteFile(cli.io, extras_path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }

    // the chart of a json file with its extras, as it is encoded
    fn parse(cli: *Cli, in: []const u8) !phc.Chart {
        var chart = try phc.parseJson(cli.arena, try cli.read(in), &cli.diag);
        chart.extras = cli.read(try cli.sibling(in)) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
        return chart;
    }

    fn encode(cli: *Cli, chart: *const phc.Chart, out: []const u8) !void {
        var file: std.ArrayList(u8) = .empty;
        try phc.encode(cli.arena, chart, &file);
        try cli.write(out, file.items);
    }

    fn modified(cli: *Cli, path: []const u8) !?i96 {
        const stat = Dir.cwd().statFile(cli.io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        return stat.mtime.nanoseconds;
    }

    fn names(cli: *Cli, arena: Allocator, path: []const u8) ![]const []const u8 {
        var dir = try Dir.cwd().openDir(cli.io, path, .{ .iterate = true });
        defer dir.close(cli.io);
        var all: std.ArrayList([]const u8) = .empty;
        var it = dir.iterate();
        while (try it.next(cli.io)) |entry| try all.append(arena, try arena.dupe(u8, entry.name));
        std.mem.sort([]const u8, all.items, {}, before);
        return all.items;
    }

    // encodes what changed, then checks every file decodes to its json's values: gives whether all do
    fn build(cli: *Cli, raw: []const u8, encoded: []const u8, out: *std.Io.Writer) !bool {
        const outer = cli.arena;
        var state: std.heap.ArenaAllocator = .init(outer);
        defer state.deinit();
        defer cli.arena = outer;
        var charts: usize = 0;
        var written: usize = 0;
        var mismatched: usize = 0;
        var before_bytes: u64 = 0;
        var after_bytes: u64 = 0;
        for (try cli.names(outer, raw)) |id| {
            const levels = cli.names(outer, try outer.print("{s}/{s}", .{ raw, id })) catch |err| switch (err) {
                error.NotDir => continue,
                else => return err,
            };
            for (levels) |level| {
                if (!std.mem.endsWith(u8, level, ".json") or std.mem.endsWith(u8, level, ".extras.json")) continue;
                _ = state.reset(.retain_capacity);
                cli.arena = state.allocator();
                const in = try cli.arena.print("{s}/{s}/{s}", .{ raw, id, level });
                const to = try cli.arena.print("{s}/{s}/{s}.phc", .{ encoded, id, level[0 .. level.len - ".json".len] });
                const chart = cli.parse(in) catch |err| switch (err) {
                    error.Refused => {
                        try out.print("{s}: {s}\n", .{ in, cli.diag.message });
                        mismatched += 1;
                        continue;
                    },
                    else => return err,
                };
                const made = try cli.modified(to);
                if (made == null or made.? <= (try cli.modified(in)).?) {
                    try cli.encode(&chart, to);
                    written += 1;
                }
                const file = try cli.read(to);
                const same = if (phc.decode(cli.arena, file, &cli.diag)) |decoded| phc.eql(&chart, &decoded) else |err| switch (err) {
                    error.Refused => false,
                    else => return err,
                };
                if (!same) {
                    try out.print("{s}: does not decode to {s}\n", .{ to, in });
                    mismatched += 1;
                }
                charts += 1;
                before_bytes += (try Dir.cwd().statFile(cli.io, in, .{})).size;
                after_bytes += file.len;
            }
        }
        try out.print("{d} charts: {d} bytes -> {d} bytes, {d} encoded, {d} mismatched\n", .{ charts, before_bytes, after_bytes, written, mismatched });
        return mismatched == 0;
    }
};

fn before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var buffer: [4096]u8 = undefined;
    var stdout: std.Io.File.Writer = .init(.stdout(), init.io, &buffer);
    const out = &stdout.interface;
    defer out.flush() catch {};
    var cli: Cli = .{ .io = init.io, .arena = arena };

    const Command = enum { decode, encode, build };
    const command = if (args.len == 5 and std.mem.eql(u8, args[1], "phc")) std.meta.stringToEnum(Command, args[2]) else null;
    const done = switch (command orelse {
        try out.writeAll(USAGE);
        return 2;
    }) {
        .decode => cli.decode(args[3], args[4]),
        .encode => if (cli.parse(args[3])) |chart| cli.encode(&chart, args[4]) else |err| err,
        .build => if (cli.build(args[3], args[4], out)) |same| return @intFromBool(!same) else |err| err,
    };
    done catch |err| switch (err) {
        error.Refused => {
            try out.print("{s}: {s}\n", .{ args[3], cli.diag.message });
            return 1;
        },
        else => return err,
    };
    return 0;
}
