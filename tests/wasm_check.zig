// SPDX-License-Identifier: MIT OR Apache-2.0
//! What `zig build test` builds for wasm32-freestanding and never runs: the
//! library as a browser build has it, with no C library under it, so that a
//! call into the C that has nothing to link against there fails the suite.
//! Built with every C function exported, the heap and the formatted text the
//! C asks for are linked too.
const std = @import("std");
const mem = @import("fluxion_mem");

extern fn fx_mem_format_size(out: [*]u8, capacity: usize, bytes: usize) usize;
extern fn fx_mem_resource_create(kind: u32, capacity: usize, value_size: usize, alignment: usize, parent: ?*anyopaque, parent_tag: usize) ?*anyopaque;
extern fn fx_mem_resource_alloc(self: ?*anyopaque, tag: usize, size: usize, alignment: usize) ?*anyopaque;
extern fn fx_mem_resource_release(self: ?*anyopaque) void;

var backing: [8192]u8 = undefined;
var report: [1024]u8 = undefined;

export fn check(len: usize) usize {
    var arena: mem.Arena = .init(backing[0..4096]);
    const a = arena.allocator().alloc(u8, len) catch return 0;
    var list: mem.FreeList = .init(backing[4096..]);
    const b = list.allocator().alloc(u32, len) catch return 1;
    defer list.allocator().free(b);
    var tracking: mem.Tracking(enum { level, audio }) = .init(list.allocator());
    const c = tracking.allocator(.level).alloc(u8, len) catch return 2;
    defer tracking.allocator(.level).free(c);
    var w: std.Io.Writer = .fixed(&report);
    tracking.report(&w) catch {};
    // The C's own heap and text, which the Zig above does not reach.
    const arena_resource = fx_mem_resource_create(0, len, 0, 16, null, 0);
    defer fx_mem_resource_release(arena_resource);
    const d = fx_mem_resource_alloc(arena_resource, 0, 8, 8);
    const said = fx_mem_format_size(&report, report.len, len * 1000);
    return a.len + b.len + w.buffered().len + said + @intFromBool(d != null);
}
