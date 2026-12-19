// SPDX-License-Identifier: MIT OR Apache-2.0

//! Every allocator, timed allocating and freeing, from a fixed seed.
//!
//!   zig build bench                          timings, printed
//!   zig build bench -- --out mem.json        and written as fluxion-bench-v1
//!   zig build bench -- --only free-list      only the cases whose name has "free-list"
//!   zig build bench -- --rounds 15           more rounds (default 9, --quick 5)
//!
//! Each operation is a batch, as a frame does them: an arena filled and
//! reset, the two ends of a stack, a free list allocated and freed in order
//! and churned at random (with how fragmented it ends up), a pool of
//! particles, and the tracking wrapper against the allocator it wraps. The
//! sizes are drawn once, from a fixed seed, so every run asks for the same.

const std = @import("std");
const builtin = @import("builtin");
const mem = @import("fluxion_mem");

const Allocator = std.mem.Allocator;
const Io = std.Io;

const lib_name = "mem";

const batch = 4096;
const free_list_bytes = 4 * 1024 * 1024;
const churn_live = 2048;
const churn_steps = 1024;

const Particle = struct { position: [3]f32, velocity: [3]f32, age: f32, colour: u32 };

const Category = enum { meshes, textures, scratch };

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    // The child under every allocator: the same one each run, whatever the
    // build mode makes of `init.gpa`.
    const child = std.heap.smp_allocator;
    var bench = try Bench.fromArgs(init, lib_name);

    var prng = std.Random.DefaultPrng.init(0x5eed_3e30);
    const random = prng.random();

    // Small sizes, mostly 16 to 256 bytes with the odd larger one: what a
    // frame's temporary strings, lists and command records ask for.
    const sizes = try arena.alloc(u32, batch);
    var total_bytes: u64 = 0;
    for (sizes) |*size| {
        size.* = if (random.uintLessThan(u32, 16) == 0) random.intRangeAtMost(u32, 512, 4096) else random.intRangeAtMost(u32, 16, 256);
        total_bytes += size.*;
    }
    const shuffled = try arena.alloc(u32, batch);
    for (shuffled, 0..) |*slot, index| slot.* = @intCast(index);
    random.shuffle(u32, shuffled);
    const blocks = try arena.alloc([]u8, batch);

    // ------------------------------------------------------------- arena
    const ArenaRun = struct { arena: *mem.Arena, sizes: []const u32 };
    var frame_arena: mem.Arena = try .initAlloc(child, 8 * 1024 * 1024);
    defer frame_arena.deinit(child);
    try bench.run("arena-alloc-x4096-reset", .{ .items = batch, .bytes = total_bytes }, ArenaRun{ .arena = &frame_arena, .sizes = sizes }, struct {
        fn operation(input: ArenaRun) !void {
            const allocator = input.arena.allocator();
            for (input.sizes) |size| std.mem.doNotOptimizeAway((try allocator.alloc(u8, size)).ptr);
            input.arena.reset();
        }
    }.operation);
    // Sixteen-byte aligned records, as SIMD data wants.
    try bench.run("arena-alloc-aligned16-x4096-reset", .{ .items = batch, .bytes = total_bytes }, ArenaRun{ .arena = &frame_arena, .sizes = sizes }, struct {
        fn operation(input: ArenaRun) !void {
            const allocator = input.arena.allocator();
            for (input.sizes) |size| std.mem.doNotOptimizeAway((try allocator.alignedAlloc(u8, .@"16", size)).ptr);
            input.arena.reset();
        }
    }.operation);
    // Nested scopes: a function borrowing scratch space and giving it back.
    try bench.run("arena-scope-alloc-x4096", .{ .items = batch, .bytes = total_bytes }, ArenaRun{ .arena = &frame_arena, .sizes = sizes }, struct {
        fn operation(input: ArenaRun) !void {
            const allocator = input.arena.allocator();
            for (input.sizes) |size| {
                const scope = input.arena.scope();
                defer scope.end();
                std.mem.doNotOptimizeAway((try allocator.alloc(u8, size)).ptr);
            }
        }
    }.operation);

    // ------------------------------------------------------------- stack
    const StackRun = struct { stack: *mem.Stack, sizes: []const u32 };
    var double_stack: mem.Stack = try .initAlloc(child, 8 * 1024 * 1024);
    defer double_stack.deinit(child);
    try bench.run("stack-front-back-alloc-x4096-reset", .{ .items = batch, .bytes = total_bytes }, StackRun{ .stack = &double_stack, .sizes = sizes }, struct {
        fn operation(input: StackRun) !void {
            const front = input.stack.allocator(.front);
            const back = input.stack.allocator(.back);
            for (input.sizes, 0..) |size, index| {
                const allocator = if (index % 2 == 0) front else back;
                std.mem.doNotOptimizeAway((try allocator.alloc(u8, size)).ptr);
            }
            input.stack.resetAll();
        }
    }.operation);

    // ------------------------------------------------------------- free list
    const FreeListRun = struct { free_list: *mem.FreeList, sizes: []const u32, order: []const u32, blocks: [][]u8 };
    var free_list: mem.FreeList = try .initAlloc(child, free_list_bytes);
    defer free_list.deinit(child);
    const free_list_run: FreeListRun = .{ .free_list = &free_list, .sizes = sizes, .order = shuffled, .blocks = blocks };
    try bench.run("free-list-alloc-free-lifo-x4096", .{ .items = batch, .bytes = total_bytes }, free_list_run, struct {
        fn operation(input: FreeListRun) !void {
            const allocator = input.free_list.allocator();
            for (input.blocks, input.sizes) |*block, size| block.* = try allocator.alloc(u8, size);
            var index = input.blocks.len;
            while (index > 0) {
                index -= 1;
                allocator.free(input.blocks[index]);
            }
        }
    }.operation);
    try bench.run("free-list-alloc-free-shuffled-x4096", .{ .items = batch, .bytes = total_bytes }, free_list_run, struct {
        fn operation(input: FreeListRun) !void {
            const allocator = input.free_list.allocator();
            for (input.blocks, input.sizes) |*block, size| block.* = try allocator.alloc(u8, size);
            for (input.order) |index| allocator.free(input.blocks[index]);
        }
    }.operation);

    // Steady state: 2048 blocks live, one freed at random and another of a
    // random size taken, 1024 times per operation. The heap is churned to
    // that state first, from the seed, so the rounds measure the same heap.
    var churn: Churn = .{ .free_list = &free_list, .live = try arena.alloc([]u8, churn_live), .prng = .init(0x5eed_3e31) };
    {
        const allocator = free_list.allocator();
        for (churn.live) |*block| block.* = try allocator.alloc(u8, churnSize(churn.prng.random()));
        for (0..16) |_| try churnSteps(&churn);
    }
    try bench.run("free-list-churn-random-x1024", .{ .items = churn_steps }, &churn, churnSteps);
    try bench.annotateLast("free-list-churn-random-x1024", try fragmentation(arena, &free_list));

    // ------------------------------------------------------------- pool
    const ParticlePool = mem.Pool(Particle);
    const PoolRun = struct { pool: *ParticlePool, order: []const u32, live: []*Particle };
    var pool: ParticlePool = try .initAlloc(child, batch);
    defer pool.deinit(child);
    const pool_run: PoolRun = .{ .pool = &pool, .order = shuffled, .live = try arena.alloc(*Particle, batch) };
    try bench.run("pool-create-destroy-shuffled-x4096", .{ .items = batch }, pool_run, struct {
        fn operation(input: PoolRun) void {
            for (input.live, 0..) |*slot, index| slot.* = input.pool.createWith(.{
                .position = @splat(@floatFromInt(index)),
                .velocity = @splat(1),
                .age = 0,
                .colour = 0xffffffff,
            }).?;
            for (input.order) |index| input.pool.destroy(input.live[index]);
        }
    }.operation);
    // Walking the live particles of a half-full pool.
    for (pool_run.live, 0..) |*slot, index| slot.* = pool.createWith(.{ .position = @splat(@floatFromInt(index)), .velocity = @splat(1), .age = 0, .colour = 0 }).?;
    for (shuffled[0 .. batch / 2]) |index| pool.destroy(pool_run.live[index]);
    try bench.run("pool-iterate-half-full-x4096", .{ .items = batch / 2 }, &pool, struct {
        fn operation(particle_pool: *ParticlePool) void {
            var age: f32 = 0;
            var iterator = particle_pool.iterator();
            while (iterator.next()) |particle| age += particle.age + particle.position[0];
            std.mem.doNotOptimizeAway(age);
        }
    }.operation);

    // ------------------------------------------------------------- tracking
    // The wrapper's cost is the difference between these two.
    try bench.run("smp-allocator-alloc-free-x4096", .{ .items = batch, .bytes = total_bytes }, HeapRun{ .allocator = child, .sizes = sizes, .blocks = blocks }, heapAllocFree);
    var tracking: mem.Tracking(Category) = .init(child);
    try bench.run("tracking-smp-alloc-free-x4096", .{ .items = batch, .bytes = total_bytes }, HeapRun{ .allocator = tracking.allocator(.scratch), .sizes = sizes, .blocks = blocks }, heapAllocFree);
    if (tracking.leaked()) return error.TrackingLeaked;

    try bench.finish();
}

