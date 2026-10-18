// SPDX-License-Identifier: BSL-1.0
const std = @import("std");
const testing = std.testing;
const mem = @import("fluxion_mem");
const layout = mem.layout;
const Allocator = std.mem.Allocator;
const Stack = mem.Stack;
const Side = Stack.Side;
// -------------------------------------------------------------------------

test "the two ends grow towards each other" {
    var backing: [1024]u8 = undefined;
    var stack: Stack = .init(&backing);

    const front = stack.allocator(.front);
    const back = stack.allocator(.back);

    const a = try front.alloc(u8, 100);
    const b = try back.alloc(u8, 200);

    try testing.expectEqual(@as(usize, 100), stack.usedBy(.front));
    try testing.expectEqual(@as(usize, 200), stack.usedBy(.back));
    try testing.expectEqual(@as(usize, 724), stack.remaining());

    // The front block is at the bottom, the back block at the top.
    try testing.expectEqual(@intFromPtr(backing[0..].ptr), @intFromPtr(a.ptr));
    try testing.expectEqual(
        @intFromPtr(backing[0..].ptr) + 1024 - 200,
        @intFromPtr(b.ptr),
    );

    // And they do not overlap.
    try testing.expect(@intFromPtr(a.ptr) + a.len <= @intFromPtr(b.ptr));
    try testing.expectEqual(Side.front, stack.sideOf(a).?);
    try testing.expectEqual(Side.back, stack.sideOf(b).?);
}

test "neither end needs a budget: they share what is left" {
    var backing: [1000]u8 = undefined;
    var stack: Stack = .init(&backing);
    const front = stack.allocator(.front);
    const back = stack.allocator(.back);

    // The back takes most of it, and the front is not told in advance.
    _ = try back.alloc(u8, 900);
    try testing.expectEqual(@as(usize, 100), stack.remaining());

    _ = try front.alloc(u8, 100);
    try testing.expectEqual(@as(usize, 0), stack.remaining());

    // Now neither end can take another byte.
    try testing.expectError(error.OutOfMemory, front.alloc(u8, 1));
    try testing.expectError(error.OutOfMemory, back.alloc(u8, 1));

    // Giving one end back lets the other have it.
    stack.reset(.front);
    _ = try back.alloc(u8, 50);
    try testing.expectEqual(@as(usize, 950), stack.usedBy(.back));
}

test "they meet exactly, and not one byte past" {
    var backing: [256]u8 = undefined;
    var stack: Stack = .init(&backing);
    const front = stack.allocator(.front);
    const back = stack.allocator(.back);

    _ = try front.alloc(u8, 128);
    _ = try back.alloc(u8, 128);
    try testing.expectEqual(@as(usize, 0), stack.remaining());
    try testing.expectError(error.OutOfMemory, front.alloc(u8, 1));
    try testing.expectError(error.OutOfMemory, back.alloc(u8, 1));
}

test "alignment at both ends" {
    var backing: [2048]u8 align(64) = undefined;
    var stack: Stack = .init(&backing);
    const front = stack.allocator(.front);
    const back = stack.allocator(.back);

    inline for (.{ 1, 2, 4, 8, 16, 32, 64, 128 }) |n| {
        _ = try front.alloc(u8, 1); // knock both cursors off alignment
        _ = try back.alloc(u8, 1);

        const f = try front.alignedAlloc(u8, .fromByteUnits(n), 3);
        const b = try back.alignedAlloc(u8, .fromByteUnits(n), 3);

        try testing.expect(std.mem.isAligned(@intFromPtr(f.ptr), n));
        try testing.expect(std.mem.isAligned(@intFromPtr(b.ptr), n));
        try testing.expect(@intFromPtr(f.ptr) + f.len <= @intFromPtr(b.ptr));
    }
}

test "each end resets on its own" {
    var backing: [1024]u8 = undefined;
    var stack: Stack = .init(&backing);
    const front = stack.allocator(.front);
    const back = stack.allocator(.back);

    _ = try front.alloc(u8, 100);
    _ = try back.alloc(u8, 200);

    stack.reset(.front);
    try testing.expectEqual(@as(usize, 0), stack.usedBy(.front));
    // The level data is untouched.
    try testing.expectEqual(@as(usize, 200), stack.usedBy(.back));

    stack.resetAll();
    try testing.expectEqual(@as(usize, 0), stack.usedBy(.back));
    try testing.expectEqual(@as(usize, 1024), stack.remaining());

    // High-water marks survive both, because they are what sizes the buffer.
    try testing.expectEqual(@as(usize, 100), stack.highWater(.front));
    try testing.expectEqual(@as(usize, 200), stack.highWater(.back));
}

test "marks and scopes, at either end" {
    var backing: [1024]u8 = undefined;
    var stack: Stack = .init(&backing);
    const front = stack.allocator(.front);
    const back = stack.allocator(.back);

    _ = try front.alloc(u8, 50);
    _ = try back.alloc(u8, 50);

    const f = stack.mark(.front);
    const b = stack.mark(.back);

    _ = try front.alloc(u8, 200);
    _ = try back.alloc(u8, 200);

    stack.restore(.front, f);
    try testing.expectEqual(@as(usize, 50), stack.usedBy(.front));
    try testing.expectEqual(@as(usize, 250), stack.usedBy(.back));

    stack.restore(.back, b);
    try testing.expectEqual(@as(usize, 50), stack.usedBy(.back));

    {
        const s = stack.scope(.front);
        defer s.end();
        _ = try front.alloc(u8, 300);
        try testing.expectEqual(@as(usize, 350), stack.usedBy(.front));
    }
    try testing.expectEqual(@as(usize, 50), stack.usedBy(.front));
}

