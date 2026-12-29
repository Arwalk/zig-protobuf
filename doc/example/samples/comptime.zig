//! The samples of the page "Compile time" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
const comptime_pb = @import("generated/comptime_sample.pb.zig");
const Hello = comptime_pb.Hello;
const Limits = comptime_pb.Limits;
// end::imports[]

// tag::encode[]
/// The encoded message, in an array of its exact size: the program does not encode it.
const hello_bytes = encoded: {
    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    // The temporary memory that encode needs for the submessage.
    var temporary: [64]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&temporary);

    const hello: Hello = .{
        .name = "zig",
        .version = 3,
        .limits = .{ .max_frame = 16384, .window = 8 },
    };
    hello.encode(&writer, fba.allocator()) catch |err|
        @compileError("cannot encode: " ++ @errorName(err));
    break :encoded writer.buffered()[0..writer.end].*;
};
// end::encode[]

test "encode at compile time" {
    // tag::encoded[]
    try testing.expectEqualSlices(u8, &.{
        0x0A, 0x03, 'z', 'i', 'g', // name
        0x10, 0x03, // version
        0x1A, 0x06, 0x08, 0x80, 0x80, 0x01, 0x10, 0x08, // limits
    }, &hello_bytes);
    // end::encoded[]
}

// tag::decode[]
/// max_frame = 16384, window = 8. It could also come from a file, with `@embedFile`.
const limits_bytes = [_]u8{ 0x08, 0x80, 0x80, 0x01, 0x10, 0x08 };

const limits: Limits = decoded: {
    var reader: std.Io.Reader = .fixed(&limits_bytes);
    // Limits only has scalars: decode allocates nothing, and an empty buffer is enough.
    var fba: std.heap.FixedBufferAllocator = .init(&.{});
    break :decoded Limits.decode(&reader, fba.allocator()) catch |err|
        @compileError("cannot decode: " ++ @errorName(err));
};

// A value known at compile time: it can be the size of an array.
var frame: [limits.max_frame]u8 = undefined;
// end::decode[]

test "decode at compile time" {
    try testing.expectEqual(16384, frame.len);
    try testing.expectEqual(8, limits.window);
}

// tag::strings[]
const name = decoded: {
    var buffer: [64]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buffer);
    var reader: std.Io.Reader = .fixed(&hello_bytes);
    const hello = Hello.decode(&reader, fba.allocator()) catch |err|
        @compileError("cannot decode: " ++ @errorName(err));
    // hello.name points into `buffer`, which only exists in this block: copy the bytes.
    break :decoded hello.name[0..hello.name.len].*;
};
// end::strings[]

test "decode a string at compile time" {
    try testing.expectEqualStrings("zig", &name);
}
