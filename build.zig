const std = @import("std");
const builtin = @import("builtin");
const Build = std.Build;
const Step = std.Build.Step;
const fs = std.fs;
const mem = std.mem;
const LazyPath = std.Build.LazyPath;
const build_util = @import("build_util.zig");
pub const RunProtocStep = build_util.RunProtocStep;
pub const protocFromSource = build_util.protocFromSource;

const PROTOC_VERSION = build_util.PROTOC_VERSION;

pub fn build(b: *std.Build) !void {
    // Standard target options allows the person running `zig build` to choose
    // what target to build for. Here we do not override the defaults, which
    // means any target is allowed, and the default is native. Other options
    // for restricting supported target set are available.
    const target = b.standardTargetOptions(.{});

    // Standard optimization options allow the person running `zig build` to select
    // between Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = b.standardOptimizeOption(.{});

    const lib = b.addLibrary(.{
        .name = "zig-protobuf",
        // In this case the main source file is merely a path, however, in more
        // complicated build scripts, this could be a generated file.
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/protobuf.zig"),
            .target = target,
            .optimize = optimize,
        }),

        .linkage = .static,
    });

    // This declares intent for the library to be installed into the standard
    // location when the user invokes the "install" step (the default step when
    // running `zig build`).
    b.installArtifact(lib);

    const module = b.addModule("protobuf", .{
        .root_source_file = b.path("src/protobuf.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = build_util.buildGenerator(b, .{
        .target = target,
        .optimize = optimize,
    });

    // This declares intent for the executable to be installed into the
    // standard location when the user invokes the "install" step (the default
    // step when running `zig build`).
    b.installArtifact(exe);

    // All that follows is for the development of this project, and it needs protoc. A project
    // that depends on this one chooses its own protoc, or none, so it must not download it here.
    if (b.dep_prefix.len != 0) return;

    const test_step = b.step("test", "Run library tests");

    const tests = [_]*std.Build.Step.Compile{
        b.addTest(.{ .name = "protobuf", .root_module = module }),
        b.addTest(.{
            .name = "bootstrap",
            .root_module = b.createModule(.{
                .root_source_file = b.path("bootstrapped-generator/main.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "tests",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/tests.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "alltypes",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/alltypes.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "integration",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/integration.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "fixedsizes",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/tests_fixedsizes.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "varints",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/tests_varints.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "json",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/tests_json.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "FullName",
            .root_module = b.createModule(.{
                .root_source_file = b.path("bootstrapped-generator/FullName.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "complex_type",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/tests_complex_type.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "services",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/test_services.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "editions",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/tests_editions.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "extensions",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/tests_extensions.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "options",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/tests_options.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "json_override",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/tests_json_override.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "upstream_options",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/tests_upstream_options.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "stream",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/stream.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "large_schema",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/large_schema.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "max_size",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/tests_max_size.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "malformed_input",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/malformed_input.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
        b.addTest(.{
            .name = "readme_snippets",
            .root_module = b.createModule(.{
                .root_source_file = b.path("doc/readme_snippets.zig"),
                .target = target,
                .optimize = optimize,
            }),
        }),
    };

    // Uses of maxEncodedSize that must not compile, with a part of their error.
    const max_size_errors = [_]struct { []const u8, []const u8 }{
        .{ "size_of_infinite", "access of union field 'size' while field 'infinite' is active" },
        .{ "not_a_message", "expected a message type, found u32" },
        .{ "pointer", "expected a message type, found *wkt.Timestamp" },
        .{ "encode_no_alloc_infinite", "encodeNoAlloc needs a message with a maxEncodedSize, and wkt.Any can take any number of bytes" },
    };
    for (max_size_errors) |case| {
        const options = b.addOptions();
        options.addOption([]const u8, "case", case[0]);
        const object = b.addObject(.{
            .name = b.fmt("max_size_error_{s}", .{case[0]}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/max_size_errors.zig"),
                .target = target,
                .optimize = optimize,
            }),
        });
        object.root_module.addImport("protobuf", module);
        object.root_module.addOptions("build_options", options);
        object.expect_errors = .{ .contains = case[1] };
        test_step.dependOn(&object.step);
    }

    const convertStep = RunProtocStep.createWithGenerator(b, exe, .{
        .destination_directory = b.path("tests/.generated"),
        .source_files = &.{b.path("tests/protos_for_test/generated_in_ci.proto")},
        .include_directories = &.{b.path("tests/protos_for_test")},
    });

    const convertStep2 = RunProtocStep.createWithGenerator(b, exe, .{
        .destination_directory = b.path("tests/generated"),
        .source_files = &.{
            b.path("tests/protos_for_test/all.proto"),
            b.path("tests/protos_for_test/complex_type.proto"),
            b.path("tests/protos_for_test/editions.proto"),
            b.path("tests/protos_for_test/editions2026.proto"),
            b.path("tests/protos_for_test/extensions.proto"),
            b.path("tests/protos_for_test/extensions_editions.proto"),
            b.path("tests/protos_for_test/keyword_package.proto"),
            b.path("tests/protos_for_test/keywords.proto"),
            b.path("tests/protos_for_test/options.proto"),
            b.path("tests/protos_for_test/test_service.proto"),
            b.path("tests/protos_for_test/whitespace-in-name.proto"),
        },
        .include_directories = &.{b.path("tests/protos_for_test")},
    });

    // Messages that keep their unknown fields.
    const convertUnknownFields = RunProtocStep.createWithGenerator(b, exe, .{
        .destination_directory = b.path("tests/generated"),
        .source_files = &.{b.path("tests/protos_for_test/merge.proto")},
        .include_directories = &.{b.path("tests/protos_for_test")},
        .preserve_unknown_fields = true,
    });

    // The part of the Google Ads API reached by its search response, a large
    // real schema (see tests/large_schema.zig).
    const convertGoogleAds = RunProtocStep.createWithGenerator(b, exe, .{
        .destination_directory = b.path("tests/.generated/googleads"),
        .source_files = &.{b.path("tests/protos_for_test/googleads/google/ads/googleads/v26/services.proto")},
        .include_directories = &.{b.path("tests/protos_for_test/googleads")},
    });

    // Upstream protobuf test protos for options, see tests/protos_for_test/upstream.
    const convertUpstream = RunProtocStep.createWithGenerator(b, exe, .{
        .destination_directory = b.path("tests/generated/upstream"),
        .source_files = &.{
            b.path("tests/protos_for_test/upstream/google/protobuf/unittest_custom_options.proto"),
            b.path("tests/protos_for_test/upstream/google/protobuf/unittest_custom_options_unlinked.proto"),
            b.path("tests/protos_for_test/upstream/google/protobuf/unittest_import_option.proto"),
            b.path("tests/protos_for_test/upstream/google/protobuf/unittest_retention.proto"),
            b.path("tests/protos_for_test/upstream/ported/custom_options_import.proto"),
            b.path("tests/protos_for_test/upstream/ported/custom_options_option_import.proto"),
        },
        .include_directories = &.{b.path("tests/protos_for_test/upstream")},
    });
    // Fields whose JSON is written by converters, chosen by an options file.
    const convertJsonOverride = RunProtocStep.createWithGenerator(b, exe, .{
        .destination_directory = b.path("tests/generated"),
        .source_files = &.{b.path("tests/protos_for_test/json_override.proto")},
        .include_directories = &.{b.path("tests/protos_for_test")},
        // The second one stands for the options file of a library.
        .options_files = &.{
            b.path("tests/protos_for_test/json_override.options"),
            b.path("tests/protos_for_test/json_override_lib.options"),
        },
    });
    // The JSON converter of json_override.proto, which its options file
    // declares as `json_converter hex=Hex`: the modules compiling the
    // generated file import it as "Hex".
    const hex_converter = b.createModule(.{ .root_source_file = b.path("tests/json_converters/hex.zig") });
    hex_converter.addImport("protobuf", module);
    // The converter of json_override_lib.proto, from its own options file.
    const hex_upper_converter = b.createModule(.{ .root_source_file = b.path("tests/json_converters/hex_upper.zig") });
    hex_upper_converter.addImport("protobuf", module);
    // Uses of JSON converters that must not compile, with the end of a line of their error.
    const json_override_errors = [_]struct { []const u8, []const u8 }{
        .{ "missing_converter", "json_override.pb.Record.id has the option json_override=hex, and no converter is given for 'hex': declare it in the options file of the generator (`json_converter hex=YourModule`), or pass it in the json_options: `.{ .converters = .{ .hex = YourConverter } }`" },
        .{ "not_a_type", "the JSON override 'hex' must be a type declaring encode and decode, found a value of type comptime_int" },
        .{ "no_decode", "has no public function 'decode'" },
        .{ "wrong_param", "decode: parameter 3 is a []const u8, expected a json.dynamic.Value" },
        .{ "wrong_error", "may return error.NotHex, which std.json does not let through: use one of error{DuplicateField,InvalidCharacter,InvalidEnumTag,InvalidNumber,LengthMismatch,MissingField,OutOfMemory,Overflow,UnexpectedToken,UnknownField}" },
        .{ "wrong_return", "returns error{DuplicateField,InvalidCharacter,InvalidEnumTag,InvalidNumber,LengthMismatch,MissingField,OutOfMemory,Overflow,UnexpectedToken,UnknownField}!u32, expected a []const u8" },
        .{ "repeated", "json_override.pb.Lists.ids: json_override is not supported yet on repeated, map and oneof fields" },
    };
    for (json_override_errors) |case| {
        const options = b.addOptions();
        options.addOption([]const u8, "case", case[0]);
        const object = b.addObject(.{
            .name = b.fmt("json_override_error_{s}", .{case[0]}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/json_override_errors.zig"),
                .target = target,
                .optimize = optimize,
            }),
        });
        object.root_module.addImport("protobuf", module);
        object.root_module.addImport("Hex", hex_converter);
        object.root_module.addImport("HexUpper", hex_upper_converter);
        object.root_module.addOptions("build_options", options);
        object.expect_errors = .{ .contains = case[1] };
        object.step.dependOn(convertJsonOverride.step);
        test_step.dependOn(&object.step);
    }

    for (tests) |test_item| {
        if (!std.mem.eql(u8, "protobuf", test_item.name)) {
            test_item.root_module.addImport("protobuf", module);
        }
        test_item.root_module.addImport("protobuf", module);
        if (std.mem.eql(u8, "json_override", test_item.name)) {
            test_item.root_module.addImport("Hex", hex_converter);
            test_item.root_module.addImport("HexUpper", hex_upper_converter);
        }

        // This creates a build step. It will be visible in the `zig build --help` menu,
        // and can be selected like this: `zig build test`
        // This will evaluate the `test` step rather than the default, which is "install".
        const run_main_tests = b.addRunArtifact(test_item);

        test_item.step.dependOn(convertStep.step);
        test_item.step.dependOn(convertStep2.step);
        test_item.step.dependOn(convertUnknownFields.step);
        test_item.step.dependOn(convertGoogleAds.step);
        test_item.step.dependOn(convertUpstream.step);
        test_item.step.dependOn(convertJsonOverride.step);

        test_step.dependOn(&run_main_tests.step);
    }

    const include = if (try build_util.getProtocDependency(b)) |protoc| protoc.path("include") else b.path("");

    const bootstrap = b.step("bootstrap", "run the generator over its own sources");

    const bootstrapConversion = RunProtocStep.createWithGenerator(b, exe, .{
        .destination_directory = b.path("bootstrapped-generator"),
        .source_files = &.{
            include.path(b, "google/protobuf/compiler/plugin.proto"),
            include.path(b, "google/protobuf/descriptor.proto"),
        },
        .include_directories = &.{include},
    });

    bootstrap.dependOn(bootstrapConversion.step);

    const readme_snippets = b.addExecutable(.{
        .name = "readme_snippets",
        .root_module = b.createModule(.{
            .root_source_file = b.path("doc/readme_snippets.zig"),
            .target = b.graph.host,
        }),
    });
    for ([_][2][]const u8{
        .{ "check", "Check that the code blocks of the README are equal to their sources" },
        .{ "update", "Update the code blocks of the README from their sources" },
    }) |command| {
        const run = b.addRunArtifact(readme_snippets);
        run.addArgs(&.{ command[0], "README.md" });
        // It reads the files that the README names.
        run.setCwd(b.path("."));
        run.has_side_effects = true;
        b.step(b.fmt("{s}-readme", .{command[0]}), command[1]).dependOn(&run.step);
    }
}
