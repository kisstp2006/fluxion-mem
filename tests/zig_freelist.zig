// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const testing = std.testing;
const mem = @import("fluxion_mem");
const layout = mem.layout;
const Allocator = std.mem.Allocator;
const FreeList = mem.FreeList;
// -------------------------------------------------------------------------

test "a fresh region is one free block" {
    var backing: [4096]u8 align(16) = undefined;
    var list: FreeList = .init(&backing);

    try testing.expectEqual(@as(usize, 1), list.blockCount());
    try testing.expectEqual(@as(usize, 4096), list.capacity());
    try testing.expectEqual(@as(usize, 4096), list.freeBytes());
    try testing.expectEqual(@as(usize, 0), list.used);
    try testing.expect(list.verify());
}

test "allocate, free, and the region is whole again" {
    var backing: [4096]u8 align(16) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();

    const first = try a.alloc(u8, 100);
    const second = try a.alloc(u8, 200);
    const third = try a.alloc(u8, 300);
    try testing.expect(list.verify());
    try testing.expect(list.used >= 600);

    a.free(second);
    try testing.expect(list.verify());
    a.free(first);
    try testing.expect(list.verify());
    a.free(third);
    try testing.expect(list.verify());

    // Everything back, and coalesced into the single block it started as.
    try testing.expectEqual(@as(usize, 0), list.used);
    try testing.expectEqual(@as(usize, 1), list.blockCount());
    try testing.expectEqual(@as(usize, 4096), list.freeBytes());
}

test "freed neighbours are joined back together" {
    var backing: [4096]u8 align(16) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();

    const one = try a.alloc(u8, 512);
    const two = try a.alloc(u8, 512);
    const three = try a.alloc(u8, 512);
    // A wall big enough that what is left over at the end is smaller than the
    // holes, so `largestFree` is measuring the holes and not the tail.
    _ = try a.alloc(u8, 2048);

    // Free the outer two: two separate holes, with `two` still between them.
    a.free(one);
    a.free(three);
    try testing.expect(list.verify());
    try testing.expectEqual(@as(usize, 3), list.blockCount()); // two holes + the tail
    try testing.expectEqual(@as(usize, 512), list.largestFree());

    // Free the one between them, and all three become one.
    a.free(two);
    try testing.expect(list.verify());
    try testing.expectEqual(@as(usize, 2), list.blockCount()); // the joined hole + the tail
    try testing.expectEqual(@as(usize, 1536), list.largestFree());

    // Which is a block that none of the three could have held on its own.
    const big = try a.alloc(u8, 1500);
    try testing.expect(list.owns(big));
    try testing.expect(list.verify());
}

test "a hole is reused, and split when it is bigger than needed" {
    var backing: [4096]u8 align(16) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();

    _ = try a.alloc(u8, 256);
    const hole = try a.alloc(u8, 1024);
    _ = try a.alloc(u8, 256);

    const address = @intFromPtr(hole.ptr);
    a.free(hole);

    // A smaller allocation lands in the hole and leaves the rest of it free.
    const small = try a.alloc(u8, 100);
    try testing.expectEqual(address, @intFromPtr(small.ptr));
    try testing.expect(list.verify());

    // And the remainder of the hole is still usable.
    const rest = try a.alloc(u8, 800);
    try testing.expect(list.owns(rest));
    try testing.expect(list.verify());
}

test "alignment is honoured, and the gap in front stays usable" {
    var backing: [8192]u8 align(4096) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();

    inline for (.{ 1, 2, 4, 8, 16, 32, 64, 128, 256 }) |n| {
        // Something small first, so the next block does not start aligned.
        const shim = try a.alloc(u8, 17);
        const p = try a.alignedAlloc(u8, .fromByteUnits(n), 40);

        try testing.expect(std.mem.isAligned(@intFromPtr(p.ptr), n));
        try testing.expect(list.owns(p));
        try testing.expect(list.verify());

        a.free(p);
        a.free(shim);
        try testing.expect(list.verify());
    }

    // Everything came back.
    try testing.expectEqual(@as(usize, 0), list.used);
    try testing.expectEqual(@as(usize, 1), list.blockCount());
}

test "a large alignment leaves a hole that is itself allocatable" {
    var backing: [8192]u8 align(4096) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();

    _ = try a.alloc(u8, 8); // knock the front off alignment
    const aligned = try a.alignedAlloc(u8, .fromByteUnits(512), 64);
    try testing.expect(std.mem.isAligned(@intFromPtr(aligned.ptr), 512));
    try testing.expect(list.verify());

    // The gap the alignment skipped is a free block, and it can be used.
    try testing.expect(list.blockCount() >= 2);
    const in_the_gap = try a.alloc(u8, 32);
    try testing.expect(@intFromPtr(in_the_gap.ptr) < @intFromPtr(aligned.ptr));
    try testing.expect(list.verify());
}

