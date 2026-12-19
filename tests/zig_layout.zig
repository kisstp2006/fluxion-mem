// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const testing = std.testing;
const mem = @import("fluxion_mem");
const layout = mem.layout;
const Allocator = std.mem.Allocator;
const Alignment = mem.Alignment;
const forward = mem.layout.forward;
const backward = mem.layout.backward;
const isAligned = mem.layout.isAligned;
const padding = mem.layout.padding;
const stricter = mem.layout.stricter;
const bytes = mem.layout.bytes;
const owns = mem.layout.owns;
const ownsSlice = mem.layout.ownsSlice;
const alignSlice = mem.layout.alignSlice;
const size = mem.size;
// -------------------------------------------------------------------------

test "rounding up and down" {
    const sixteen: Alignment = .fromByteUnits(16);

    try testing.expectEqual(@as(usize, 0), forward(0, sixteen));
    try testing.expectEqual(@as(usize, 16), forward(1, sixteen));
    try testing.expectEqual(@as(usize, 16), forward(16, sixteen));
    try testing.expectEqual(@as(usize, 32), forward(17, sixteen));

    try testing.expectEqual(@as(usize, 0), backward(15, sixteen));
    try testing.expectEqual(@as(usize, 16), backward(16, sixteen));
    try testing.expectEqual(@as(usize, 16), backward(31, sixteen));

    // An alignment of one rounds nothing.
    const one: Alignment = .fromByteUnits(1);
    for ([_]usize{ 0, 1, 7, 1000 }) |n| {
        try testing.expectEqual(n, forward(n, one));
        try testing.expectEqual(n, backward(n, one));
        try testing.expectEqual(@as(usize, 0), padding(n, one));
    }
}

test "padding is the gap rounding would close" {
    const eight: Alignment = .fromByteUnits(8);
    try testing.expectEqual(@as(usize, 0), padding(0, eight));
    try testing.expectEqual(@as(usize, 7), padding(1, eight));
    try testing.expectEqual(@as(usize, 1), padding(7, eight));
    try testing.expectEqual(@as(usize, 0), padding(8, eight));

    // Which is the identity it is defined by, at every alignment.
    inline for (.{ 1, 2, 4, 8, 16, 64, 4096 }) |n| {
        const a: Alignment = .fromByteUnits(n);
        var value: usize = 0;
        while (value < 200) : (value += 1) {
            try testing.expectEqual(forward(value, a), value + padding(value, a));
            try testing.expect(isAligned(forward(value, a), a));
        }
    }
}

test "isAligned" {
    const sixty_four: Alignment = .fromByteUnits(64);
    try testing.expect(isAligned(0, sixty_four));
    try testing.expect(isAligned(128, sixty_four));
    try testing.expect(!isAligned(1, sixty_four));
    try testing.expect(!isAligned(63, sixty_four));
}

test "stricter takes the larger of two" {
    const four: Alignment = .fromByteUnits(4);
    const sixteen: Alignment = .fromByteUnits(16);
    try testing.expectEqual(sixteen, stricter(four, sixteen));
    try testing.expectEqual(sixteen, stricter(sixteen, four));
    try testing.expectEqual(four, stricter(four, four));

    try testing.expectEqual(@as(usize, 16), bytes(sixteen));
    try testing.expectEqual(@as(usize, 1), bytes(.fromByteUnits(1)));
}

test "owns" {
    var buffer: [64]u8 = undefined;
    const region: []u8 = &buffer;

    try testing.expect(owns(region, region.ptr));
    try testing.expect(owns(region, region.ptr + 63));
    // One past the end is the next region's business.
    try testing.expect(!owns(region, region.ptr + 64));

    try testing.expect(ownsSlice(region, region[0..64]));
    try testing.expect(ownsSlice(region, region[10..20]));
    // A slice that runs off the end is not held.
    try testing.expect(!ownsSlice(region, region.ptr[0..65]));

    var other: [8]u8 = undefined;
    try testing.expect(!owns(region, &other));
    try testing.expect(!ownsSlice(region, &other));
}

test "alignSlice trims the front" {
    var raw: [64]u8 align(64) = undefined;

    // Already aligned: nothing is trimmed.
    const sixteen: Alignment = .fromByteUnits(16);
    const whole = alignSlice(&raw, sixteen).?;
    try testing.expectEqual(@as(usize, 64), whole.len);

    // Starting one byte in, fifteen bytes go.
    const offset = alignSlice(raw[1..], sixteen).?;
    try testing.expectEqual(@as(usize, 48), offset.len);
    try testing.expect(isAligned(@intFromPtr(offset.ptr), sixteen));

    // A buffer too small to align at all has nothing to give.
    try testing.expect(alignSlice(raw[1..8], sixteen) == null);
    try testing.expect(alignSlice(raw[0..0], sixteen) == null);
}

test "sizes are printed the way a person reads them" {
    var buf: [64]u8 = undefined;

    const cases = [_]struct { n: usize, text: []const u8 }{
        .{ .n = 0, .text = "0 B" },
        .{ .n = 1, .text = "1 B" },
        .{ .n = 1023, .text = "1023 B" },
        .{ .n = 1024, .text = "1.0 KiB" },
        .{ .n = 1536, .text = "1.5 KiB" },
        .{ .n = 1024 * 1024, .text = "1.0 MiB" },
        .{ .n = 340_123_456, .text = "324.4 MiB" },
        .{ .n = 1024 * 1024 * 1024, .text = "1.0 GiB" },
    };

    for (cases) |c| {
        var w = std.Io.Writer.fixed(&buf);
        try w.print("{f}", .{size(c.n)});
        try testing.expectEqualStrings(c.text, w.buffered());
    }
}

test "the default alignment holds a pointer" {
    try testing.expect(bytes(default) >= @sizeOf(usize));
    try testing.expect(isAligned(bytes(default), .of(*anyopaque)));
}

const default = layout.default;
