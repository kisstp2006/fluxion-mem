// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const fx_meta = @import("fx_meta.zig");
const testing = std.testing;
const mem = @import("fluxion_mem");
const layout = mem.layout;
const Allocator = std.mem.Allocator;
const Tracking = mem.Tracking;
// -------------------------------------------------------------------------

const Category = enum { textures, meshes, audio, scratch };
const Tracker = Tracking(Category);

test "each category counts its own" {
    var tracker: Tracker = .init(testing.allocator);
    const textures = tracker.allocator(.textures);
    const meshes = tracker.allocator(.meshes);

    const t = try textures.alloc(u8, 1000);
    defer textures.free(t);
    const m = try meshes.alloc(u8, 300);
    defer meshes.free(m);

    try testing.expectEqual(@as(usize, 1000), tracker.stats(.textures).live_bytes);
    try testing.expectEqual(@as(usize, 1), tracker.stats(.textures).live_count);
    try testing.expectEqual(@as(usize, 300), tracker.stats(.meshes).live_bytes);
    // A category nothing went through is empty.
    try testing.expectEqual(@as(usize, 0), tracker.stats(.audio).live_bytes);
    try testing.expect(tracker.stats(.audio).isEmpty());

    try testing.expectEqual(@as(usize, 1300), tracker.totals().live_bytes);
    try testing.expectEqual(@as(usize, 2), tracker.totals().live_count);
}

test "freeing takes it off again" {
    var tracker: Tracker = .init(testing.allocator);
    const a = tracker.allocator(.textures);

    const one = try a.alloc(u8, 500);
    const two = try a.alloc(u8, 700);
    try testing.expectEqual(@as(usize, 1200), tracker.stats(.textures).live_bytes);

    a.free(one);
    try testing.expectEqual(@as(usize, 700), tracker.stats(.textures).live_bytes);
    try testing.expectEqual(@as(usize, 1), tracker.stats(.textures).live_count);

    a.free(two);
    try testing.expect(tracker.stats(.textures).isEmpty());
    try testing.expect(!tracker.leaked());
}

test "the peak is what a budget is sized by, and the total is churn" {
    var tracker: Tracker = .init(testing.allocator);
    const a = tracker.allocator(.scratch);

    // A hundred turns of allocate-and-free: a small peak, a large total.
    for (0..100) |_| {
        const block = try a.alloc(u8, 1024);
        a.free(block);
    }

    const s = tracker.stats(.scratch);
    try testing.expectEqual(@as(usize, 0), s.live_bytes);
    try testing.expectEqual(@as(usize, 1024), s.peak_bytes);
    try testing.expectEqual(@as(usize, 100 * 1024), s.total_bytes);
    try testing.expectEqual(@as(usize, 100), s.total_count);
    // Which is exactly the shape that says "this should have been an arena".
    try testing.expect(s.total_bytes > s.peak_bytes * 10);
}

test "a leak has a category name on it" {
    var tracker: Tracker = .init(testing.allocator);
    const textures = tracker.allocator(.textures);
    const meshes = tracker.allocator(.meshes);

    const kept = try textures.alloc(u8, 4096);
    const returned = try meshes.alloc(u8, 100);
    meshes.free(returned);

    try testing.expect(tracker.leaked());
    try testing.expectEqual(@as(usize, 1), tracker.leakCount());
    try testing.expect(!tracker.stats(.textures).isEmpty());
    try testing.expect(tracker.stats(.meshes).isEmpty());

    textures.free(kept);
    try testing.expect(!tracker.leaked());
    try testing.expectEqual(@as(usize, 0), tracker.leakCount());
}

test "a limit refuses rather than letting a subsystem take the machine" {
    var tracker: Tracker = .init(testing.allocator);
    const a = tracker.allocator(.textures);

    tracker.setLimit(.textures, 4096);
    try testing.expectEqual(@as(usize, 4096), tracker.limitOf(.textures));

    const first = try a.alloc(u8, 3000);
    defer a.free(first);

    // Under the limit.
    const second = try a.alloc(u8, 1000);
    defer a.free(second);

    // Over it: refused here, not by the operating system later.
    try testing.expectError(error.OutOfMemory, a.alloc(u8, 500));
    try testing.expectEqual(@as(usize, 1), tracker.stats(.textures).refused_count);
    // And nothing was counted for the request that failed.
    try testing.expectEqual(@as(usize, 4000), tracker.stats(.textures).live_bytes);

    // Another category is unaffected by the texture budget.
    const meshes = tracker.allocator(.meshes);
    const m = try meshes.alloc(u8, 100_000);
    defer meshes.free(m);
}

