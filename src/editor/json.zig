//! project.json read into a document and written back
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const Doc = @import("doc.zig").Doc;

/// goes through base.json and refuses a value of the wrong type
pub fn parse(gpa: Allocator, text: []const u8, diag: *base.Diagnostic) base.Error!Doc {
    _ = .{ gpa, text, diag };
    @panic("unported");
}

/// keys in project.ts's declaration order, numbers with fmt.shortest, -0 as 0
pub fn write(doc: *const Doc, w: *Writer) Writer.Error!void {
    _ = .{ doc, w };
    @panic("unported");
}
