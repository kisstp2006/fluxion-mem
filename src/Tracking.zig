// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const fx_meta = @import("fx_meta.zig");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const layout = @import("layout.zig");
const bridge = @import("c.zig");
const c = bridge.api;
pub const Counters = extern struct {
    /// Bytes handed out and not yet given back. What leaked, at shutdown.
    live_bytes: usize = 0,
    /// Allocations outstanding.
    live_count: usize = 0,
    /// The most `live_bytes` has ever been - what to size a budget by.
    peak_bytes: usize = 0,
    /// Everything ever asked for, including what has been freed. A large
    /// total against a small peak is churn, which an arena would fix.
    total_bytes: usize = 0,
    total_count: usize = 0,
    /// Requests that failed - because the child allocator had nothing left,
    /// or because this category is over its limit.
    refused_count: usize = 0,
    /// The budget. Zero means none.
    limit: usize = 0,

    pub fn isEmpty(self: Counters) bool {
        return self.live_count == 0 and self.live_bytes == 0;
    }
};

pub fn Tracking(comptime Tag: type) type {
    const info = switch (@typeInfo(Tag)) {
        .@"enum" => |e| e,
        else => @compileError("fluxion-mem: tracking categories must be an enum"),
    };
    return struct {
        const Self = @This();
        pub const count = fx_meta.enumFields(info).len;
        pub const tags: []const Tag = std.enums.values(Tag);
        child: Allocator,
        counters: [count]Counters = @splat(.{}),
        fn slotOf(tag: Tag) usize {
            inline for (fx_meta.enumFields(info), 0..) |f, i| {
                if (f.value == @backingInt(tag)) return i;
            }
            unreachable;
        }
        fn native(self: *const Self) c.fx_mem_tracking {
            return .{ .child = bridge.child(&self.child), .counters = @ptrCast(@constCast(&self.counters)), .count = count };
        }
        pub fn init(child: Allocator) Self {
            return .{ .child = child };
        }
        pub fn allocator(self: *Self, comptime tag: Tag) Allocator {
            return .{ .ptr = self, .vtable = &Adapter(slotOf(tag)).table };
        }
        pub fn setLimit(self: *Self, tag: Tag, n: usize) void {
            var state = self.native();
            bridge.check(c.fx_mem_tracking_set_limit(&state, slotOf(tag), n));
        }
        pub fn limitOf(self: *const Self, tag: Tag) usize {
            return self.counters[slotOf(tag)].limit;
        }
        pub fn stats(self: *const Self, tag: Tag) Counters {
            return self.counters[slotOf(tag)];
        }
        pub fn totals(self: *const Self) Counters {
            const n = self.native();
            var result: Counters = undefined;
            c.fx_mem_tracking_totals(@ptrCast(&result), &n);
            return result;
        }
        pub fn leakCount(self: *const Self) usize {
            const n = self.native();
            return c.fx_mem_tracking_leak_count(&n);
        }
        pub fn leaked(self: *const Self) bool {
            return self.leakCount() != 0;
        }
        pub fn resetCounters(self: *Self) void {
            var n = self.native();
            bridge.check(c.fx_mem_tracking_reset(&n));
        }
        const name_width: usize = blk: {
            var widest: usize = "category".len;
            for (fx_meta.enumFields(info)) |field| widest = @max(widest, field.name.len);
            break :blk widest + 2;
        };

        fn writeLeft(w: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
            try w.writeAll(text);
            var i = text.len;
            while (i < name_width) : (i += 1) try w.writeByte(' ');
        }

        fn writeRight(w: *std.Io.Writer, text: []const u8, width: usize) std.Io.Writer.Error!void {
            var i = text.len;
            while (i < width) : (i += 1) try w.writeByte(' ');
            try w.writeAll(text);
        }

        fn writeSize(w: *std.Io.Writer, bytes: usize, width: usize) std.Io.Writer.Error!void {
            var scratch: [32]u8 = undefined;
            var into = std.Io.Writer.fixed(&scratch);
            into.print("{f}", .{layout.size(bytes)}) catch {};
            try writeRight(w, into.buffered(), width);
        }

        /// Where the memory went, as a table.
        ///
        /// Print it at shutdown and any category with something still in it
        /// is a leak with a name on it. Print it after a level load and it is
        /// a budget review.
        pub fn report(self: *const Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try writeLeft(w, "category");
            try writeRight(w, "live", 11);
            try writeRight(w, "peak", 12);
            try writeRight(w, "total", 12);
            try writeRight(w, "blocks", 9);
            try writeRight(w, "limit", 11);
            try w.writeByte('\n');

            inline for (fx_meta.enumFields(info), 0..) |field, i| {
                const category_stats = self.counters[i];
                try writeLeft(w, field.name);
                try writeSize(w, category_stats.live_bytes, 11);
                try writeSize(w, category_stats.peak_bytes, 12);
                try writeSize(w, category_stats.total_bytes, 12);

                var digits: [24]u8 = undefined;
                try writeRight(w, std.mem.print(&digits, "{d}", .{category_stats.live_count}) catch "?", 9);

                if (category_stats.limit == 0) {
                    try writeRight(w, "-", 11);
                } else {
                    try writeSize(w, category_stats.limit, 11);
                }
                if (category_stats.refused_count != 0) {
                    try w.print("   {d} refused", .{category_stats.refused_count});
                }
                try w.writeByte('\n');
            }

            const all = self.totals();
            try writeLeft(w, "total");
            try writeSize(w, all.live_bytes, 11);
            try writeRight(w, "", 12);
            try writeSize(w, all.total_bytes, 12);
            var digits: [24]u8 = undefined;
            try writeRight(w, std.mem.print(&digits, "{d}", .{all.live_count}) catch "?", 9);
            try w.writeByte('\n');

            if (all.live_count != 0) {
                try w.print("\n{d} of {d} categories still hold something.\n", .{
                    self.leakCount(),
                    count,
                });
            }
        }

        /// The report, straight to standard error - for a `defer` at the end
        /// of `main`.
        pub fn reportToStdErr(self: *const Self) void {
            var buffer: [4096]u8 = undefined;
            var w = std.Io.Writer.fixed(&buffer);
            self.report(&w) catch {};
            std.debug.print("{s}", .{w.buffered()});
        }

        // -----------------------------------------------------------------
        // The allocators
        // -----------------------------------------------------------------

        // The C's fx_mem_tracking_alloc/resize/remap/free, step for step, on
        // the same counters: here, so that a call is one indirect call to the
        // child rather than three (through the C and back out of it).
        fn budget(counters: *const Counters, extra: usize) bool {
            return extra <= std.math.maxInt(usize) - counters.live_bytes and
                (counters.limit == 0 or (counters.live_bytes <= counters.limit and extra <= counters.limit - counters.live_bytes));
        }
        fn account(counters: *Counters, old: usize, n: usize) void {
            if (n >= old) {
                const extra = n - old;
                counters.live_bytes += extra;
                counters.total_bytes +%= extra;
                counters.peak_bytes = @max(counters.peak_bytes, counters.live_bytes);
            } else counters.live_bytes -= old - n;
        }
        fn Adapter(comptime tag: usize) type {
            return struct {
                const table: Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };
                fn alloc(ctx: *anyopaque, n: usize, a: Alignment, ra: usize) ?[*]u8 {
                    const self: *Self = @ptrCast(@alignCast(ctx));
                    const counters = &self.counters[tag];
                    if (!budget(counters, n)) {
                        counters.refused_count +%= 1;
                        return null;
                    }
                    const p = self.child.rawAlloc(n, a, ra) orelse {
                        counters.refused_count +%= 1;
                        return null;
                    };
                    account(counters, 0, n);
                    counters.live_count +%= 1;
                    counters.total_count +%= 1;
                    return p;
                }
                fn resize(ctx: *anyopaque, m: []u8, a: Alignment, n: usize, ra: usize) bool {
                    const self: *Self = @ptrCast(@alignCast(ctx));
                    const counters = &self.counters[tag];
                    if (counters.live_count == 0 or counters.live_bytes < m.len) return false;
                    if (n > m.len and !budget(counters, n - m.len)) {
                        counters.refused_count +%= 1;
                        return false;
                    }
                    if (!self.child.rawResize(m, a, n, ra)) return false;
                    account(counters, m.len, n);
                    return true;
                }
                fn remap(ctx: *anyopaque, m: []u8, a: Alignment, n: usize, ra: usize) ?[*]u8 {
                    const self: *Self = @ptrCast(@alignCast(ctx));
                    const counters = &self.counters[tag];
                    if (counters.live_count == 0 or counters.live_bytes < m.len) return null;
                    if (n > m.len and !budget(counters, n - m.len)) {
                        counters.refused_count +%= 1;
                        return null;
                    }
                    const p = self.child.rawRemap(m, a, n, ra) orelse return null;
                    account(counters, m.len, n);
                    return p;
                }
                fn free(ctx: *anyopaque, m: []u8, a: Alignment, ra: usize) void {
                    const self: *Self = @ptrCast(@alignCast(ctx));
                    const counters = &self.counters[tag];
                    bridge.check(@intFromBool(counters.live_count != 0 and m.len <= counters.live_bytes));
                    counters.live_count -= 1;
                    counters.live_bytes -= m.len;
                    self.child.rawFree(m, a, ra);
                }
            };
        }
    };
}