test "a limit can be lifted and lowered" {
    var tracker: Tracker = .init(testing.allocator);
    const a = tracker.allocator(.audio);

    tracker.setLimit(.audio, 1000);
    try testing.expectError(error.OutOfMemory, a.alloc(u8, 2000));

    tracker.setLimit(.audio, 0); // no limit
    const block = try a.alloc(u8, 2000);
    defer a.free(block);

    // Lowering it below what is already live does not free anything, but it
    // does stop the next allocation.
    tracker.setLimit(.audio, 100);
    try testing.expectEqual(@as(usize, 2000), tracker.stats(.audio).live_bytes);
    try testing.expectError(error.OutOfMemory, a.alloc(u8, 1));
}

test "growing and shrinking are accounted for" {
    var tracker: Tracker = .init(testing.allocator);
    const a = tracker.allocator(.meshes);

    var list: std.ArrayList(u64) = .empty;
    defer list.deinit(a);

    for (0..1000) |i| try list.append(a, i);

    // Whatever the growth strategy did, what is live matches what the list
    // is actually holding.
    const s = tracker.stats(.meshes);
    try testing.expectEqual(list.capacity * @sizeOf(u64), s.live_bytes);
    try testing.expect(s.peak_bytes >= s.live_bytes);
    try testing.expect(s.total_bytes >= s.live_bytes);

    list.clearAndFree(a);
    try testing.expect(tracker.stats(.meshes).isEmpty());
}

test "a shrink in place gives the bytes back to the count" {
    var tracker: Tracker = .init(testing.allocator);
    const a = tracker.allocator(.scratch);

    const block = try a.alloc(u8, 4096);
    try testing.expectEqual(@as(usize, 4096), tracker.stats(.scratch).live_bytes);

    if (a.resize(block, 1024)) {
        try testing.expectEqual(@as(usize, 1024), tracker.stats(.scratch).live_bytes);
        // A comptime-known slice bound gives a pointer-to-array, and `free`
        // wants a slice - so the type has to be said out loud.
        const shrunk: []u8 = block[0..1024];
        a.free(shrunk);
    } else {
        a.free(block);
    }
    try testing.expect(tracker.stats(.scratch).isEmpty());
}

test "resetCounters forgets a level without freeing it" {
    var tracker: Tracker = .init(testing.allocator);
    const a = tracker.allocator(.textures);

    const block = try a.alloc(u8, 2048);
    a.free(block);
    try testing.expectEqual(@as(usize, 2048), tracker.stats(.textures).total_bytes);

    tracker.setLimit(.textures, 9999);
    tracker.resetCounters();

    try testing.expectEqual(@as(usize, 0), tracker.stats(.textures).total_bytes);
    try testing.expectEqual(@as(usize, 0), tracker.stats(.textures).peak_bytes);
    // The budget is not part of what was measured, so it survives.
    try testing.expectEqual(@as(usize, 9999), tracker.limitOf(.textures));
}

test "it wraps whatever is underneath, including an arena" {
    const Arena = mem.Arena;

    var backing: [8192]u8 = undefined;
    var arena: Arena = .init(&backing);

    var tracker: Tracker = .init(arena.allocator());
    const a = tracker.allocator(.scratch);

    const block = try a.alloc(u8, 1000);
    try testing.expectEqual(@as(usize, 1000), tracker.stats(.scratch).live_bytes);
    try testing.expect(arena.used >= 1000);

    // The arena refuses eventually, and the refusal is counted here.
    try testing.expectError(error.OutOfMemory, a.alloc(u8, 100_000));
    try testing.expectEqual(@as(usize, 1), tracker.stats(.scratch).refused_count);

    a.free(block);
    try testing.expect(tracker.stats(.scratch).isEmpty());
}

test "the report says where the memory went" {
    var tracker: Tracker = .init(testing.allocator);
    const textures = tracker.allocator(.textures);
    const meshes = tracker.allocator(.meshes);

    tracker.setLimit(.textures, 1024 * 1024);

    const t = try textures.alloc(u8, 300 * 1024);
    defer textures.free(t);
    const m = try meshes.alloc(u8, 64 * 1024);
    defer meshes.free(m);

    var buf: [2048]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try tracker.report(&w);
    const text = w.buffered();

    // Every category is named, whether or not it holds anything.
    inline for (fx_meta.enumFields(@typeInfo(Category).@"enum")) |field| {
        try testing.expect(std.mem.find(u8, text, field.name) != null);
    }
    // The sizes are the readable kind.
    try testing.expect(std.mem.find(u8, text, "300.0 KiB") != null);
    try testing.expect(std.mem.find(u8, text, "64.0 KiB") != null);
    try testing.expect(std.mem.find(u8, text, "1.0 MiB") != null); // the limit
    // And the leak line, because two categories are still holding something.
    try testing.expect(std.mem.find(u8, text, "2 of 4 categories") != null);
}

test "the report says nothing about leaks when there are none" {
    var tracker: Tracker = .init(testing.allocator);
    const a = tracker.allocator(.audio);
    const block = try a.alloc(u8, 128);
    a.free(block);

    var buf: [2048]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try tracker.report(&w);
    try testing.expect(std.mem.find(u8, w.buffered(), "categories still hold") == null);
}

