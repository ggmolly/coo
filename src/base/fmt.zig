//! numbers as C's printf writes them, exact, ties to even
const std = @import("std");
const Writer = std.Io.Writer;

/// C printf("%.{precision}g")
pub fn g(w: *Writer, x: f64, precision: u8) Writer.Error!void {
    _ = .{ w, x, precision };
    @panic("unported");
}

/// C printf("%.{digits}f")
pub fn fixed(w: *Writer, x: f64, digits: u8) Writer.Error!void {
    _ = .{ w, x, digits };
    @panic("unported");
}

/// C printf("%d")
pub fn int(w: *Writer, v: i64) Writer.Error!void {
    _ = .{ w, v };
    @panic("unported");
}

/// the f64 that "%.9g" of x reads back as
pub fn g9(x: f64) f64 {
    _ = x;
    @panic("unported");
}

/// the shortest text that reads back as x, valid JSON
pub fn shortest(w: *Writer, x: f64) Writer.Error!void {
    _ = .{ w, x };
    @panic("unported");
}
