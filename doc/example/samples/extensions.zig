//! The samples of the page "Extensions" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
const protobuf = @import("protobuf");
const pb = @import("generated/extensions.pb.zig");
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

test "set, get, has and clear an extension" {
    // tag::set-get[]
    var msg: pb.Extendable = .{ .regular = 1 };
    defer msg.deinit(testing.allocator);

    try testing.expect(!pb.number.has(msg));
    try testing.expectEqual(null, try pb.number.get(msg, testing.allocator));

    try pb.number.set(&msg, testing.allocator, 7);
    try testing.expect(pb.number.has(msg));
    try testing.expectEqual(7, (try pb.number.get(msg, testing.allocator)).?);

    // regular = 1, number (100) = 7
    try expectEncoded(&.{ 0x08, 0x01, 0xA0, 0x06, 0x07 }, msg);

    try pb.number.clear(&msg, testing.allocator);
    try testing.expect(!pb.number.has(msg));
    // end::set-get[]
}

test "the default value of an extension" {
    // tag::default[]
    const msg: pb.Extendable = .{};

    try testing.expectEqual(null, try pb.text.get(msg, testing.allocator));
    try testing.expectEqualStrings("none", pb.text.default);
    // end::default[]
}

test "a repeated extension" {
    // tag::repeated[]
    var msg: pb.Extendable = .{};
    defer msg.deinit(testing.allocator);

    var numbers: std.ArrayList(i32) = .empty;
    defer numbers.deinit(testing.allocator);
    try numbers.appendSlice(testing.allocator, &.{ 1, 2 });
    try pb.numbers.set(&msg, testing.allocator, numbers);

    var got = try pb.numbers.get(msg, testing.allocator);
    defer pb.numbers.deinitValue(&got, testing.allocator);
    try testing.expectEqualSlices(i32, &.{ 1, 2 }, got.items);
    // end::repeated[]
}

test "the registry of the extensions" {
    // tag::registry[]
    const registry: protobuf.ExtensionRegistry = .init(pb.extensions);
    // end::registry[]

    // tag::registry-json[]
    var msg: pb.Extendable = .{ .regular = 1 };
    defer msg.deinit(testing.allocator);
    try pb.number.set(&msg, testing.allocator, 7);

    // Without the registry, JSON does not contain the extensions.
    const without = try msg.jsonEncode(.{}, .{}, testing.allocator);
    defer testing.allocator.free(without);
    try testing.expectEqualStrings("{\"regular\":1}", without);

    const json = try msg.jsonEncode(.{}, .{ .extensions = &registry }, testing.allocator);
    defer testing.allocator.free(json);
    try testing.expectEqualStrings("{\"regular\":1,\"[extensions.number]\":7}", json);

    const parsed = try protobuf.json.decodeWithOptions(pb.Extendable, json, .{}, .{ .extensions = &registry }, testing.allocator);
    defer parsed.deinit();
    try testing.expectEqual(7, (try pb.number.get(parsed.value, testing.allocator)).?);
    // end::registry-json[]

    // tag::registry-decode[]
    // text (101) = "\xFF", which is not UTF-8.
    const bytes = [_]u8{ 0xAA, 0x06, 0x01, 0xFF };

    // Without the registry, the decoder does not know the extension. It keeps it, and the
    // encoder writes it again as it was.
    var reader: std.Io.Reader = .fixed(&bytes);
    var decoded: pb.Extendable = try .decode(&reader, testing.allocator);
    defer decoded.deinit(testing.allocator);
    try expectEncoded(&bytes, decoded);

    // With the registry, it validates the extension.
    var checked_reader: std.Io.Reader = .fixed(&bytes);
    try testing.expectError(
        error.InvalidInput,
        protobuf.decodeWithOptions(pb.Extendable, &checked_reader, testing.allocator, .{ .extensions = &registry }),
    );
    // end::registry-decode[]
}

test "the caller owns the value that get returns" {
    // tag::owned[]
    var msg: pb.Extendable = .{};
    defer msg.deinit(testing.allocator);
    try pb.text.set(&msg, testing.allocator, "hello");

    var text = try pb.text.get(msg, testing.allocator);
    defer pb.text.deinitValue(&text, testing.allocator);
    try testing.expectEqualStrings("hello", text.?);
    // end::owned[]
}

test "an extension set only holds well-formed records" {
    // tag::from-bytes[]
    // number (100) = 7
    var set = try protobuf.ExtensionSet.fromBytes(testing.allocator, &.{ 0xA0, 0x06, 0x07 });
    defer set.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, &.{ 0xA0, 0x06, 0x07 }, set.bytes());

    // A tag without its value.
    try testing.expectError(error.InvalidInput, protobuf.ExtensionSet.fromBytes(testing.allocator, &.{0xA0}));
    // end::from-bytes[]
}

test "the StreamDecoder skips extensions" {
    // tag::stream[]
    // number (100) = 7, regular = 1
    var reader: std.Io.Reader = .fixed(&.{ 0xA0, 0x06, 0x07, 0x08, 0x01 });
    var decoder = pb.Extendable.StreamDecoder.init(&reader);

    try testing.expectEqual(1, (try decoder.next()).?.regular);
    try testing.expectEqual(null, try decoder.next());
    // end::stream[]
}
