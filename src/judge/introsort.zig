//! .NET's unstable introsort (ArraySortHelper): notes that tie are judged in the order it leaves them,
//! ported line by line from web/src/judge.ts
const std = @import("std");

/// float.CompareTo, which puts NaN first
pub fn compare(x: f64, y: f64) i32 {
    if (x < y) return -1;
    if (x > y) return 1;
    if (x == y) return 0;
    if (std.math.isNan(x)) return if (std.math.isNan(y)) 0 else -1;
    return 1;
}

/// sorts `a` in place by `cmp(context, x, y)`, negative when x goes first
pub fn sort(comptime T: type, a: []T, context: anytype, comptime cmp: fn (@TypeOf(context), T, T) i32) void {
    const S = struct {
        a: []T,
        context: @TypeOf(context),

        fn at(s: *const @This(), i: isize) T {
            return s.a[@intCast(i)];
        }

        fn put(s: *const @This(), i: isize, v: T) void {
            s.a[@intCast(i)] = v;
        }

        fn less(s: *const @This(), x: T, y: T) bool {
            return cmp(s.context, x, y) < 0;
        }

        fn swap(s: *const @This(), i: isize, j: isize) void {
            const t = s.at(i);
            s.put(i, s.at(j));
            s.put(j, t);
        }

        fn swapIfGreater(s: *const @This(), i: isize, j: isize) void {
            if (i != j and cmp(s.context, s.at(i), s.at(j)) > 0) s.swap(i, j);
        }

        fn insertion(s: *const @This(), lo: isize, hi: isize) void {
            var i = lo;
            while (i < hi) : (i += 1) {
                const t = s.at(i + 1);
                var j = i;
                while (j >= lo and s.less(t, s.at(j))) {
                    s.put(j + 1, s.at(j));
                    j -= 1;
                }
                s.put(j + 1, t);
            }
        }

        fn downHeap(s: *const @This(), start: isize, n: isize, lo: isize) void {
            var i = start;
            const d = s.at(lo + i - 1);
            while (i <= @divTrunc(n, 2)) {
                var c = 2 * i;
                if (c < n and s.less(s.at(lo + c - 1), s.at(lo + c))) c += 1;
                if (!s.less(d, s.at(lo + c - 1))) break;
                s.put(lo + i - 1, s.at(lo + c - 1));
                i = c;
            }
            s.put(lo + i - 1, d);
        }

        fn heapsort(s: *const @This(), lo: isize, hi: isize) void {
            const n = hi - lo + 1;
            var i = @divTrunc(n, 2);
            while (i >= 1) : (i -= 1) s.downHeap(i, n, lo);
            i = n;
            while (i >= 2) : (i -= 1) {
                s.swap(lo, lo + i - 1);
                s.downHeap(1, i - 1, lo);
            }
        }

        fn partition(s: *const @This(), lo: isize, hi: isize) isize {
            const mid = lo + @divTrunc(hi - lo, 2);
            s.swapIfGreater(lo, mid);
            s.swapIfGreater(lo, hi);
            s.swapIfGreater(mid, hi);
            const pivot = s.at(mid);
            s.swap(mid, hi - 1);
            var left = lo;
            var right = hi - 1;
            while (left < right) {
                left += 1;
                while (s.less(s.at(left), pivot)) left += 1;
                right -= 1;
                while (s.less(pivot, s.at(right))) right -= 1;
                if (left >= right) break;
                s.swap(left, right);
            }
            if (left != hi - 1) s.swap(left, hi - 1);
            return left;
        }

        fn sort(s: *const @This(), lo: isize, start: isize, depth_: u32) void {
            var depth = depth_;
            var hi = start;
            while (hi > lo) {
                const size = hi - lo + 1;
                if (size <= 16) {
                    if (size == 2) s.swapIfGreater(lo, hi) else if (size == 3) {
                        s.swapIfGreater(lo, hi - 1);
                        s.swapIfGreater(lo, hi);
                        s.swapIfGreater(hi - 1, hi);
                    } else s.insertion(lo, hi);
                    return;
                }
                if (depth == 0) return s.heapsort(lo, hi);
                depth -= 1;
                const p = s.partition(lo, hi);
                s.sort(p + 1, hi, depth);
                hi = p - 1;
            }
        }
    };
    const s: S = .{ .a = a, .context = context };
    var log: u32 = 0;
    var n = a.len;
    while (n >= 1) : (n >>= 1) log += 1;
    if (a.len > 1) s.sort(0, @intCast(a.len - 1), 2 * log);
}
