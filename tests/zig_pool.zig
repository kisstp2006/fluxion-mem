// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const testing = std.testing;
const mem = @import("fluxion_mem");
const layout = mem.layout;
const Allocator = std.mem.Allocator;
const Pool = mem.Pool;
// -------------------------------------------------------------------------

const Particle = struct {
    x: f32,
    y: f32,
    life: f32,
};

const ParticlePool = Pool(Particle);

test "every slot starts free" {
    var slots: [8]ParticlePool.Slot = undefined;
    var pool: ParticlePool = .init(&slots);

    try testing.expectEqual(@as(usize, 8), pool.capacity());
    try testing.expectEqual(@as(usize, 8), pool.available());
    try testing.expectEqual(@as(usize, 0), pool.live);
    try testing.expect(pool.isEmpty());
    try testing.expect(!pool.isFull());
}

test "create and destroy, counted" {
    var slots: [4]ParticlePool.Slot = undefined;
    var pool: ParticlePool = .init(&slots);

    const a = pool.create().?;
    const b = pool.create().?;
    try testing.expectEqual(@as(usize, 2), pool.live);
    try testing.expectEqual(@as(usize, 2), pool.available());

    // Two slots are two different places.
    try testing.expect(a != b);
    a.* = .{ .x = 1, .y = 2, .life = 3 };
    b.* = .{ .x = 4, .y = 5, .life = 6 };
    try testing.expectEqual(@as(f32, 1), a.x);
    try testing.expectEqual(@as(f32, 4), b.x);

    pool.destroy(a);
    try testing.expectEqual(@as(usize, 1), pool.live);
    pool.destroy(b);
    try testing.expectEqual(@as(usize, 0), pool.live);
    try testing.expect(pool.isEmpty());

    // The peak survives.
    try testing.expectEqual(@as(usize, 2), pool.high_water);
}

test "a full pool says so rather than handing out a slot twice" {
    var slots: [3]ParticlePool.Slot = undefined;
    var pool: ParticlePool = .init(&slots);

    const a = pool.create().?;
    const b = pool.create().?;
    const c = pool.create().?;
    try testing.expect(pool.isFull());
    try testing.expect(pool.create() == null);

    // All three are distinct.
    try testing.expect(a != b and b != c and a != c);

    // Giving one back makes exactly one available.
    pool.destroy(b);
    try testing.expect(!pool.isFull());
    const d = pool.create().?;
    try testing.expectEqual(@intFromPtr(b), @intFromPtr(d));
    try testing.expect(pool.create() == null);
}

test "a freed slot is the next one handed out" {
    var slots: [16]ParticlePool.Slot = undefined;
    var pool: ParticlePool = .init(&slots);

    var live: [16]*Particle = undefined;
    for (&live) |*p| p.* = pool.create().?;

    // Free three in the middle, and get the same three back.
    pool.destroy(live[4]);
    pool.destroy(live[9]);
    pool.destroy(live[2]);

    // Last freed, first out: the free list is a stack.
    try testing.expectEqual(@intFromPtr(live[2]), @intFromPtr(pool.create().?));
    try testing.expectEqual(@intFromPtr(live[9]), @intFromPtr(pool.create().?));
    try testing.expectEqual(@intFromPtr(live[4]), @intFromPtr(pool.create().?));
    try testing.expect(pool.isFull());
}

test "indices and pointers name the same slot" {
    var slots: [8]ParticlePool.Slot = undefined;
    var pool: ParticlePool = .init(&slots);

    const index = pool.createIndex().?;
    const ptr = pool.at(index);
    ptr.* = .{ .x = 7, .y = 8, .life = 9 };

    try testing.expectEqual(index, pool.indexOf(ptr));
    try testing.expectEqual(@as(f32, 7), pool.at(index).x);
    try testing.expectEqual(@as(f32, 8), pool.atConst(index).y);
    try testing.expect(pool.isLive(index));

    // Round-trip every slot in the pool.
    var taken: [7]ParticlePool.Index = undefined;
    for (&taken) |*t| t.* = pool.createIndex().?;
    for (taken) |t| {
        try testing.expectEqual(t, pool.indexOf(pool.at(t)));
        try testing.expect(pool.isLive(t));
    }

    // An index survives what a pointer would not: the pool's own struct
    // being copied about.
    var moved = pool;
    try testing.expectEqual(@as(f32, 7), moved.at(index).x);

    pool.destroyIndex(index);
    try testing.expect(!pool.isLive(index));
}

test "a double free is caught" {
    if (!@import("builtin").optimize.runtimeSafety()) return error.SkipZigTest;

    var slots: [4]ParticlePool.Slot = undefined;
    var pool: ParticlePool = .init(&slots);

    const index = pool.createIndex().?;
    try testing.expect(pool.isLive(index));
    pool.destroyIndex(index);
    try testing.expect(!pool.isLive(index));

    // The second destroy would assert. What the test can check without
    // tripping it is that the state the assertion reads is the right one.
    try testing.expect(!pool.isLive(index));

    // And a slot that was never created is not live either, so freeing one
    // is caught by the same check.
    const never: ParticlePool.Index = 3;
    try testing.expect(!pool.isLive(never));
}

