// SPDX-License-Identifier: MIT OR Apache-2.0
const std = @import("std");
pub const Platform = struct {
    libc: ?std.Build.LazyPath = null,
    libraries: ?[]const u8 = null,
    cpp_headers: ?[]const u8 = null,
    resource_headers: ?[]const u8 = null,
    missing_ndk: bool = false,

    pub fn target(b: *std.Build) std.Build.ResolvedTarget {
        const resolved = b.standardTargetOptions(.{});
        if (!resolved.result.abi.isAndroid() or resolved.query.android_api_level != null) return resolved;
        var query = resolved.query;
        query.android_api_level = 29;
        return b.resolveTargetQuery(query);
    }
    pub fn init(b: *std.Build, resolved: std.Build.ResolvedTarget) Platform {
        const asked = b.option([]const u8, "android-ndk", "Android NDK path (or ANDROID_NDK_HOME / ANDROID_NDK_ROOT)");
        if (!resolved.result.abi.isAndroid()) return .{};
        const ndk = asked orelse b.graph.environ_map.get("ANDROID_NDK_HOME") orelse b.graph.environ_map.get("ANDROID_NDK_ROOT") orelse findNdk(b) orelse return .{ .missing_ndk = true };
        const host = switch (b.graph.host.result.os.tag) {
            .windows => "windows-x86_64",
            .macos => "darwin-x86_64",
            else => "linux-x86_64",
        };
        const triple = switch (resolved.result.cpu.arch) {
            .aarch64 => "aarch64-linux-android",
            .arm => "arm-linux-androideabi",
            .x86_64 => "x86_64-linux-android",
            .x86 => "i686-linux-android",
            else => @panic("unsupported Android processor"),
        };
        const sysroot = b.pathJoin(&.{ ndk, "toolchains", "llvm", "prebuilt", host, "sysroot", "usr" });
        const libs = b.pathJoin(&.{ sysroot, "lib", triple, b.fmt("{d}", .{resolved.query.android_api_level.?}) });
        const libc = b.addWriteFiles().add("android.libc", b.fmt(
            \\include_dir={s}
            \\sys_include_dir={s}
            \\crt_dir={s}
            \\msvc_lib_dir=
            \\kernel32_lib_dir=
            \\gcc_dir=
            \\
        , .{ b.pathJoin(&.{ sysroot, "include" }), b.pathJoin(&.{ sysroot, "include", triple }), libs }));
        return .{ .libc = libc, .libraries = libs, .resource_headers = findResourceHeaders(b, b.pathJoin(&.{ ndk, "toolchains", "llvm", "prebuilt", host })), .cpp_headers = b.pathJoin(&.{ sysroot, "include", "c++", "v1" }) };
    }
    pub fn apply(self: Platform, b: *std.Build, artifact: *std.Build.Step.Compile, cpp: bool) void {
        if (self.missing_ndk) {
            artifact.step.dependOn(&b.addFail("Android needs -Dandroid-ndk=<path> or ANDROID_NDK_HOME").step);
            return;
        }
        if (self.libc) |libc| {
            artifact.setLibCFile(libc);
            if (artifact.kind == .exe or artifact.kind == .@"test") artifact.linkage = .dynamic;
            artifact.use_llvm = true;
            artifact.use_lld = true;
            artifact.link_z_max_page_size = 16384;
            artifact.link_z_common_page_size = 16384;
            if (artifact.linkage != .static) artifact.root_module.addLibraryPath(.{ .cwd_relative = self.libraries.? });
            if (cpp) {
                artifact.root_module.link_libcpp = false;
                artifact.root_module.addIncludePath(.{ .cwd_relative = self.cpp_headers.? });
                if (self.resource_headers) |headers| artifact.root_module.addSystemIncludePath(.{ .cwd_relative = headers });
                artifact.root_module.linkSystemLibrary("c++_shared", .{ .use_pkg_config = .no });
                if (self.resource_headers) |headers| {
                    const arch = switch (artifact.rootModuleTarget().cpu.arch) {
                        .aarch64 => "aarch64",
                        .arm => "arm",
                        .x86 => "i386",
                        .x86_64 => "x86_64",
                        else => unreachable,
                    };
                    const unwind = b.pathJoin(&.{ headers, "..", "lib", "linux", arch, "libunwind.a" });
                    artifact.root_module.addObjectFile(.{ .cwd_relative = unwind });
                }
                artifact.root_module.addLibraryPath(.{ .cwd_relative = std.Io.Dir.path.dirname(self.libraries.?).? });
            }
        }
    }
};
fn findNdk(b: *std.Build) ?[]const u8 {
    const env = &b.graph.environ_map;
    const sdk = env.get("ANDROID_HOME") orelse env.get("ANDROID_SDK_ROOT") orelse b.pathJoin(&.{ env.get("HOME") orelse return null, "Android", "Sdk" });
    const folder = b.pathJoin(&.{ sdk, "ndk" });
    var dir = std.Io.Dir.cwd().openDir(b.graph.io, folder, .{ .iterate = true }) catch return null;
    defer dir.close(b.graph.io);
    var it = dir.iterate();
    var latest: ?[]const u8 = null;
    var version: std.SemanticVersion = .{ .major = 0, .minor = 0, .patch = 0 };
    while (it.next(b.graph.io) catch return null) |entry| {
        const next = std.SemanticVersion.parse(entry.name) catch continue;
        if (latest == null or next.order(version) == .gt) {
            latest = b.dupe(entry.name);
            version = next;
        }
    }
    return b.pathJoin(&.{ folder, latest orelse return null });
}

fn findResourceHeaders(b: *std.Build, toolchain: []const u8) ?[]const u8 {
    for ([_][]const u8{ "lib", "lib64" }) |lib| {
        const folder = b.pathJoin(&.{ toolchain, lib, "clang" });
        var dir = std.Io.Dir.cwd().openDir(b.graph.io, folder, .{ .iterate = true }) catch continue;
        defer dir.close(b.graph.io);
        var it = dir.iterate();
        while (it.next(b.graph.io) catch return null) |entry| {
            const headers = b.pathJoin(&.{ folder, entry.name, "include" });
            std.Io.Dir.cwd().access(b.graph.io, b.pathJoin(&.{ headers, "stddef.h" }), .{}) catch continue;
            return headers;
        }
    }
    return null;
}

pub fn installRuntime(b: *std.Build, artifact: *std.Build.Step.Compile, native: *std.Build.Step) void {
    const target = artifact.rootModuleTarget();
    if (target.cpu.arch.isWasm()) return;
    const arch = switch (target.cpu.arch) {
        .aarch64 => "arm64",
        .arm => "arm",
        .x86_64 => "x64",
        .x86 => "x86",
        else => return,
    };
    const os = if (target.abi.isAndroid()) "android" else switch (target.os.tag) {
        .windows => "win",
        .linux => if (target.abi.isMusl()) "linux-musl" else "linux",
        else => return,
    };
    const rid = b.fmt("{s}-{s}", .{ os, arch });
    const item = b.addInstallFile(artifact.getEmittedBin(), b.fmt("runtimes/{s}/native/{s}", .{ rid, artifact.out_filename }));
    native.dependOn(&item.step);
    b.getInstallStep().dependOn(&item.step);
}
