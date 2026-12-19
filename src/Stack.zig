// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const layout = @import("layout.zig");
const bridge = @import("c.zig");
const c = bridge.api;
const Self = @This();
buffer: []u8,
front_used: usize = 0,
back_used: usize = 0,
front_high_water: usize = 0,
back_high_water: usize = 0,
pub const Side = enum { front, back };
fn native(self: *const Self) c.fx_mem_stack {
    return .{ .buffer = self.buffer.ptr, .capacity = self.buffer.len, .front_used = self.front_used, .back_used = self.back_used, .front_high_water = self.front_high_water, .back_high_water = self.back_high_water };
}
fn sync(self: *Self, value: c.fx_mem_stack) void {
    self.front_used = value.front_used;
    self.back_used = value.back_used;
    self.front_high_water = value.front_high_water;
    self.back_high_water = value.back_high_water;
}
pub fn init(buffer: []u8) Self {
    return .{ .buffer = buffer };
}
pub fn initAlloc(child: Allocator, n: usize) Allocator.Error!Self {
    return init(try child.alloc(u8, n));
}
pub fn deinit(self: *Self, child: Allocator) void {
    child.free(self.buffer);
    self.* = undefined;
}
pub fn capacity(self: *const Self) usize {
    return self.buffer.len;
}
pub fn owns(self: *const Self, memory: []const u8) bool {
    return layout.ownsSlice(self.buffer, memory);
}
pub const Mark = enum(usize) { _ };
pub fn usedBy(self: *const Self, side: Side) usize {
    return if (side == .front) self.front_used else self.back_used;
}
pub fn highWater(self: *const Self, side: Side) usize {
    return if (side == .front) self.front_high_water else self.back_high_water;
}
pub fn remaining(self: *const Self) usize {
    return self.buffer.len - self.front_used - self.back_used;
}
pub fn sideOf(self: *const Self, memory: []const u8) ?Side {
    const n = self.native();
    const side = c.fx_mem_stack_side_of(&n, memory.ptr, memory.len);
    return if (side < 0) null else @fromBackingInt(@intCast(side));
}
pub fn mark(self: *const Self, side: Side) Mark {
    return @fromBackingInt(self.usedBy(side));
}
pub fn restore(self: *Self, side: Side, m: Mark) void {
    var n = self.native();
    c.fx_mem_stack_restore(&n, @backingInt(side), @backingInt(m));
    self.sync(n);
}
pub fn reset(self: *Self, side: Side) void {
    self.restore(side, @fromBackingInt(0));
}
pub fn resetAll(self: *Self) void {
    self.reset(.front);
    self.reset(.back);
}
pub const Scope = struct {
    stack: *Self,
    side: Side,
    at: Mark,
    pub fn end(self: Scope) void {
        self.stack.restore(self.side, self.at);
    }
};
pub fn scope(self: *Self, side: Side) Scope {
    return .{ .stack = self, .side = side, .at = self.mark(side) };
}
pub fn allocator(self: *Self, comptime side: Side) Allocator {
    return .{ .ptr = self, .vtable = &Adapter(side).table };
}
fn Adapter(comptime side: Side) type {
    return struct {
        const table: Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };
        fn alloc(ctx: *anyopaque, len: usize, a: Alignment, ra: usize) ?[*]u8 {
            _ = ra;
            const self: *Self = @ptrCast(@alignCast(ctx));
            var n = self.native();
            const p = c.fx_mem_stack_alloc(&n, @backingInt(side), len, a.toByteUnits());
            self.sync(n);
            return @ptrCast(p);
        }
        fn resize(ctx: *anyopaque, m: []u8, a: Alignment, len: usize, ra: usize) bool {
            _ = a;
            _ = ra;
            const self: *Self = @ptrCast(@alignCast(ctx));
            var n = self.native();
            const ok = c.fx_mem_stack_resize(&n, @backingInt(side), m.ptr, m.len, len);
            self.sync(n);
            return ok != 0;
        }
        fn remap(ctx: *anyopaque, m: []u8, a: Alignment, n: usize, ra: usize) ?[*]u8 {
            return if (resize(ctx, m, a, n, ra)) m.ptr else null;
        }
        fn free(ctx: *anyopaque, m: []u8, a: Alignment, ra: usize) void {
            _ = a;
            _ = ra;
            const self: *Self = @ptrCast(@alignCast(ctx));
            var n = self.native();
            bridge.check(c.fx_mem_stack_free(&n, @backingInt(side), m.ptr, m.len));
            self.sync(n);
        }
    };
}
