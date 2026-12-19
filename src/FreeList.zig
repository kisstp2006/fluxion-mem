// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const layout = @import("layout.zig");
const bridge = @import("c.zig");
const c = bridge.api;
const Self = @This();
const Node = c.fx_mem_node;
const granularity = @alignOf(Node);
pub const min_block = @sizeOf(Node);
const gran_align: Alignment = .fromByteUnits(granularity);
buffer: []align(granularity) u8,
first: ?*Node,
used: usize = 0,
high_water: usize = 0,
/// The free block the last call touched, where the next one starts looking
/// (the C's `finger`): it changes how soon a block is found, never which.
finger: ?*Node = null,
fn native(self: *const Self) c.fx_mem_free_list {
    return .{ .buffer = self.buffer.ptr, .capacity = self.buffer.len, .first = self.first, .used = self.used, .high_water = self.high_water };
}
fn sync(self: *Self, value: c.fx_mem_free_list) void {
    self.first = value.first;
    self.used = value.used;
    self.high_water = value.high_water;
}
pub fn init(buffer: []u8) Self {
    var state: c.fx_mem_free_list = undefined;
    c.fx_mem_free_list_init(&state, buffer.ptr, buffer.len);
    return .{ .buffer = @as([*]align(granularity) u8, @ptrCast(@alignCast(state.buffer)))[0..state.capacity], .first = state.first };
}
pub fn initAlloc(child: Allocator, n: usize) Allocator.Error!Self {
    const buffer = try child.alignedAlloc(u8, gran_align, n);
    var state: c.fx_mem_free_list = undefined;
    c.fx_mem_free_list_init_aligned(&state, buffer.ptr, buffer.len);
    return .{ .buffer = buffer, .first = state.first };
}
pub fn deinit(self: *Self, child: Allocator) void {
    child.free(self.buffer);
    self.* = undefined;
}
pub fn capacity(self: *const Self) usize {
    const n = self.native();
    return c.fx_mem_free_list_capacity(&n);
}
pub fn owns(self: *const Self, memory: []const u8) bool {
    return layout.ownsSlice(self.buffer, memory);
}
pub fn freeBytes(self: *const Self) usize {
    const n = self.native();
    return c.fx_mem_free_list_free_bytes(&n);
}
pub fn largestFree(self: *const Self) usize {
    const n = self.native();
    return c.fx_mem_free_list_largest(&n);
}
pub fn blockCount(self: *const Self) usize {
    const n = self.native();
    return c.fx_mem_free_list_blocks(&n);
}
pub fn verify(self: *const Self) bool {
    const n = self.native();
    return c.fx_mem_free_list_verify(&n) != 0;
}
pub fn reset(self: *Self) void {
    var n = self.native();
    c.fx_mem_free_list_reset(&n);
    self.sync(n);
    self.finger = null;
}
pub fn format(self: *const Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try w.print("{f} of {f} used, {d} free blocks, largest {f}", .{
        layout.size(self.used),
        layout.size(self.capacity()),
        self.blockCount(),
        layout.size(self.largestFree()),
    });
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
        const p = c.fx_mem_free_list_alloc_near(&n, len, a.toByteUnits(), @ptrCast(&self.finger));
        self.sync(n);
        return @ptrCast(p);
    }
    fn resize(ctx: *anyopaque, m: []u8, a: Alignment, len: usize, ra: usize) bool {
        _ = a;
        _ = ra;
        const self: *Self = @ptrCast(@alignCast(ctx));
        var n = self.native();
        const ok = c.fx_mem_free_list_resize_near(&n, m.ptr, m.len, len, @ptrCast(&self.finger));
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
        bridge.check(c.fx_mem_free_list_free_near(&n, m.ptr, m.len, @ptrCast(&self.finger)));
        self.sync(n);
    }
};
