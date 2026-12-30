//! A project that uses zig-protobuf, as any consumer would. The README shows parts of it: see
//! `doc/readme_snippets.zig` for the `tag::` comments.

const std = @import("std");
// tag::gen-proto-import[]
const protobuf = @import("protobuf");
// end::gen-proto-import[]

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "example",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    // tag::dependency[]
    // first create a build for the dependency
    const protobuf_dep = b.dependency("protobuf", .{
        .target = target,
        .optimize = optimize,
    });

    // and lastly use the dependency as a module
    exe.root_module.addImport("protobuf", protobuf_dep.module("protobuf"));
    // end::dependency[]

    b.installArtifact(exe);

    // tag::gen-proto[]
    const gen_proto = b.step("gen-proto", "generates zig files from protocol buffer definitions");

    // The generator runs during the build: it is built for the host, not for `target`.
    const protoc_step = protobuf.RunProtocStep.create(protobuf_dep.builder, b.graph.host, .{
        // out directory for the generated zig files
        .destination_directory = b.path("src/proto"),
        .source_files = &.{
            b.path("proto/project.proto"),
        },
        .include_directories = &.{},
        // Optional LazyPath to `protoc`. If null, zig-protobuf downloads Google's release of
        // the compiler. See "Building protoc from source" to avoid this binary.
        .protoc = null,
        // Preserve unknown fields during binary decode/encode round trips.
        // Defaults to false.
        .preserve_unknown_fields = false,
    });

    gen_proto.dependOn(protoc_step.step);
    // end::gen-proto[]

    // The samples of the documentation: samples/protos/*.proto, generated into samples/generated.
    const samples_protoc_step = protobuf.RunProtocStep.create(protobuf_dep.builder, b.graph.host, .{
        .destination_directory = b.path("samples/generated"),
        .source_files = samplePaths(b, "samples/protos", ".proto"),
    });
    gen_proto.dependOn(samples_protoc_step.step);

    // The samples of the unknown fields: samples/protos_unknown/*.proto, generated with the option
    // into a directory of their own.
    // tag::unknown-step[]
    const unknown_protoc_step = protobuf.RunProtocStep.create(protobuf_dep.builder, b.graph.host, .{
        .destination_directory = b.path("samples/generated_unknown"),
        .source_files = samplePaths(b, "samples/protos_unknown", ".proto"),
        .preserve_unknown_fields = true,
    });
    // end::unknown-step[]
    gen_proto.dependOn(unknown_protoc_step.step);

    const run = b.addRunArtifact(exe);
    b.step("run", "Run the example").dependOn(&run.step);

    const test_step = b.step("test", "Check the output of the example and run the samples of the documentation");

    const check_output = b.addRunArtifact(exe);
    check_output.expectStdOutEqual(@embedFile("expected_output.txt"));
    test_step.dependOn(&check_output.step);

    // The samples that the pages of the documentation include: every samples/*.zig, one file per
    // page. They are found here, so that a page cannot include a sample that is not built.
    for (samplePaths(b, "samples", ".zig")) |path| {
        const sample = b.addTest(.{
            .name = std.fs.path.stem(path.src_path.sub_path),
            .root_module = b.createModule(.{
                .root_source_file = path,
                .target = target,
                .optimize = optimize,
            }),
        });
        sample.root_module.addImport("protobuf", protobuf_dep.module("protobuf"));
        test_step.dependOn(&b.addRunArtifact(sample).step);
    }

    // The samples that must not compile, with a part of their error: they check the limits that the
    // documentation states. If one compiles, its limit is gone: update its page.
    const comptime_sample = b.createModule(.{
        .root_source_file = b.path("samples/generated/comptime_sample.pb.zig"),
        .target = target,
        .optimize = optimize,
    });
    comptime_sample.addImport("protobuf", protobuf_dep.module("protobuf"));
    const sample_errors = [_]struct { []const u8, []const u8 }{
        .{ "comptime_string", "global variable contains reference to comptime var" },
        .{ "comptime_list", "unable to evaluate comptime expression" },
    };
    for (sample_errors) |case| {
        const object = b.addObject(.{
            .name = b.fmt("error_{s}", .{case[0]}),
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("samples/errors/{s}.zig", .{case[0]})),
                .target = target,
                .optimize = optimize,
            }),
        });
        object.root_module.addImport("comptime_sample", comptime_sample);
        object.expect_errors = .{ .contains = case[1] };
        test_step.dependOn(&object.step);
    }
}

/// The files of `dir` whose names end with `extension`, sorted.
fn samplePaths(b: *std.Build, dir: []const u8, extension: []const u8) []const std.Build.LazyPath {
    const io = b.graph.io;
    // The configuration is cached: list the directory again when its files change.
    b.dependOnDirectoryContents(b.path(dir));
    var handle = b.root.openDir(io, dir, .{ .iterate = true }) catch |err|
        std.debug.panic("cannot open {s}: {t}", .{ dir, err });
    defer handle.close(io);

    var names: std.ArrayList([]const u8) = .empty;
    var it = handle.iterate();
    while (it.next(io) catch |err| std.debug.panic("cannot read {s}: {t}", .{ dir, err })) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.name, extension))
            names.append(b.allocator, b.dupe(entry.name)) catch @panic("OOM");
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, lhs: []const u8, rhs: []const u8) bool {
            return std.mem.lessThan(u8, lhs, rhs);
        }
    }.lessThan);

    const paths = b.allocator.alloc(std.Build.LazyPath, names.items.len) catch @panic("OOM");
    for (paths, names.items) |*path, name| path.* = b.path(b.fmt("{s}/{s}", .{ dir, name }));
    return paths;
}
