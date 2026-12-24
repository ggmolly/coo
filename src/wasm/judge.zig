//! the wasm exports of judge and of block areas, for the site
const std = @import("std");
const abi = @import("abi.zig");
const replays = @import("replay.zig");
const base = @import("base");
const phc = @import("phc");
const replay = @import("replay");
const judge = @import("judge");
const blocks = judge.blocks;

// what ts/judge.ts reads by offset
comptime {
    const offsets = .{ .t = 0, .hit = 8, .offset = 16, .line = 24, .index = 28, .judgement = 32, .below = 33, .hasHit = 34, .hasOffset = 35 };
    std.debug.assert(@sizeOf(judge.Hit) == 40);
    for (std.meta.fieldNames(@TypeOf(offsets))) |name| std.debug.assert(@offsetOf(judge.Hit, name) == @field(offsets, name));
}

/// the result packed: score, maxcombo, perfect, good, bad, miss, early, late, frozen, the count of hits and of the
/// timeline as 11 f64, then Hit[], then the timeline as 3 f64 each
fn pack(result: judge.Result) base.Error![]const u8 {
    const hits = std.mem.sliceAsBytes(result.hits);
    const timeline = std.mem.sliceAsBytes(result.timeline);
    const head = [_]f64{
        result.score,                       result.maxcombo, result.perfect, result.good,   result.bad,
        result.miss,                        result.early,    result.late,    result.frozen, @floatFromInt(result.hits.len),
        @floatFromInt(result.timeline.len),
    };
    const size = @sizeOf(@TypeOf(head));
    const out = try abi.arena().alignedAlloc(u8, .of(f64), size + hits.len + timeline.len);
    @memcpy(out[0..size], std.mem.asBytes(&head));
    @memcpy(out[size..][0..hits.len], hits);
    @memcpy(out[size + hits.len ..], timeline);
    return out;
}

// what an export making a handle returns when refused: no handle, the message in slot 0
fn none(message: []const u8) u32 {
    _ = abi.refuse(message);
    return 0;
}

fn screenOf(head: *const replay.Header) judge.Screen {
    return .{
        .mods = head.mods,
        .seed = head.seed,
        .mirror = head.mirror == 1,
        .challenge = head.challenge,
        .width = @floatFromInt(head.width),
        .height = @floatFromInt(head.height),
        .dpi = head.dpi,
    };
}

/// a .phc and a replay (signed: with its 96 last bytes). slot 0: the header as coo_replay_decode leaves it,
/// slot 1: the result packed, slots 2 and 3: Frame[] and Touch[]
export fn coo_judge(phc_ptr: u32, phc_len: u32, replay_ptr: u32, replay_len: u32, signed: u32) u32 {
    const arena = abi.arena();
    var diag: base.Diagnostic = .{};
    const chart = phc.decode(arena, abi.input(phc_ptr, phc_len), &diag) catch |err| return abi.fail(err, &diag);
    const data = abi.input(replay_ptr, if (signed != 0) replay_len -| replay.SIGNED else replay_len);
    const play = replay.decode(arena, data, &diag) catch |err| return abi.fail(err, &diag);
    var judging = judge.Judge.init(arena, &chart, screenOf(&play.header)) catch |err| return abi.fail(err, &diag);
    judging.feed(play.frames, play.touches) catch |err| return abi.fail(err, &diag);
    abi.out(0, replays.json(&play.header, &diag) catch |err| return abi.fail(err, &diag));
    abi.out(1, pack(judging.result()) catch |err| return abi.fail(err, &diag));
    abi.out(2, std.mem.sliceAsBytes(play.frames));
    abi.out(3, std.mem.sliceAsBytes(play.touches));
    return 0;
}

/// a .phc and the Screen -> a judge handle, 0 and slot 0 the message when refused
export fn coo_judge_new(phc_ptr: u32, phc_len: u32, mods: u32, seed: u32, mirror: u32, challenge: u32, width: f64, height: f64, dpi: f64) u32 {
    var diag: base.Diagnostic = .{};
    const chart = phc.decode(abi.arena(), abi.input(phc_ptr, phc_len), &diag) catch |err| return none(switch (err) {
        error.Refused => diag.message,
        error.OutOfMemory => "out of memory",
    });
    const screen: judge.Screen = .{
        .mods = mods,
        .seed = seed,
        .mirror = mirror == 1,
        .challenge = @intFromBool(challenge == 1),
        .width = width,
        .height = height,
        .dpi = dpi,
    };
    var judging = judge.Judge.init(abi.gpa, &chart, screen) catch return none("out of memory");
    return abi.make(judge.Judge, judging) catch {
        judging.deinit();
        return none("out of memory");
    };
}

/// a standalone replay chunk -> slots as coo_replay_decode
export fn coo_judge_feed(handle: u32, chunk_ptr: u32, chunk_len: u32) u32 {
    var diag: base.Diagnostic = .{};
    const play = replay.decode(abi.arena(), abi.input(chunk_ptr, chunk_len), &diag) catch |err| return abi.fail(err, &diag);
    abi.at(judge.Judge, handle).feed(play.frames, play.touches) catch |err| return abi.fail(err, &diag);
    abi.out(0, replays.json(&play.header, &diag) catch |err| return abi.fail(err, &diag));
    abi.out(1, std.mem.sliceAsBytes(play.frames));
    abi.out(2, std.mem.sliceAsBytes(play.touches));
    abi.out(3, std.mem.sliceAsBytes(play.clocks.?));
    return 0;
}

/// slot 0: the result packed
export fn coo_judge_result(handle: u32) u32 {
    var diag: base.Diagnostic = .{};
    abi.out(0, pack(abi.at(judge.Judge, handle).result()) catch |err| return abi.fail(err, &diag));
    return 0;
}

export fn coo_judge_free(handle: u32) void {
    abi.at(judge.Judge, handle).deinit();
    abi.free(judge.Judge, handle);
}

const Block = struct { arena: std.heap.ArenaAllocator, block: blocks.Block };

/// one RawBlockArea as json -> a block handle, 0 and slot 0 the message when refused
export fn coo_block_new(ptr: u32, len: u32) u32 {
    const tree = base.parse(abi.arena(), abi.input(ptr, len)) catch |err| return none(switch (err) {
        error.Json => "malformed",
        error.OutOfMemory => "out of memory",
    });
    var arena: std.heap.ArenaAllocator = .init(abi.gpa);
    const block = blocks.parse(arena.allocator(), tree, false) catch {
        arena.deinit();
        return none("out of memory");
    };
    return abi.make(Block, .{ .arena = arena, .block = block }) catch {
        arena.deinit();
        return none("out of memory");
    };
}

/// blockPose: writes x, y, w, h, rot as 5 f64 at out
export fn coo_block_pose(handle: u32, t: f64, W: f64, H: f64, out: u32) void {
    const pose = blocks.blockPose(&abi.at(Block, handle).block, t, W, H);
    @memcpy(abi.input(out, @sizeOf(blocks.BlockPose)), std.mem.asBytes(&pose));
}

export fn coo_block_free(handle: u32) void {
    abi.at(Block, handle).arena.deinit();
    abi.free(Block, handle);
}
