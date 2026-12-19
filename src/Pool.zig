// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const layout = @import("layout.zig");
const bridge = @import("c.zig");
const c = bridge.api;
pub fn Pool(comptime T: type) type {
    if (@sizeOf(T) == 0) @compileError("fluxion-mem: zero-sized pool element");
    return struct {
        const Self = @This();
        pub const Index = u32;
        pub const none = std.math.maxInt(Index);
        pub const max_capacity: usize = none - 1;
        pub const Slot = struct { value: T, link: Index };
        slots: []Slot,
        first_free: Index,
        live: usize = 0,
        high_water: usize = 0,
        fn native(self: *const Self) c.fx_mem_pool {
            return .{ .slots = @ptrCast(self.slots.ptr), .capacity = self.slots.len, .stride = @sizeOf(Slot), .value_size = @sizeOf(T), .value_offset = @offsetOf(Slot, "value"), .link_offset = @offsetOf(Slot, "link"), .first_free = self.first_free, .live = self.live, .high_water = self.high_water };
        }
        fn sync(self: *Self, n: c.fx_mem_pool) void {
            self.first_free = n.first_free;
            self.live = n.live;
            self.high_water = n.high_water;
        }
        pub fn init(slots: []Slot) Self {
            var n: c.fx_mem_pool = undefined;
            bridge.check(c.fx_mem_pool_init(&n, slots.ptr, slots.len, @sizeOf(Slot), @sizeOf(T), @offsetOf(Slot, "value"), @offsetOf(Slot, "link")));
            return .{ .slots = slots, .first_free = n.first_free };
        }
        pub fn initAlloc(child: Allocator, count: usize) Allocator.Error!Self {
            if (count > max_capacity) return error.OutOfMemory;
            return init(try child.alloc(Slot, count));
        }
        pub fn deinit(self: *Self, child: Allocator) void {
            child.free(self.slots);
            self.* = undefined;
        }
        pub fn reset(self: *Self) void {
            var n = self.native();
            c.fx_mem_pool_reset(&n);
            self.sync(n);
        }
        pub fn createIndex(self: *Self) ?Index {
            var n = self.native();
            const i = c.fx_mem_pool_create(&n);
            self.sync(n);
            return if (i == none) null else i;
        }
        pub fn create(self: *Self) ?*T {
            const i = self.createIndex() orelse return null;
            return self.at(i);
        }
        pub fn createWith(self: *Self, value: T) ?*T {
            const p = self.create() orelse return null;
            p.* = value;
            return p;
        }
        pub fn destroyIndex(self: *Self, i: Index) void {
            var n = self.native();
            bridge.check(c.fx_mem_pool_destroy(&n, i));
            self.sync(n);
        }
        pub fn destroy(self: *Self, p: *T) void {
            self.destroyIndex(self.indexOf(p));
        }
        pub fn at(self: *Self, i: Index) *T {
            const n = self.native();
            return @ptrCast(@alignCast(c.fx_mem_pool_at(&n, i) orelse @panic("fluxion-mem: pool index out of bounds")));
        }
        pub fn atConst(self: *const Self, i: Index) *const T {
            const n = self.native();
            return @ptrCast(@alignCast(c.fx_mem_pool_at(&n, i) orelse @panic("fluxion-mem: pool index out of bounds")));
        }
        pub fn indexOf(self: *const Self, p: *const T) Index {
            const n = self.native();
            const i = c.fx_mem_pool_index_of(&n, p);
            if (i == none) @panic("fluxion-mem: foreign pool pointer");
            return i;
        }
        pub fn isLive(self: *const Self, i: Index) bool {
            const n = self.native();
            return c.fx_mem_pool_is_live(&n, i) != 0;
        }
        pub fn owns(self: *const Self, p: *const T) bool {
            return layout.owns(std.mem.sliceAsBytes(self.slots), @ptrCast(p));
        }
        pub fn capacity(self: *const Self) usize {
            return self.slots.len;
        }
        pub fn available(self: *const Self) usize {
            return self.slots.len - self.live;
        }
        pub fn isEmpty(self: *const Self) bool {
            return self.live == 0;
        }
        pub fn isFull(self: *const Self) bool {
            return self.first_free == none;
        }
        pub fn bytes(self: *const Self) usize {
            return self.slots.len * @sizeOf(Slot);
        }
        pub const Iterator = struct {
            pool: *Self,
            index: Index = 0,
            pub fn next(self: *Iterator) ?*T {
                const n = self.pool.native();
                const i = c.fx_mem_pool_next(&n, &self.index);
                return if (i == none) null else self.pool.at(i);
            }
        };
        pub fn iterator(self: *Self) Iterator {
            return .{ .pool = self };
        }
        pub fn format(self: *const Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.print("{d}/{d} slots of {s}, peak {d}, {f}", .{ self.live, self.slots.len, @typeName(T), self.high_water, layout.size(self.bytes()) });
        }
    };
}