test "a full region says so" {
    var backing: [1024]u8 align(16) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();

    const whole = try a.alloc(u8, 1024);
    try testing.expectEqual(@as(usize, 0), list.freeBytes());
    try testing.expectError(error.OutOfMemory, a.alloc(u8, 1));

    a.free(whole);
    try testing.expectEqual(@as(usize, 1024), list.freeBytes());

    // And a request larger than the region never succeeds.
    try testing.expectError(error.OutOfMemory, a.alloc(u8, 2048));
    try testing.expect(list.verify());
}

test "fragmentation is visible, and is what it costs" {
    var backing: [4096]u8 align(16) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();

    // Sixteen blocks, then free every other one.
    var blocks: [16][]u8 = undefined;
    for (&blocks) |*b| b.* = try a.alloc(u8, 200);

    var i: usize = 0;
    while (i < 16) : (i += 2) a.free(blocks[i]);
    try testing.expect(list.verify());

    // Plenty free in total...
    try testing.expect(list.freeBytes() >= 8 * 200);
    // ...but no single block big enough for half of it, which is exactly the
    // failure this allocator can have and an arena cannot.
    try testing.expect(list.largestFree() < 8 * 200);
    try testing.expectError(error.OutOfMemory, a.alloc(u8, 8 * 200));
    try testing.expect(list.blockCount() > 4);

    // Freeing the rest joins it all back into one.
    i = 1;
    while (i < 16) : (i += 2) a.free(blocks[i]);
    try testing.expectEqual(@as(usize, 1), list.blockCount());
    try testing.expect(list.verify());
}

test "resize grows into the block after, and shrinks by giving the tail back" {
    var backing: [4096]u8 align(16) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();

    var block = try a.alloc(u8, 100);
    const address = @intFromPtr(block.ptr);

    // Nothing after it but free space, so it grows where it stands.
    try testing.expect(a.resize(block, 500));
    block.len = 500;
    try testing.expectEqual(address, @intFromPtr(block.ptr));
    try testing.expect(list.verify());

    // Shrinking hands the tail back.
    const before = list.used;
    try testing.expect(a.resize(block, 100));
    block.len = 100;
    try testing.expect(list.used < before);
    try testing.expect(list.verify());

    // With something immediately after it, it cannot grow.
    const wall = try a.alloc(u8, 64);
    _ = wall;
    try testing.expect(!a.resize(block, 4000));
    try testing.expect(list.verify());
}

test "an ArrayList lives in it" {
    var backing: [8192]u8 align(16) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();

    var items: std.ArrayList(u64) = .empty;
    defer items.deinit(a);

    for (0..300) |i| try items.append(a, i);
    try testing.expectEqual(@as(usize, 300), items.items.len);
    for (items.items, 0..) |v, i| try testing.expectEqual(i, v);
    try testing.expect(list.verify());

    // And a second one alongside it.
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(a);
    for (0..20) |_| try names.append(a, "x");
    try testing.expect(list.verify());
}

test "reset puts it back to one block whatever was live" {
    var backing: [4096]u8 align(16) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();

    for (0..10) |_| _ = try a.alloc(u8, 64);
    try testing.expect(list.used > 0);
    try testing.expect(list.blockCount() >= 1);

    list.reset();
    try testing.expectEqual(@as(usize, 0), list.used);
    try testing.expectEqual(@as(usize, 1), list.blockCount());
    try testing.expectEqual(list.capacity(), list.freeBytes());
    try testing.expect(list.verify());
}

test "a region too small to hold a block holds nothing" {
    var tiny: [4]u8 align(16) = undefined;
    var list: FreeList = .init(&tiny);
    const a = list.allocator();

    try testing.expectEqual(@as(usize, 0), list.blockCount());
    try testing.expectError(error.OutOfMemory, a.alloc(u8, 1));
    try testing.expect(list.verify());
}

test "the smallest request still gets a whole block" {
    var backing: [1024]u8 align(16) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();

    // One byte occupies `min_block`, because a block has to be able to
    // describe itself once it is freed.
    const one = try a.alloc(u8, 1);
    try testing.expectEqual(min_block, list.used);
    a.free(one);
    try testing.expectEqual(@as(usize, 0), list.used);
    try testing.expect(list.verify());
}

test "churn: five thousand random allocations and frees" {
    var list: FreeList = try .initAlloc(testing.allocator, 8 * 1024);
    defer list.deinit(testing.allocator);
    const a = list.allocator();

    var live: std.ArrayList([]u8) = .empty;
    defer live.deinit(testing.allocator);

    var prng: std.Random.DefaultPrng = .init(0xF2EE1157);
    const rng = prng.random();

    var refused: usize = 0;
    for (0..5000) |_| {
        if (live.items.len > 0 and rng.boolean()) {
            const which = rng.uintLessThan(usize, live.items.len);
            const block = live.swapRemove(which);
            // What was written into it is still what is there.
            for (block) |byte| try testing.expectEqual(@as(u8, 0x5C), byte);
            a.free(block);
        } else {
            const size = 1 + rng.uintLessThan(usize, 700);
            const alignment: Alignment = .fromByteUnits(
                @as(usize, 1) << @intCast(rng.uintLessThan(u6, 7)),
            );
            const block = a.rawAlloc(size, alignment, 0) orelse {
                refused += 1;
                continue;
            };
            const slice = block[0..size];
            try testing.expect(std.mem.isAligned(@intFromPtr(slice.ptr), alignment.toByteUnits()));
            @memset(slice, 0x5C);
            try live.append(testing.allocator, slice);
        }
        try testing.expect(list.verify());
    }

    // Free what is left, and the region must come back whole.
    for (live.items) |block| a.free(block);
    try testing.expect(list.verify());
    try testing.expectEqual(@as(usize, 0), list.used);
    try testing.expectEqual(@as(usize, 1), list.blockCount());

    // It did refuse some, which is the point of a fixed region.
    try testing.expect(refused > 0);
}