const HeapRun = struct { allocator: Allocator, sizes: []const u32, blocks: [][]u8 };

fn heapAllocFree(input: HeapRun) !void {
    for (input.blocks, input.sizes) |*block, size| block.* = try input.allocator.alloc(u8, size);
    for (input.blocks) |block| input.allocator.free(block);
}

const Churn = struct { free_list: *mem.FreeList, live: [][]u8, prng: std.Random.DefaultPrng };

fn churnSize(random: std.Random) usize {
    return if (random.uintLessThan(u32, 8) == 0) random.intRangeAtMost(usize, 256, 2048) else random.intRangeAtMost(usize, 16, 192);
}

fn churnSteps(churn: *Churn) !void {
    const allocator = churn.free_list.allocator();
    const random = churn.prng.random();
    for (0..churn_steps) |_| {
        const victim = random.uintLessThan(usize, churn.live.len);
        allocator.free(churn.live[victim]);
        churn.live[victim] = try allocator.alloc(u8, churnSize(random));
    }
}

/// How broken up the free space is: 0 when it is one block, near 1 when it
/// is dust.
fn fragmentation(arena: Allocator, free_list: *const mem.FreeList) ![]const Extra {
    const free_bytes: f64 = @floatFromInt(free_list.freeBytes());
    const largest: f64 = @floatFromInt(free_list.largestFree());
    const extras = try arena.alloc(Extra, 4);
    extras[0] = .{ .key = "fragmentation", .value = if (free_bytes > 0) 1 - largest / free_bytes else 0 };
    extras[1] = .{ .key = "free_bytes", .value = free_bytes };
    extras[2] = .{ .key = "largest_free_bytes", .value = largest };
    extras[3] = .{ .key = "free_blocks", .value = @floatFromInt(free_list.blockCount()) };
    return extras;
}

