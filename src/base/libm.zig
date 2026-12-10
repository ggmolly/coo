//! musl 1.2.5's algorithms, bit for bit, no FMA: the one libm of every host
const std = @import("std");

pub fn sin(x: f64) f64 {
    _ = x;
    @panic("unported");
}

pub fn cos(x: f64) f64 {
    _ = x;
    @panic("unported");
}

pub fn asin(x: f64) f64 {
    _ = x;
    @panic("unported");
}

pub fn log(x: f64) f64 {
    _ = x;
    @panic("unported");
}

pub fn pow(x: f64, y: f64) f64 {
    _ = .{ x, y };
    @panic("unported");
}
