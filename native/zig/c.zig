// SPDX-License-Identifier: BSL-1.0
const std = @import("std");
pub const api = @cImport({
    @cInclude("fluxion_mem.h");
    @cInclude("fluxion_mem_layout.h");
});
pub fn check(ok: c_int) void {
    if (ok == 0) @panic("fluxion-mem: invalid native operation");
}
pub fn child(parent_allocator: *const std.mem.Allocator) api.fxmem_allocator {
    return .{ .context = @constCast(parent_allocator), .tag = 0, .alloc = allocate, .resize = resize, .remap = remap, .free = free };
}
fn owner(ctx: ?*anyopaque) *const std.mem.Allocator {
    return @ptrCast(@alignCast(ctx.?));
}
fn allocate(ctx: ?*anyopaque, tag: usize, n: usize, a: usize, ra: usize) callconv(.c) ?*anyopaque {
    _ = tag;
    return @ptrCast(owner(ctx).rawAlloc(n, .fromByteUnits(a), ra));
}
fn resize(ctx: ?*anyopaque, tag: usize, p: ?*anyopaque, old: usize, a: usize, n: usize, ra: usize) callconv(.c) c_int {
    _ = tag;
    return @intFromBool(owner(ctx).rawResize(@as([*]u8, @ptrCast(p.?))[0..old], .fromByteUnits(a), n, ra));
}
fn remap(ctx: ?*anyopaque, tag: usize, p: ?*anyopaque, old: usize, a: usize, n: usize, ra: usize) callconv(.c) ?*anyopaque {
    _ = tag;
    return @ptrCast(owner(ctx).rawRemap(@as([*]u8, @ptrCast(p.?))[0..old], .fromByteUnits(a), n, ra));
}
fn free(ctx: ?*anyopaque, tag: usize, p: ?*anyopaque, n: usize, a: usize, ra: usize) callconv(.c) void {
    _ = tag;
    owner(ctx).rawFree(@as([*]u8, @ptrCast(p.?))[0..n], .fromByteUnits(a), ra);
}