// -------------------------------------------------------------------------
// The timing harness: the same in every Fluxion library's bench.
// -------------------------------------------------------------------------

/// How much one operation does, for the throughput figures.
const Work = struct {
    /// Bytes read or written per operation; gives GB/s when non-zero.
    bytes: u64 = 0,
    /// Things done per operation (keys hashed, vectors transformed); gives
    /// ns per item and items a second when more than one.
    items: u64 = 1,
    /// Further figures of the case's own, written into `extra` as they are.
    extra: []const Extra = &.{},
};

const Extra = struct { key: []const u8, value: f64 };

const Result = struct {
    case: []const u8,
    ns_median: f64,
    ns_p95: f64,
    iters: u64,
    work: Work,
};

const Bench = struct {
    lib: []const u8,
    gpa: Allocator,
    arena: Allocator,
    io: Io,
    rounds: usize,
    only: ?[]const u8,
    out_path: ?[]const u8,
    stdout: Io.File.Writer,
    stdout_buffer: [4096]u8,
    results: std.ArrayList(Result),

    const max_rounds = 64;
    const round_target_ns: u64 = 30 * std.time.ns_per_ms;

    fn fromArgs(init: std.process.Init, lib: []const u8) !*Bench {
        const arena = init.arena.allocator();
        const args = try init.minimal.args.toSlice(arena);
        const bench = try arena.create(Bench);
        bench.* = .{
            .lib = lib,
            .gpa = init.gpa,
            .arena = arena,
            .io = init.io,
            .rounds = 9,
            .only = null,
            .out_path = null,
            .stdout = undefined,
            .stdout_buffer = undefined,
            .results = .empty,
        };
        bench.stdout = .init(.stdout(), init.io, &bench.stdout_buffer);
        var index: usize = 1;
        while (index < args.len) : (index += 1) {
            const argument = args[index];
            const value = if (index + 1 < args.len) args[index + 1] else "";
            if (std.mem.eql(u8, argument, "--out")) {
                bench.out_path = value;
                index += 1;
            } else if (std.mem.eql(u8, argument, "--only")) {
                bench.only = value;
                index += 1;
            } else if (std.mem.eql(u8, argument, "--rounds")) {
                bench.rounds = std.math.clamp(try std.fmt.parseInt(usize, value, 10), 1, max_rounds);
                index += 1;
            } else if (std.mem.eql(u8, argument, "--quick")) {
                bench.rounds = 5;
            } else {
                std.debug.print("unknown argument: {s}\n", .{argument});
                return error.BadArgument;
            }
        }
        try bench.writer().print("{s:<44}{s:>12}{s:>12}{s:>9}{s:>12}\n", .{ "case", "median", "p95", "spread", "throughput" });
        return bench;
    }

    fn writer(bench: *Bench) *Io.Writer {
        return &bench.stdout.interface;
    }

    fn nanosSince(bench: *Bench, start: Io.Timestamp) u64 {
        const elapsed = start.durationTo(Io.Timestamp.now(bench.io, .awake));
        return @intCast(@max(elapsed.nanoseconds, 0));
    }

    /// Times `operation(context)`: each round repeats it until the round
    /// takes at least 30 ms, and the result is the time of one operation.
    fn run(bench: *Bench, name: []const u8, work: Work, context: anytype, comptime operation: anytype) !void {
        if (bench.only) |filter| if (std.mem.indexOf(u8, name, filter) == null) return;

        // Warm up, then double the repetitions until a batch is long enough
        // to time, and scale that up to a round.
        var repetitions: u64 = 1;
        while (true) {
            const start = Io.Timestamp.now(bench.io, .awake);
            for (0..repetitions) |_| try call(operation, context);
            const elapsed = bench.nanosSince(start);
            if (elapsed >= round_target_ns / 16) {
                repetitions = @max(1, (repetitions * round_target_ns + elapsed - 1) / elapsed);
                break;
            }
            repetitions *= 2;
        }

        var samples: [max_rounds]f64 = undefined;
        for (samples[0..bench.rounds]) |*sample| {
            const start = Io.Timestamp.now(bench.io, .awake);
            for (0..repetitions) |_| try call(operation, context);
            sample.* = @as(f64, @floatFromInt(bench.nanosSince(start))) / @as(f64, @floatFromInt(repetitions));
        }
        const sorted = samples[0..bench.rounds];
        std.mem.sort(f64, sorted, {}, std.sort.asc(f64));
        const p95_index = @min(sorted.len - 1, (sorted.len * 95 + 99) / 100 - 1);
        // A floor of a picosecond keeps the rates finite.
        const result: Result = .{
            .case = name,
            .ns_median = @max(sorted[sorted.len / 2], 1e-3),
            .ns_p95 = @max(sorted[p95_index], 1e-3),
            .iters = repetitions * bench.rounds,
            .work = work,
        };
        try bench.results.append(bench.arena, result);
        try bench.print(result);
    }

    /// Adds figures measured after the fact (how fragmented a heap ended up)
    /// to the case just run; nothing when `--only` skipped it.
    fn annotateLast(bench: *Bench, name: []const u8, extra: []const Extra) !void {
        if (bench.results.items.len == 0) return;
        const last = &bench.results.items[bench.results.items.len - 1];
        if (!std.mem.eql(u8, last.case, name)) return;
        const joined = try bench.arena.alloc(Extra, last.work.extra.len + extra.len);
        @memcpy(joined[0..last.work.extra.len], last.work.extra);
        @memcpy(joined[last.work.extra.len..], extra);
        last.work.extra = joined;
        for (extra) |figure| try bench.writer().print("{s:<44}{s} = {d:.4}\n", .{ "", figure.key, figure.value });
        try bench.writer().flush();
    }

    fn call(comptime operation: anytype, context: anytype) !void {
        const ReturnType = @typeInfo(@TypeOf(operation)).@"fn".return_type.?;
        if (@typeInfo(ReturnType) == .error_union) {
            try operation(context);
        } else {
            operation(context);
        }
    }

    fn print(bench: *Bench, result: Result) !void {
        const out = bench.writer();
        try out.print("{s:<44}{d:>9.3} us{d:>9.3} us{d:>8.1}%", .{
            result.case, result.ns_median / 1e3, result.ns_p95 / 1e3, spreadPercent(result),
        });
        if (result.work.bytes > 0) {
            try out.print("{d:>8.2} GB/s", .{gigabytesPerSecond(result)});
        } else if (result.work.items > 1) {
            try out.print("{d:>8.2} ns/item", .{result.ns_median / @as(f64, @floatFromInt(result.work.items))});
        } else {
            try out.print("{d:>8.2} Mop/s", .{1e3 / result.ns_median});
        }
        try out.writeAll("\n");
        try out.flush();
    }

    fn spreadPercent(result: Result) f64 {
        return if (result.ns_median > 0) 100 * (result.ns_p95 - result.ns_median) / result.ns_median else 0;
    }

    fn gigabytesPerSecond(result: Result) f64 {
        return @as(f64, @floatFromInt(result.work.bytes)) / result.ns_median;
    }

    fn finish(bench: *Bench) !void {
        defer bench.writer().flush() catch {};
        const path = bench.out_path orelse return;
        var json: Io.Writer.Allocating = .init(bench.gpa);
        defer json.deinit();
        const w = &json.writer;
        try w.print("{{\"schema\": \"fluxion-bench-v1\", \"lib\": \"{s}\", \"machine\": {{\"cpu\": \"{s}\", \"arch\": \"{s}\", \"os\": \"{s}\"}}, \"optimize\": \"{s}\", \"rounds\": {d},\n \"results\": [\n", .{
            bench.lib, builtin.cpu.model.name, @tagName(builtin.cpu.arch), @tagName(builtin.os.tag), @tagName(builtin.mode), bench.rounds,
        });
        for (bench.results.items, 0..) |result, index| {
            const items: f64 = @floatFromInt(result.work.items);
            try w.print("  {{\"lib\": \"{s}\", \"case\": \"{s}\", \"better\": \"lower\", \"ns_median\": {d}, \"ns_p95\": {d}, \"bytes\": {d}, \"iters\": {d}, \"extra\": {{\"spread_pct\": {d:.2}, \"ns_per_op\": {d:.3}, \"ops_per_s\": {d:.1}", .{
                bench.lib,                                         result.case,
                @as(u64, @intFromFloat(@round(result.ns_median))), @as(u64, @intFromFloat(@round(result.ns_p95))),
                result.work.bytes,                                 result.iters,
                spreadPercent(result),                             result.ns_median,
                1e9 / result.ns_median,
            });
            if (result.work.bytes > 0) try w.print(", \"gb_per_s\": {d:.3}", .{gigabytesPerSecond(result)});
            if (result.work.items > 1) try w.print(", \"items\": {d}, \"ns_per_item\": {d:.3}, \"items_per_s\": {d:.1}", .{
                result.work.items, result.ns_median / items, 1e9 * items / result.ns_median,
            });
            for (result.work.extra) |extra| try w.print(", \"{s}\": {d:.4}", .{ extra.key, extra.value });
            try w.print("}}}}{s}\n", .{if (index + 1 < bench.results.items.len) "," else ""});
        }
        try w.writeAll(" ]}\n");
        try Io.Dir.cwd().writeFile(bench.io, .{ .sub_path = path, .data = json.written() });
        try bench.writer().print("wrote {s}\n", .{path});
    }
};
