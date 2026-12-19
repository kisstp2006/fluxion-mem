// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const layout = @import("layout.zig");
const bridge = @import("c.zig");
const c = bridge.api;
const Self = @This();
buffer: []u8,
used: usize = 0,
high_water: usize = 0,
fn native(self: *const Self) c.fx_mem_arena {
    return .{ .buffer = self.buffer.ptr, .capacity = self.buffer.len, .used = self.used, .high_water = self.high_water };
}
fn sync(self: *Self, value: c.fx_mem_arena) void {
    self.used = value.used;
    self.high_water = value.high_water;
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
pub fn remaining(self: *const Self) usize {
    return self.buffer.len - self.used;
}
pub fn mark(self: *const Self) Mark {
    return @fromBackingInt(self.used);
}
pub fn restore(self: *Self, m: Mark) void {
    var n = self.native();
    c.fx_mem_arena_restore(&n, @backingInt(m));
    self.sync(n);
}
pub fn reset(self: *Self) void {
    self.restore(@fromBackingInt(0));
}
pub const Scope = struct {
    arena: *Self,
    at: Mark,
    pub fn end(self: Scope) void {
        self.arena.restore(self.at);
    }
};
pub fn scope(self: *Self) Scope {
    return .{ .arena = self, .at = self.mark() };
}
pub fn isLastAllocation(self: *const Self, memory: []const u8) bool {
    const n = self.native();
    return c.fx_mem_arena_is_last(&n, memory.ptr, memory.len) != 0;
}
pub fn allocator(self: *Self) Allocator {
    return .{ .ptr = self, .vtable = &Adapter.table };
}
const Adapter = struct {
    const table: Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };
    fn alloc(ctx: *anyopaque, len: usize, a: Alignment, ra: usize) ?[*]u8 {
        _ = ra;
        const self: *Self = @ptrCast(@alignCast(ctx));
        var n = self.native();
        const p = c.fx_mem_arena_alloc(&n, len, a.toByteUnits());
        self.sync(n);
        return @ptrCast(p);
    }
    fn resize(ctx: *anyopaque, m: []u8, a: Alignment, len: usize, ra: usize) bool {
        _ = a;
        _ = ra;
        const self: *Self = @ptrCast(@alignCast(ctx));
        var n = self.native();
        const ok = c.fx_mem_arena_resize(&n, m.ptr, m.len, len);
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
        bridge.check(c.fx_mem_arena_free(&n, m.ptr, m.len));
        self.sync(n);
    }
};
