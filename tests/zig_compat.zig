// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const mem = @import("fluxion_mem");
test "typed pool layout preserves small and over-aligned values" {
    inline for (.{ u8, u16, u128, struct { a: u8, b: u64 } }) |T| {
        var slots: [8]mem.Pool(T).Slot = undefined;
        var pool = mem.Pool(T).init(&slots);
        var values: [8]*T = undefined;
        for (&values) |*v| {
            v.* = pool.create().?;
            v.*.* = std.mem.zeroes(T);
            try std.testing.expect(std.mem.isAligned(@intFromPtr(v.*), @alignOf(T)));
        }
        for (values) |v| pool.destroy(v);
        try std.testing.expectEqual(@as(usize, 8), pool.available());
    }
}
test "alignment primitives remain available at compile time" {
    try std.testing.expectEqual(@as(usize, 64), comptime mem.layout.forward(33, .fromByteUnits(32)));
    try std.testing.expectEqual(@as(usize, 32), comptime mem.layout.backward(63, .fromByteUnits(32)));
    try std.testing.expectEqual(@as(usize, 31), comptime mem.layout.padding(33, .fromByteUnits(32)));
}
