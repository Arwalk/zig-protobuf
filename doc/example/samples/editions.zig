//! The samples of the page "Editions" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
const Features = @import("generated/editions.pb.zig").Features;
// end::imports[]

// tag::expect-encoded[]
/// Expects `message` to encode to `expected`.
fn expectEncoded(expected: []const u8, message: anytype) !void {
    var writer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer writer.deinit();
    try message.encode(&writer.writer, testing.allocator);
    try testing.expectEqualSlices(u8, expected, writer.written());
}
// end::expect-encoded[]

test "explicit and implicit presence" {
    // tag::presence[]
    const features: Features = .{};

    // field_presence = EXPLICIT: an optional field, null when not set.
    try testing.expectEqual(?i32, @TypeOf(features.explicit_int));
    try testing.expectEqual(null, features.explicit_int);

    // field_presence = IMPLICIT: a plain field, with the zero value.
    try testing.expectEqual(i32, @TypeOf(features.implicit_int));
    try testing.expectEqual(0, features.implicit_int);

    // Neither is encoded: explicit_int is not set, and implicit_int holds the zero value.
    try expectEncoded(&.{}, features);
    // end::presence[]
}

test "closed enums drop unknown values, open enums keep them" {
    // tag::enums[]
    // closed_enum = 5, open_enum = 7: neither enum declares the value.
    var reader: std.Io.Reader = .fixed(&.{ 0x18, 0x05, 0x20, 0x07 });
    var features: Features = try .decode(&reader, testing.allocator);
    defer features.deinit(testing.allocator);

    // enum_type = CLOSED: an exhaustive Zig enum, the unknown value is not stored.
    try testing.expectEqual(null, features.closed_enum);

    // enum_type = OPEN: a non-exhaustive Zig enum, the unknown value is kept.
    try testing.expectEqual(7, @backingInt(features.open_enum.?));
    // end::enums[]
}

test "packed and expanded repeated fields" {
    // tag::repeated[]
    var features: Features = .{};
    defer features.deinit(testing.allocator);
    try features.packed_ints.appendSlice(testing.allocator, &.{ 1, 2 });
    try features.expanded_ints.appendSlice(testing.allocator, &.{ 1, 2 });

    try expectEncoded(&.{
        0x2A, 0x02, 0x01, 0x02, // packed_ints: one record with [1, 2]
        0x30, 0x01, 0x30, 0x02, // expanded_ints: one record per value
    }, features);
    // end::repeated[]
}

test "a delimited message is encoded as a group" {
    // tag::delimited[]
    const features: Features = .{ .delimited = .{ .a = 1 } };

    // The start of the group, a = 1, the end of the group.
    try expectEncoded(&.{ 0x3B, 0x08, 0x01, 0x3C }, features);
    // end::delimited[]
}

test "a string that is not UTF-8 fails to decode" {
    // tag::utf8[]
    // verified = "\xFF"
    var reader: std.Io.Reader = .fixed(&.{ 0x42, 0x01, 0xFF });
    try testing.expectError(error.InvalidInput, Features.decode(&reader, testing.allocator));
    // end::utf8[]
}

test "the descriptors of the features" {
    // tag::descriptors[]
    const desc = Features._desc_table;

    try testing.expectEqual(.packed_repeated, std.meta.activeTag(desc.packed_ints.ftype));
    try testing.expectEqual(.repeated, std.meta.activeTag(desc.expanded_ints.ftype));
    try testing.expectEqual(.delimited, desc.delimited.features.message_encoding);
    try testing.expectEqual(.verify, desc.verified.features.utf8_validation);
    // end::descriptors[]
}