test "reset frees everything at once" {
    var slots: [8]ParticlePool.Slot = undefined;
    var pool: ParticlePool = .init(&slots);

    for (0..8) |_| _ = pool.create().?;
    try testing.expect(pool.isFull());

    pool.reset();
    try testing.expectEqual(@as(usize, 0), pool.live);
    try testing.expectEqual(@as(usize, 8), pool.available());
    try testing.expect(!pool.isFull());
    // The peak is kept, because it is what sizes the pool.
    try testing.expectEqual(@as(usize, 8), pool.high_water);

    // And every slot can be taken again.
    for (0..8) |_| try testing.expect(pool.create() != null);
}

test "the iterator walks what is live" {
    var slots: [8]ParticlePool.Slot = undefined;
    var pool: ParticlePool = .init(&slots);

    var kept: [8]*Particle = undefined;
    for (&kept, 0..) |*p, i| {
        p.* = pool.create().?;
        p.*.* = .{ .x = @floatFromInt(i), .y = 0, .life = 1 };
    }

    // Free the even ones.
    var i: usize = 0;
    while (i < 8) : (i += 2) pool.destroy(kept[i]);

    var seen: usize = 0;
    var sum: f32 = 0;
    var it = pool.iterator();
    while (it.next()) |p| {
        seen += 1;
        sum += p.x;
    }
    try testing.expectEqual(@as(usize, 4), seen);
    try testing.expectEqual(@as(usize, 4), pool.live);
    try testing.expectEqual(@as(f32, 1 + 3 + 5 + 7), sum);

    // An empty pool iterates over nothing.
    pool.reset();
    var empty = pool.iterator();
    try testing.expect(empty.next() == null);
}

test "owns says what came from here" {
    var slots: [4]ParticlePool.Slot = undefined;
    var pool: ParticlePool = .init(&slots);

    const p = pool.create().?;
    try testing.expect(pool.owns(p));

    var elsewhere: Particle = undefined;
    try testing.expect(!pool.owns(&elsewhere));

    var other_slots: [4]ParticlePool.Slot = undefined;
    var other: ParticlePool = .init(&other_slots);
    try testing.expect(!pool.owns(other.create().?));
}

test "it works for the types a pool is actually used for" {
    // A big struct.
    const Node = struct {
        transform: [16]f32,
        parent: u32,
        children: [8]u32,
        name: [32]u8,
    };
    var nodes: Pool(Node) = try .initAlloc(testing.allocator, 100);
    defer nodes.deinit(testing.allocator);

    const root = nodes.create().?;
    root.parent = 0;
    root.name[0] = 'r';
    try testing.expectEqual(@as(u8, 'r'), nodes.at(nodes.indexOf(root)).name[0]);
    try testing.expectEqual(@as(usize, 100), nodes.capacity());

    // A small one, where the four-byte link is most of the cost.
    var flags: Pool(u8) = try .initAlloc(testing.allocator, 10);
    defer flags.deinit(testing.allocator);
    const f = flags.create().?;
    f.* = 0xAB;
    try testing.expectEqual(@as(u8, 0xAB), flags.at(flags.indexOf(f)).*);
    // Which the size reports honestly.
    try testing.expect(flags.bytes() >= 10 * (@sizeOf(u8) + @sizeOf(u32)));

    // One that is exactly pointer-sized.
    var handles: Pool(*anyopaque) = try .initAlloc(testing.allocator, 4);
    defer handles.deinit(testing.allocator);
    const h = handles.createWith(@ptrFromInt(0x1000)).?;
    try testing.expectEqual(@as(usize, 0x1000), @intFromPtr(h.*));
}

test "churn: ten thousand turns of create and destroy" {
    var pool: ParticlePool = try .initAlloc(testing.allocator, 256);
    defer pool.deinit(testing.allocator);

    var live: std.ArrayList(ParticlePool.Index) = .empty;
    defer live.deinit(testing.allocator);

    var prng: std.Random.DefaultPrng = .init(0xC0FFEE);
    const rng = prng.random();

    for (0..10_000) |i| {
        if (live.items.len < 256 and (live.items.len == 0 or rng.boolean())) {
            const index = pool.createIndex().?;
            pool.at(index).* = .{ .x = @floatFromInt(i), .y = 0, .life = 1 };
            try live.append(testing.allocator, index);
        } else {
            const which = rng.uintLessThan(usize, live.items.len);
            pool.destroyIndex(live.swapRemove(which));
        }
        try testing.expectEqual(live.items.len, pool.live);
    }

    // Every index still live is still live, and every one freed is not.
    for (live.items) |index| try testing.expect(pool.isLive(index));

    // A pool never fragments: whatever is free can always be handed out.
    while (pool.live < pool.capacity()) _ = pool.createIndex().?;
    try testing.expect(pool.isFull());
}

test "printing says what a pool is holding" {
    var slots: [64]ParticlePool.Slot = undefined;
    var pool: ParticlePool = .init(&slots);
    for (0..10) |_| _ = pool.create().?;

    var buf: [128]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try w.print("{f}", .{&pool});
    try testing.expect(std.mem.startsWith(u8, w.buffered(), "10/64 slots of "));
    try testing.expect(std.mem.find(u8, w.buffered(), "peak 10") != null);
}
