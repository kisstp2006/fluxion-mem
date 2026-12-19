// SPDX-License-Identifier: MIT OR Apache-2.0
//! The heap the C asks for where there is no C library - wasm32-freestanding,
//! a browser build - from the page's memory through `std.heap.wasm_allocator`.
//! Weak, so that a C library linked beside it wins.
const std = @import("std");

const gpa = std.heap.wasm_allocator;
/// Before each block, its size: what `free` and `realloc` are not told.
const header = 16;
const alignment: std.mem.Alignment = .@"16";

fn block(pointer: *anyopaque) []align(16) u8 {
    const start: [*]align(16) u8 = @ptrFromInt(@intFromPtr(pointer) - header);
    const size = std.mem.bytesToValue(usize, start[0..@sizeOf(usize)]);
    return start[0 .. header + size];
}

fn malloc(size: usize) callconv(.c) ?*anyopaque {
    const total = std.math.add(usize, size, header) catch return null;
    const memory = gpa.rawAlloc(total, alignment, @returnAddress()) orelse return null;
    @memcpy(memory[0..@sizeOf(usize)], std.mem.asBytes(&size));
    return memory + header;
}

fn calloc(count: usize, size: usize) callconv(.c) ?*anyopaque {
    const total = std.math.mul(usize, count, size) catch return null;
    const pointer = malloc(total) orelse return null;
    @memset(@as([*]u8, @ptrCast(pointer))[0..total], 0);
    return pointer;
}

fn free(pointer: ?*anyopaque) callconv(.c) void {
    const held = block(pointer orelse return);
    gpa.rawFree(held, alignment, @returnAddress());
}

fn realloc(pointer: ?*anyopaque, size: usize) callconv(.c) ?*anyopaque {
    const old = pointer orelse return malloc(size);
    const held = block(old);
    const moved = malloc(size) orelse return null;
    const kept = @min(size, held.len - header);
    @memcpy(@as([*]u8, @ptrCast(moved))[0..kept], held[header..][0..kept]);
    free(old);
    return moved;
}

comptime {
    @export(&malloc, .{ .name = "malloc", .linkage = .weak });
    @export(&calloc, .{ .name = "calloc", .linkage = .weak });
    @export(&free, .{ .name = "free", .linkage = .weak });
    @export(&realloc, .{ .name = "realloc", .linkage = .weak });
}