test "live allocations never overlap" {
    var list: FreeList = try .initAlloc(testing.allocator, 16 * 1024);
    defer list.deinit(testing.allocator);
    const a = list.allocator();

    var live: std.ArrayList([]u8) = .empty;
    defer live.deinit(testing.allocator);

    var prng: std.Random.DefaultPrng = .init(0x0FFA1AB);
    const rng = prng.random();

    for (0..400) |_| {
        if (live.items.len > 3 and rng.boolean()) {
            a.free(live.swapRemove(rng.uintLessThan(usize, live.items.len)));
        } else {
            const block = a.alloc(u8, 1 + rng.uintLessThan(usize, 200)) catch continue;
            try live.append(testing.allocator, block);
        }

        // Every live block against every other one.
        for (live.items, 0..) |x, i| {
            for (live.items[i + 1 ..]) |y| {
                const x_start = @intFromPtr(x.ptr);
                const y_start = @intFromPtr(y.ptr);
                try testing.expect(x_start + x.len <= y_start or y_start + y.len <= x_start);
            }
        }
    }
    for (live.items) |block| a.free(block);
    try testing.expect(list.verify());
}

test "printing says how full it is" {
    var backing: [4096]u8 align(16) = undefined;
    var list: FreeList = .init(&backing);
    const a = list.allocator();
    _ = try a.alloc(u8, 1024);

    var buf: [160]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try w.print("{f}", .{&list});
    try testing.expect(std.mem.find(u8, w.buffered(), "1.0 KiB of 4.0 KiB used") != null);
    try testing.expect(std.mem.find(u8, w.buffered(), "1 free blocks") != null);
}

const min_block = FreeList.min_block;
const Alignment = mem.Alignment;

test "where the last call left off changes how soon a block is found, never which" {
    // Two lists over buffers at the same alignment, fed the same calls: one
    // keeps its finger, the other has it dropped before every call, so walks
    // from the first block each time.
    const size = 64 * 1024;
    const left = try testing.allocator.alignedAlloc(u8, .fromByteUnits(4096), size);
    defer testing.allocator.free(left);
    const right = try testing.allocator.alignedAlloc(u8, .fromByteUnits(4096), size);
    defer testing.allocator.free(right);
    var fast: FreeList = .init(left);
    var slow: FreeList = .init(right);
    const Live = struct { offset: usize, len: usize };
    var live: std.ArrayList(Live) = .empty;
    defer live.deinit(testing.allocator);
    var prng: std.Random.DefaultPrng = .init(0xF1A6E2);
    const rng = prng.random();
    for (0..20000) |_| {
        slow.finger = null;
        const choice = rng.uintLessThan(u8, 10);
        if (choice < 4 or live.items.len == 0) {
            const len = 1 + rng.uintLessThan(usize, if (rng.uintLessThan(u8, 8) == 0) 3000 else 200);
            const alignment: Alignment = .fromByteUnits(@as(usize, 1) << @intCast(rng.uintLessThan(u6, 7)));
            const a = fast.allocator().rawAlloc(len, alignment, 0);
            const b = slow.allocator().rawAlloc(len, alignment, 0);
            try testing.expectEqual(a == null, b == null);
            if (a) |p| {
                try testing.expectEqual(@intFromPtr(p) - @intFromPtr(left.ptr), @intFromPtr(b.?) - @intFromPtr(right.ptr));
                try live.append(testing.allocator, .{ .offset = @intFromPtr(p) - @intFromPtr(left.ptr), .len = len });
            }
        } else if (choice < 8) {
            const block = live.swapRemove(rng.uintLessThan(usize, live.items.len));
            fast.allocator().free(left[block.offset..][0..block.len]);
            slow.allocator().free(right[block.offset..][0..block.len]);
        } else {
            const block = &live.items[rng.uintLessThan(usize, live.items.len)];
            const len = 1 + rng.uintLessThan(usize, 400);
            const a = fast.allocator().resize(left[block.offset..][0..block.len], len);
            try testing.expectEqual(a, slow.allocator().resize(right[block.offset..][0..block.len], len));
            if (a) block.len = len;
        }
        try testing.expectEqual(fast.used, slow.used);
        try testing.expectEqual(fast.high_water, slow.high_water);
        try testing.expectEqual(fast.blockCount(), slow.blockCount());
        try testing.expectEqual(fast.largestFree(), slow.largestFree());
    }
    try testing.expect(fast.verify() and slow.verify());
}
