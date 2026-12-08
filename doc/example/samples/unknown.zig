//! The samples of the page "Unknown fields" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
// Generated with preserve_unknown_fields = true.
const Small = @import("generated_unknown/unknown.pb.zig").Small;
// Generated without it.
const large = @import("generated/large.pb.zig");
// end::imports[]

// tag::encode[]
/// Returns `message`, encoded with the testing allocator.
fn encode(message: anytype) ![]u8 {
    var writer: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer writer.deinit();
    try message.encode(&writer.writer, testing.allocator);
    return writer.toOwnedSlice();
}
// end::encode[]

test "the unknown fields are kept" {
    // tag::keep[]
    const bytes = try encode(large.Large{ .a = 1, .b = "x" });
    defer testing.allocator.free(bytes);

    var reader: std.Io.Reader = .fixed(bytes);
    var small: Small = try .decode(&reader, testing.allocator);
    defer small.deinit(testing.allocator);

    try testing.expectEqual(1, small.a);
    // b = "x", which Small does not declare.
    try testing.expectEqualSlices(u8, &.{ 0x12, 0x01, 'x' }, small._unknown_fields);

    // The encoder writes them again.
    const again = try encode(small);
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u8, bytes, again);
    // end::keep[]
}

test "without the option, the unknown fields are dropped" {
    // tag::drop[]
    const bytes = try encode(large.Large{ .a = 1, .b = "x" });
    defer testing.allocator.free(bytes);

    var reader: std.Io.Reader = .fixed(bytes);
    var small: large.SmallDropped = try .decode(&reader, testing.allocator);
    defer small.deinit(testing.allocator);
    try testing.expect(!@hasField(large.SmallDropped, "_unknown_fields"));

    // a = 1: b is lost.
    const again = try encode(small);
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u8, &.{ 0x08, 0x01 }, again);
    // end::drop[]
}
