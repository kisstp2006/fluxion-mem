// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const testing = std.testing;
const mem = @import("fluxion_mem");
const layout = mem.layout;
const Allocator = std.mem.Allocator;
const Arena = mem.Arena;
const poison: u8 = 0xA5;
// -------------------------------------------------------------------------

test "an allocation is a bump" {
    var backing: [1024]u8 = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    try testing.expectEqual(@as(usize, 0), arena.used);
    try testing.expectEqual(@as(usize, 1024), arena.capacity());

    const first = try a.alloc(u8, 100);
    try testing.expectEqual(@as(usize, 100), arena.used);
    try testing.expectEqual(@as(usize, 924), arena.remaining());

    const second = try a.alloc(u8, 50);
    try testing.expectEqual(@as(usize, 150), arena.used);

    // Two allocations do not overlap, and both are inside the buffer.
    try testing.expect(arena.owns(first));
    try testing.expect(arena.owns(second));
    try testing.expect(@intFromPtr(second.ptr) >= @intFromPtr(first.ptr) + first.len);
}

test "alignment is honoured, and the padding is counted" {
    var backing: [1024]u8 align(64) = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    // One byte, to push the cursor somewhere awkward.
    _ = try a.alloc(u8, 1);
    try testing.expectEqual(@as(usize, 1), arena.used);

    const aligned = try a.alignedAlloc(u8, .fromByteUnits(64), 8);
    try testing.expect(std.mem.isAligned(@intFromPtr(aligned.ptr), 64));
    // The cursor moved past the padding as well as the allocation.
    try testing.expectEqual(@as(usize, 64 + 8), arena.used);

    // Every alignment the interface can ask for.
    inline for (.{ 1, 2, 4, 8, 16, 32, 64, 128 }) |n| {
        _ = try a.alloc(u8, 1); // knock the cursor off alignment again
        const p = try a.alignedAlloc(u8, .fromByteUnits(n), 3);
        try testing.expect(std.mem.isAligned(@intFromPtr(p.ptr), n));
    }
}

test "a full arena says so rather than overrunning" {
    var backing: [64]u8 = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    _ = try a.alloc(u8, 64);
    try testing.expectEqual(@as(usize, 0), arena.remaining());
    try testing.expectError(error.OutOfMemory, a.alloc(u8, 1));

    // And a request larger than the whole buffer fails without moving
    // anything.
    arena.reset();
    try testing.expectError(error.OutOfMemory, a.alloc(u8, 65));
    try testing.expectEqual(@as(usize, 0), arena.used);
}

test "reset gives everything back, and remembers how much there was" {
    var backing: [1024]u8 = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    _ = try a.alloc(u8, 700);
    try testing.expectEqual(@as(usize, 700), arena.high_water);

    arena.reset();
    try testing.expectEqual(@as(usize, 0), arena.used);
    // The high-water mark survives, because it is the answer to "how big
    // should this buffer be".
    try testing.expectEqual(@as(usize, 700), arena.high_water);

    // A smaller frame does not lower it.
    _ = try a.alloc(u8, 100);
    arena.reset();
    try testing.expectEqual(@as(usize, 700), arena.high_water);

    // A bigger one raises it.
    _ = try a.alloc(u8, 900);
    try testing.expectEqual(@as(usize, 900), arena.high_water);
}

test "mark and restore, nested" {
    var backing: [1024]u8 = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    _ = try a.alloc(u8, 100);
    const outer = arena.mark();

    _ = try a.alloc(u8, 200);
    const inner = arena.mark();

    _ = try a.alloc(u8, 300);
    try testing.expectEqual(@as(usize, 600), arena.used);

    arena.restore(inner);
    try testing.expectEqual(@as(usize, 300), arena.used);

    arena.restore(outer);
    try testing.expectEqual(@as(usize, 100), arena.used);

    // Restoring forwards does nothing, so restoring twice is harmless.
    arena.restore(inner);
    try testing.expectEqual(@as(usize, 100), arena.used);
    arena.restore(outer);
    try testing.expectEqual(@as(usize, 100), arena.used);
}

test "scope restores on the way out" {
    var backing: [1024]u8 = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    _ = try a.alloc(u8, 64);
    const before = arena.used;

    {
        const scratch = arena.scope();
        defer scratch.end();

        _ = try a.alloc(u8, 256);
        _ = try a.alloc(u8, 128);
        try testing.expect(arena.used > before);
    }

    try testing.expectEqual(before, arena.used);

    // And the high-water mark still remembers the peak inside the scope.
    try testing.expectEqual(@as(usize, 64 + 256 + 128), arena.high_water);
}

test "the last allocation can be freed and reused" {
    var backing: [1024]u8 = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    const first = try a.alloc(u8, 100);
    const second = try a.alloc(u8, 100);
    try testing.expectEqual(@as(usize, 200), arena.used);

    // Freeing the most recent one gives the space straight back.
    a.free(second);
    try testing.expectEqual(@as(usize, 100), arena.used);

    // So the next allocation lands in the same place.
    const third = try a.alloc(u8, 100);
    try testing.expectEqual(@intFromPtr(second.ptr), @intFromPtr(third.ptr));

    // Freeing anything else is a no-op, which is the bargain.
    a.free(first);
    try testing.expectEqual(@as(usize, 200), arena.used);
}

