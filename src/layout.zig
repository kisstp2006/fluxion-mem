// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
const bridge = @import("c.zig");
const c = bridge.api;
pub const Alignment = std.mem.Alignment;
pub const default: Alignment = .of(usize);
pub inline fn forward(value: usize, a: Alignment) usize {
    var out: usize = undefined;
    bridge.check(if (@inComptime()) c.fm_forward(&out, value, a.toByteUnits()) else c.fx_mem_forward(&out, value, a.toByteUnits()));
    return out;
}
pub inline fn backward(value: usize, a: Alignment) usize {
    return if (@inComptime()) c.fm_backward(value, a.toByteUnits()) else c.fx_mem_backward(value, a.toByteUnits());
}
pub inline fn isAligned(value: usize, a: Alignment) bool {
    return (if (@inComptime()) c.fm_is_aligned(value, a.toByteUnits()) else c.fx_mem_is_aligned(value, a.toByteUnits())) != 0;
}
pub inline fn padding(value: usize, a: Alignment) usize {
    var out: usize = undefined;
    bridge.check(if (@inComptime()) c.fm_padding(&out, value, a.toByteUnits()) else c.fx_mem_padding(&out, value, a.toByteUnits()));
    return out;
}
pub inline fn paddingPtr(ptr: [*]const u8, a: Alignment) usize {
    return padding(@intFromPtr(ptr), a);
}
pub inline fn stricter(a: Alignment, b: Alignment) Alignment {
    return a.max(b);
}
pub inline fn bytes(a: Alignment) usize {
    return a.toByteUnits();
}
pub fn owns(region: []const u8, p: [*]const u8) bool {
    return c.fx_mem_owns(region.ptr, region.len, p) != 0;
}
pub fn ownsSlice(region: []const u8, p: []const u8) bool {
    return c.fx_mem_owns_slice(region.ptr, region.len, p.ptr, p.len) != 0;
}
pub fn alignSlice(buffer: []u8, a: Alignment) ?[]u8 {
    const skip = paddingPtr(buffer.ptr, a);
    return if (skip >= buffer.len) null else buffer[skip..];
}
pub const Size = struct {
    bytes: usize,
    pub fn init(n: usize) Size {
        return .{ .bytes = n };
    }
    pub fn format(self: Size, w: *std.Io.Writer) std.Io.Writer.Error!void {
        var buf: [96]u8 = undefined;
        const n = c.fx_mem_format_size(&buf, buf.len, self.bytes);
        try w.writeAll(buf[0..n]);
    }
};
pub fn size(n: usize) Size {
    return .{ .bytes = n };
}
