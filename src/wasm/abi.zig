//! how coo.wasm and ts/wasm.ts talk: pointers are u32 offsets in the exported memory, a one-shot function returns
//! 0 and leaves its outputs in 4 slots, or returns 1 with the message in slot 0
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");

/// what outlives a call: handles, and inputs js keeps
pub const gpa = std.heap.wasm_allocator;

var call: std.heap.ArenaAllocator = .init(gpa);
var slots: [4][]const u8 = @splat("");
var file: []const u8 = "";

/// the call arena: inputs and outputs of one call, freed by the wrapper's next `coo_reset`
pub fn arena() Allocator {
    return call.allocator();
}

pub fn input(ptr: u32, len: u32) []u8 {
    // the wrapper gives 0 for an empty input, which is no pointer
    return if (len == 0) &.{} else @as([*]u8, @ptrFromInt(ptr))[0..len];
}

/// leaves bytes (of the call arena, or static) in output slot i
pub fn out(i: u2, bytes: []const u8) void {
    slots[i] = bytes;
}

pub fn refuse(message: []const u8) u32 {
    out(0, message);
    return 1;
}

/// what a one-shot export returns for a core function's error
pub fn fail(err: base.Error, diag: *const base.Diagnostic) u32 {
    return refuse(switch (err) {
        error.Refused => diag.message,
        error.OutOfMemory => "out of memory",
    });
}

/// the bytes the wrapper gave from inside an import (`coo_file`), until the next one
pub fn given() []const u8 {
    return file;
}

/// a long-lived object as a handle: its address, never 0
pub fn make(comptime T: type, value: T) Allocator.Error!u32 {
    const object = try gpa.create(T);
    object.* = value;
    return @intFromPtr(object);
}

pub fn at(comptime T: type, handle: u32) *T {
    return @ptrFromInt(handle);
}

pub fn free(comptime T: type, handle: u32) void {
    gpa.destroy(at(T, handle));
}

export fn coo_reset() void {
    // retain_capacity would ask for one block as big as the last call's whole arena, which wasm_allocator can't
    // make of the freed ones: memory grew by the largest call each time. freed blocks are reused by size class
    _ = call.reset(.free_all);
    slots = @splat("");
}

/// bytes in the call arena for an input, 0 when memory ran out
export fn coo_alloc(len: u32) u32 {
    const bytes = arena().alloc(u8, len) catch return 0;
    return @intFromPtr(bytes.ptr);
}

/// bytes js owns until it drops them, 0 when memory ran out
export fn coo_keep(len: u32) u32 {
    const bytes = gpa.alloc(u8, len) catch return 0;
    return @intFromPtr(bytes.ptr);
}

export fn coo_drop(ptr: u32, len: u32) void {
    gpa.free(input(ptr, len));
}

export fn coo_out(i: u32) u32 {
    return @intFromPtr(slots[i & 3].ptr);
}

export fn coo_len(i: u32) u32 {
    return @intCast(slots[i & 3].len);
}

export fn coo_give(ptr: u32, len: u32) void {
    file = input(ptr, len);
}
