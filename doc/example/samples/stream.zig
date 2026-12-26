//! The samples of the page "Streaming decode" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
const pb = @import("generated/stream.pb.zig");
// end::imports[]

// tag::bytes[]
// name = "line", points = [{ x = 1, y = 2 }, { x = 3, y = 4 }]
const bytes = [_]u8{
    0x0A, 0x04, 'l', 'i', 'n', 'e', //
    0x12, 0x04, 0x08, 0x01, 0x10, 0x02, //
    0x12, 0x04, 0x08, 0x03, 0x10, 0x04,
};
// end::bytes[]

test "walk a message without allocating" {
    // tag::stream[]
    var name_buffer: [16]u8 = undefined;
    var name: []const u8 = "";
    var coordinates: [4]i32 = undefined;
    var count: usize = 0;

    var reader: std.Io.Reader = .fixed(&bytes);
    var decoder = pb.Shape.StreamDecoder.init(&reader);
    while (try decoder.next()) |event| switch (event) {
        // A string: a reader of its bytes.
        .name => |limited| {
            const length = try limited.readSliceShort(&name_buffer);
            name = name_buffer[0..length];
        },
        // A submessage: a reader of its bytes, for another StreamDecoder. A repeated field gives
        // one event per element.
        .points => |limited| {
            var point = pb.Point.StreamDecoder.init(limited);
            while (try point.next()) |coordinate| switch (coordinate) {
                // A scalar: its value.
                .x, .y => |value| {
                    coordinates[count] = value;
                    count += 1;
                },
            };
        },
    };

    try testing.expectEqualStrings("line", name);
    try testing.expectEqualSlices(i32, &.{ 1, 2, 3, 4 }, coordinates[0..count]);
    // end::stream[]
}

test "the decoder skips the bytes that are not read" {
    // tag::skip[]
    var points: usize = 0;

    var reader: std.Io.Reader = .fixed(&bytes);
    var decoder = pb.Shape.StreamDecoder.init(&reader);
    while (try decoder.next()) |event| switch (event) {
        // The decoder drains the bytes of the name on the next call.
        .name => {},
        .points => points += 1,
    };

    try testing.expectEqual(2, points);
    // end::skip[]
}

test "the decoder skips the unknown fields" {
    // tag::unknown[]
    // field 9 = 5, which Point does not declare, then x = 1
    var reader: std.Io.Reader = .fixed(&.{ 0x48, 0x05, 0x08, 0x01 });
    var decoder = pb.Point.StreamDecoder.init(&reader);

    try testing.expectEqual(1, (try decoder.next()).?.x);
    try testing.expectEqual(null, try decoder.next());
    // end::unknown[]
}

test "the decoder returns the events before an encoding error" {
    // tag::lazy[]
    // x = 1, then the tag of y without its value.
    var reader: std.Io.Reader = .fixed(&.{ 0x08, 0x01, 0x10 });
    var decoder = pb.Point.StreamDecoder.init(&reader);

    try testing.expectEqual(1, (try decoder.next()).?.x);
    try testing.expectError(error.EndOfStream, decoder.next());
    // end::lazy[]
}
