const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zbase_module = b.addModule("zbase", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Test
    const test_step = b.step("test", "Run unit tests");
    const tests = b.addTest(.{ .root_module = zbase_module });
    test_step.dependOn(&b.addRunArtifact(tests).step);

    // Every Zig block in README.md, compiled, run, and compared with the
    // README text (see readme_test.zig).
    const readme_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("readme_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zbase", .module = zbase_module }},
        }),
    });
    test_step.dependOn(&b.addRunArtifact(readme_tests).step);

    // Throughput benchmark; meaningful with -Doptimize=ReleaseFast.
    const bench = b.addExecutable(.{
        .name = "zbase-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zbase", .module = zbase_module }},
        }),
    });
    b.step("bench", "Run the throughput benchmark (use -Doptimize=ReleaseFast)").dependOn(&b.addRunArtifact(bench).step);

    // Compiles the unit tests without running them.
    const check_step = b.step("check", "Compile the unit tests without running them");
    check_step.dependOn(&tests.step);
    check_step.dependOn(&readme_tests.step);
    check_step.dependOn(&bench.step);

    // Format
    const fmt_step = b.step("fmt", "Format Zig source files");
    const fmt = addFmt(b, &.{ "build.zig", "build.zig.zon", "readme_test.zig", "src", "bench" });
    fmt_step.dependOn(&fmt.step);
}

/// `zig fmt` over `paths`. Zig 0.17 takes `LazyPath`s here, 0.16 plain strings.
fn addFmt(b: *std.Build, comptime paths: []const []const u8) *std.Build.Step.Fmt {
    if (@FieldType(std.Build.Step.Fmt.Options, "paths") == []const std.Build.LazyPath) {
        var lazy: [paths.len]std.Build.LazyPath = undefined;
        for (&lazy, paths) |*l, p| l.* = b.path(p);
        return b.addFmt(.{ .paths = &lazy }); // copied by addFmt
    }
    return b.addFmt(.{ .paths = paths });
}
