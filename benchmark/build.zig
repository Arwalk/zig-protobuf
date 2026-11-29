const std = @import("std");
const protobuf = @import("protobuf");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const protobuf_dep = b.dependency("protobuf", .{ .target = target, .optimize = optimize });

    const benchmark_exe = b.addExecutable(.{
        .name = "benchmark",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/benchmarks.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "protobuf", .module = protobuf_dep.module("protobuf") },
            },
        }),
    });

    // The schema and fixtures of https://github.com/Arwalk/proto-benchmarks,
    // and a schema of nested submessages with a limit.
    const generate = protobuf.RunProtocStep.create(b, target, .{
        .destination_directory = b.path("src/generated"),
        .generator = protobuf_dep.artifact("protoc-gen-zig"),
        .source_files = &.{ b.path("proto/bench.proto"), b.path("proto/nested.proto") },
        .include_directories = &.{b.path("proto")},
    });
    benchmark_exe.step.dependOn(generate.step);

    b.installArtifact(benchmark_exe);

    const tests = b.addTest(.{ .root_module = benchmark_exe.root_module });
    tests.step.dependOn(generate.step);
    const test_step = b.step("test", "Run the tests of the benchmark harness");
    test_step.dependOn(&b.addRunArtifact(tests).step);

    const run_cmd = b.addRunArtifact(benchmark_exe);
    run_cmd.addDirectoryArg(b.path("fixtures"));
    run_cmd.addPassthruArgs();
    run_cmd.step.dependOn(b.getInstallStep());

    const benchmark_step = b.step("benchmark", "Run the benchmarks (with -Doptimize=fast for numbers that mean something; options after --, see -- --help)");
    benchmark_step.dependOn(&run_cmd.step);
}