test "a loop that frees in order never grows" {
    // The stack-allocator case: allocate and free in reverse order, and the
    // arena stays where it started however long the loop runs.
    var backing: [4096]u8 = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    for (0..10_000) |i| {
        const outer = try a.alloc(u8, 64);
        const inner = try a.alloc(u8, 128);
        inner[0] = @truncate(i);
        a.free(inner);
        a.free(outer);
    }
    try testing.expectEqual(@as(usize, 0), arena.used);
    try testing.expectEqual(@as(usize, 192), arena.high_water);
}

test "resize grows and shrinks the last allocation in place" {
    var backing: [1024]u8 = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    var list: std.ArrayList(u32) = .empty;
    // An ArrayList growing into an arena reuses the same memory each time,
    // because every growth is of the last allocation.
    for (0..100) |i| try list.append(a, @intCast(i));
    try testing.expectEqual(@as(usize, 100), list.items.len);
    for (list.items, 0..) |v, i| try testing.expectEqual(@as(u32, @intCast(i)), v);

    // 100 u32s is 400 bytes; the arena holds a little more than that, not a
    // hundred separate copies of a growing buffer.
    try testing.expect(arena.used < 1024);

    // Shrinking the last allocation hands the tail back.
    const before = arena.used;
    _ = a.resize(list.allocatedSlice(), 10);
    try testing.expect(arena.used < before);
}

test "an allocation in the middle can shrink but not grow" {
    var backing: [1024]u8 = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    const middle = try a.alloc(u8, 100);
    _ = try a.alloc(u8, 100); // something after it

    try testing.expect(!a.resize(middle, 200));
    try testing.expect(a.resize(middle, 50));
    // Shrinking in the middle wastes the bytes rather than reclaiming them.
    try testing.expectEqual(@as(usize, 200), arena.used);
}

test "reset poisons what it takes back, in safe builds" {
    if (!@import("builtin").optimize.runtimeSafety()) return error.SkipZigTest;

    var backing: [256]u8 = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    const written = try a.alloc(u8, 64);
    @memset(written, 0x11);

    arena.reset();
    // The old contents are gone, so a pointer kept across a reset reads as
    // obvious rubbish rather than as plausible stale data.
    for (backing[0..64]) |byte| try testing.expectEqual(poison, byte);

    // Restore poisons too.
    _ = try a.alloc(u8, 32);
    const m = arena.mark();
    const later = try a.alloc(u8, 32);
    @memset(later, 0x22);
    arena.restore(m);
    for (backing[32..64]) |byte| try testing.expectEqual(poison, byte);
}

test "initAlloc takes its buffer once" {
    var arena: Arena = try .initAlloc(testing.allocator, 4096);
    defer arena.deinit(testing.allocator);

    const a = arena.allocator();
    try testing.expectEqual(@as(usize, 4096), arena.capacity());

    const items = try a.alloc(u64, 100);
    try testing.expectEqual(@as(usize, 100), items.len);
    try testing.expect(arena.owns(std.mem.sliceAsBytes(items)));
}

test "it holds the types a caller actually allocates" {
    var backing: [4096]u8 align(16) = undefined;
    var arena: Arena = .init(&backing);
    const a = arena.allocator();

    const Vertex = extern struct { x: f32, y: f32, z: f32 };
    const vertices = try a.alloc(Vertex, 64);
    try testing.expectEqual(@as(usize, 64), vertices.len);
    vertices[0] = .{ .x = 1, .y = 2, .z = 3 };
    try testing.expectEqual(@as(f32, 2), vertices[0].y);

    const one = try a.create(u64);
    one.* = 0xDEADBEEF;
    try testing.expectEqual(@as(u64, 0xDEADBEEF), one.*);

    const text = try a.dupe(u8, "a copy that lives until the frame ends");
    try testing.expectEqualStrings("a copy that lives until the frame ends", text);

    const formatted = try a.print("{d} vertices", .{vertices.len});
    try testing.expectEqualStrings("64 vertices", formatted);
}

test "a frame, several times over" {
    // What this is actually for: the same buffer, reused every frame, with
    // nothing allocated after startup.
    var arena: Arena = try .initAlloc(testing.allocator, 64 * 1024);
    defer arena.deinit(testing.allocator);
    const a = arena.allocator();

    for (0..600) |frame| {
        defer arena.reset();

        const visible = try a.alloc(u32, 200 + frame % 100);
        for (visible, 0..) |*id, i| id.* = @intCast(i);

        const commands = try a.print("draw {d} things", .{visible.len});
        try testing.expect(commands.len > 0);
    }

    try testing.expectEqual(@as(usize, 0), arena.used);
    // And it never came close to the buffer it was given.
    try testing.expect(arena.high_water < 64 * 1024);
}