test "freeing in order works at either end; out of order does nothing" {
    var backing: [1024]u8 = undefined;
    var stack: Stack = .init(&backing);
    const front = stack.allocator(.front);
    const back = stack.allocator(.back);

    const f1 = try front.alloc(u8, 100);
    const f2 = try front.alloc(u8, 100);

    // Out of order: `f1` is not the newest, so nothing happens. That is the
    // arena bargain, and the reason `mark` and `restore` exist.
    front.free(f1);
    try testing.expectEqual(@as(usize, 200), stack.usedBy(.front));

    // In order, each one comes back as it is released - which makes this a
    // stack allocator and not merely a bump allocator.
    front.free(f2);
    try testing.expectEqual(@as(usize, 100), stack.usedBy(.front));
    front.free(f1);
    try testing.expectEqual(@as(usize, 0), stack.usedBy(.front));

    // The back end behaves the same way, downwards.
    const b1 = try back.alloc(u8, 100);
    const b2 = try back.alloc(u8, 100);

    back.free(b1);
    try testing.expectEqual(@as(usize, 200), stack.usedBy(.back));

    back.free(b2);
    try testing.expectEqual(@as(usize, 100), stack.usedBy(.back));
    back.free(b1);
    try testing.expectEqual(@as(usize, 0), stack.usedBy(.back));
}

test "a LIFO loop at the back settles rather than creeping" {
    // Freeing a back allocation does not recover the padding in front of it,
    // so the first turn of the loop loses it - and no turn after that does.
    var backing: [4096]u8 align(64) = undefined;
    var stack: Stack = .init(&backing);
    const back = stack.allocator(.back);

    _ = try back.alignedAlloc(u8, .fromByteUnits(64), 10);
    const after_first = stack.usedBy(.back);
    stack.reset(.back);

    var settled: usize = 0;
    for (0..1000) |i| {
        const p = try back.alignedAlloc(u8, .fromByteUnits(64), 10);
        back.free(p);
        if (i == 1) settled = stack.usedBy(.back);
        if (i > 1) try testing.expectEqual(settled, stack.usedBy(.back));
    }
    // It settles at a few bytes, not at a thousand allocations' worth.
    try testing.expect(stack.usedBy(.back) < after_first + 64);
    try testing.expect(stack.usedBy(.back) < 128);

    // And a restore recovers all of it.
    stack.reset(.back);
    try testing.expectEqual(@as(usize, 0), stack.usedBy(.back));
}

test "the front grows in place, so an ArrayList is cheap there" {
    var backing: [4096]u8 = undefined;
    var stack: Stack = .init(&backing);
    const front = stack.allocator(.front);

    var list: std.ArrayList(u32) = .empty;
    for (0..200) |i| try list.append(front, @intCast(i));

    try testing.expectEqual(@as(usize, 200), list.items.len);
    for (list.items, 0..) |v, i| try testing.expectEqual(@as(u32, @intCast(i)), v);
    // 200 u32s is 800 bytes, and the front holds not much more than that.
    try testing.expect(stack.usedBy(.front) < 2048);
}

test "a level, and the frames inside it" {
    // What this is actually for.
    var stack: Stack = try .initAlloc(testing.allocator, 64 * 1024);
    defer stack.deinit(testing.allocator);

    const level = stack.allocator(.back);
    const frame = stack.allocator(.front);

    // Loaded once.
    const mesh = try level.alloc(f32, 900);
    const texture = try level.alloc(u8, 4096);
    @memset(mesh, 1.5);
    @memset(texture, 0xFF);
    const level_used = stack.usedBy(.back);

    // And then six hundred frames on top of it.
    for (0..600) |i| {
        defer stack.reset(.front);

        const visible = try frame.alloc(u32, 100 + i % 50);
        for (visible, 0..) |*id, n| id.* = @intCast(n);
        const line = try std.fmt.allocPrint(frame, "frame {d}: {d} visible", .{ i, visible.len });
        try testing.expect(line.len > 0);

        // The level data is still there, and still correct.
        try testing.expectEqual(@as(f32, 1.5), mesh[450]);
        try testing.expectEqual(@as(u8, 0xFF), texture[2000]);
    }

    try testing.expectEqual(level_used, stack.usedBy(.back));
    try testing.expectEqual(@as(usize, 0), stack.usedBy(.front));
    try testing.expect(stack.highWater(.front) > 0);
}

test "sideOf and owns say what is theirs" {
    var backing: [512]u8 = undefined;
    var stack: Stack = .init(&backing);
    const front = stack.allocator(.front);
    const back = stack.allocator(.back);

    const f = try front.alloc(u8, 64);
    const b = try back.alloc(u8, 64);

    try testing.expect(stack.owns(f));
    try testing.expect(stack.owns(b));
    try testing.expectEqual(Side.front, stack.sideOf(f).?);
    try testing.expectEqual(Side.back, stack.sideOf(b).?);

    var elsewhere: [8]u8 = undefined;
    try testing.expect(!stack.owns(&elsewhere));
    try testing.expect(stack.sideOf(&elsewhere) == null);
    try testing.expectEqual(@as(usize, 512), stack.capacity());
}

test "a request larger than the whole buffer fails without moving anything" {
    var backing: [128]u8 = undefined;
    var stack: Stack = .init(&backing);
    const front = stack.allocator(.front);
    const back = stack.allocator(.back);

    try testing.expectError(error.OutOfMemory, front.alloc(u8, 129));
    try testing.expectError(error.OutOfMemory, back.alloc(u8, 129));
    try testing.expectEqual(@as(usize, 0), stack.usedBy(.front));
    try testing.expectEqual(@as(usize, 0), stack.usedBy(.back));
    try testing.expectEqual(@as(usize, 128), stack.remaining());
}
