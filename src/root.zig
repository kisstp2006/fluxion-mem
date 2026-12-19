// SPDX-License-Identifier: MIT OR Apache-2.0
const builtin = @import("builtin");
pub const layout = @import("layout.zig");
pub const Arena = @import("Arena.zig");
pub const Stack = @import("Stack.zig");
pub const FreeList = @import("FreeList.zig");
pub const Pool = @import("Pool.zig").Pool;
pub const Tracking = @import("Tracking.zig").Tracking;
pub const Counters = @import("Tracking.zig").Counters;
pub const size = layout.size;
pub const Alignment = layout.Alignment;
pub inline fn kib(n: usize) usize {
    return n << 10;
}
pub inline fn mib(n: usize) usize {
    return n << 20;
}
pub inline fn gib(n: usize) usize {
    return n << 30;
}

comptime {
    // The heap the C asks for, where there is no C library to have it.
    if (builtin.target.os.tag == .freestanding and builtin.target.cpu.arch.isWasm()) _ = @import("freestanding.zig");
}