test "an enum with explicit values still lines up" {
    // The counters are indexed by position, not by the declared value, so an
    // enum with gaps in it works.
    const Sparse = enum(u8) { first = 10, second = 200, third = 3 };
    var tracker: Tracking(Sparse) = .init(testing.allocator);

    const first = tracker.allocator(.first);
    const second = tracker.allocator(.second);
    const third = tracker.allocator(.third);

    const a = try first.alloc(u8, 100);
    defer first.free(a);
    const b = try second.alloc(u8, 200);
    defer second.free(b);
    const c = try third.alloc(u8, 300);
    defer third.free(c);

    try testing.expectEqual(@as(usize, 100), tracker.stats(.first).live_bytes);
    try testing.expectEqual(@as(usize, 200), tracker.stats(.second).live_bytes);
    try testing.expectEqual(@as(usize, 300), tracker.stats(.third).live_bytes);
    try testing.expectEqual(@as(usize, 3), Tracking(Sparse).count);
}

test "one category on its own" {
    const Only = enum { everything };
    var tracker: Tracking(Only) = .init(testing.allocator);
    const a = tracker.allocator(.everything);

    const block = try a.alloc(u8, 42);
    try testing.expectEqual(@as(usize, 42), tracker.totals().live_bytes);
    a.free(block);
    try testing.expect(!tracker.leaked());
}

test "the counts follow every call, refused ones included" {
    // Random traffic under limits, over a child that runs out, against the
    // rules written out here: a refusal is counted when over budget or when
    // the child has nothing; a failed resize in the child is not. (No empty
    // blocks: std.mem.Allocator never passes those on.)
    var buffer: [16 * 1024]u8 align(16) = undefined;
    var child: std.heap.FixedBufferAllocator = .init(&buffer);
    var tracker: Tracker = .init(child.allocator());
    var allocators: [Tracker.count]Allocator = undefined;
    inline for (Tracker.tags, 0..) |tag, i| allocators[i] = tracker.allocator(tag);
    const Live = struct { memory: []u8, category: Category };
    var live: std.ArrayList(Live) = .empty;
    defer live.deinit(testing.allocator);
    var expected: [Tracker.count]mem.Counters = @splat(.{});
    var prng: std.Random.DefaultPrng = .init(0x7EAC);
    const rng = prng.random();
    for (0..5000) |step| {
        const category = rng.enumValue(Category);
        const slot = @backingInt(category);
        const want = &expected[slot];
        if (step % 500 == 0) {
            const limit = if (rng.boolean()) 0 else rng.uintLessThan(usize, 6000);
            tracker.setLimit(category, limit);
            want.limit = limit;
        }
        const choice = rng.uintLessThan(u8, 10);
        if (choice < 5 or live.items.len == 0) {
            const len = 1 + rng.uintLessThan(usize, 1500);
            const fits = want.limit == 0 or (want.live_bytes <= want.limit and len <= want.limit - want.live_bytes);
            if (allocators[slot].rawAlloc(len, .@"1", 0)) |p| {
                try testing.expect(fits);
                want.live_bytes += len;
                want.total_bytes += len;
                want.peak_bytes = @max(want.peak_bytes, want.live_bytes);
                want.live_count += 1;
                want.total_count += 1;
                try live.append(testing.allocator, .{ .memory = p[0..len], .category = category });
            } else want.refused_count += 1;
        } else if (choice < 8) {
            const block = live.swapRemove(rng.uintLessThan(usize, live.items.len));
            allocators[@backingInt(block.category)].free(block.memory);
            expected[@backingInt(block.category)].live_bytes -= block.memory.len;
            expected[@backingInt(block.category)].live_count -= 1;
        } else {
            const block = &live.items[rng.uintLessThan(usize, live.items.len)];
            const owner = &expected[@backingInt(block.category)];
            const len = 1 + rng.uintLessThan(usize, 1500);
            const old = block.memory.len;
            const fits = len <= old or owner.limit == 0 or (owner.live_bytes <= owner.limit and len - old <= owner.limit - owner.live_bytes);
            if (allocators[@backingInt(block.category)].resize(block.memory, len)) {
                try testing.expect(fits);
                if (len >= old) {
                    owner.live_bytes += len - old;
                    owner.total_bytes += len - old;
                    owner.peak_bytes = @max(owner.peak_bytes, owner.live_bytes);
                } else owner.live_bytes -= old - len;
                block.memory = block.memory.ptr[0..len];
            } else if (!fits) owner.refused_count += 1;
        }
        for (Tracker.tags, 0..) |tag, i| try testing.expectEqual(expected[i], tracker.stats(tag));
    }
    for (live.items) |block| allocators[@backingInt(block.category)].free(block.memory);
    try testing.expect(!tracker.leaked());
}
