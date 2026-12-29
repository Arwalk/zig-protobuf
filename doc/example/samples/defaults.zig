//! The samples of the page "Default values" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
const Settings = @import("generated/defaults.pb.zig").Settings;
const Counter = @import("generated/implicit.pb.zig").Counter;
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

test "a field that is not set is null, and has its default value" {
    // tag::not-set[]
    const settings: Settings = .{ .id = 1, .kind = .HIGH };

    try testing.expectEqual(null, settings.retries);
    try testing.expectEqual(5, settings.retries orelse Settings.defaults.retries);
    try testing.expectEqualStrings("zig", settings.name orelse Settings.defaults.name);
    try testing.expectEqual(.HIGH, settings.level orelse Settings.defaults.level);
    // end::not-set[]
}

test "a field set to its default value" {
    // tag::set-default[]
    var settings: Settings = .{ .id = 1, .kind = .HIGH };
    settings.retries = Settings.defaults.retries;

    try testing.expectEqual(5, settings.retries.?);
    // The encoder writes it: retries = 5, id = 1, kind = HIGH
    try expectEncoded(&.{ 0x08, 0x05, 0x20, 0x01, 0x28, 0x02 }, settings);
    // end::set-default[]
}

test "the encoder writes a field that is set, also to its default value" {
    // tag::encode-set[]
    const settings: Settings = .{ .retries = 5, .id = 1, .kind = .HIGH };

    // retries = 5, id = 1, kind = HIGH
    try expectEncoded(&.{ 0x08, 0x05, 0x20, 0x01, 0x28, 0x02 }, settings);
    // end::encode-set[]
}

test "the encoder does not write a field that is not set" {
    // tag::encode-not-set[]
    const settings: Settings = .{ .id = 1, .kind = .HIGH };

    // id = 1, kind = HIGH: no retries
    try expectEncoded(&.{ 0x20, 0x01, 0x28, 0x02 }, settings);
    // end::encode-not-set[]
}

test "a decoded field that is not in the input is not set" {
    // tag::decode-missing[]
    // id = 1, kind = HIGH: no retries
    var reader: std.Io.Reader = .fixed(&.{ 0x20, 0x01, 0x28, 0x02 });
    var settings: Settings = try .decode(&reader, testing.allocator);
    defer settings.deinit(testing.allocator);

    try testing.expectEqual(null, settings.retries);
    try testing.expectEqual(5, settings.retries orelse Settings.defaults.retries);
    // end::decode-missing[]
}

test "the decoder gets the value that the sender set" {
    // tag::decode-set[]
    // retries = 5, id = 1, kind = HIGH
    var reader: std.Io.Reader = .fixed(&.{ 0x08, 0x05, 0x20, 0x01, 0x28, 0x02 });
    var settings: Settings = try .decode(&reader, testing.allocator);
    defer settings.deinit(testing.allocator);
    try testing.expectEqual(5, settings.retries.?);

    // retries = 7, id = 1, kind = HIGH
    var other_reader: std.Io.Reader = .fixed(&.{ 0x08, 0x07, 0x20, 0x01, 0x28, 0x02 });
    var other: Settings = try .decode(&other_reader, testing.allocator);
    defer other.deinit(testing.allocator);
    try testing.expectEqual(7, other.retries.?);
    // end::decode-set[]
}

test "the encoder always writes a required field" {
    // tag::required[]
    const settings: Settings = .{ .id = 0, .kind = .LOW };

    // id = 0, kind = LOW
    try expectEncoded(&.{ 0x20, 0x00, 0x28, 0x01 }, settings);
    // end::required[]
}

test "the encoder does not write the zero value of a field with implicit presence" {
    // tag::implicit[]
    try testing.expectEqual(0, (Counter{}).count);
    try expectEncoded(&.{}, Counter{});
    try expectEncoded(&.{}, Counter{ .count = 0 });

    // count = 3
    try expectEncoded(&.{ 0x08, 0x03 }, Counter{ .count = 3 });
    // end::implicit[]
}

test "a required field that is not in the input gets its default value" {
    // tag::closed-enum[]
    // id = 1: no kind
    var reader: std.Io.Reader = .fixed(&.{ 0x20, 0x01 });
    var settings: Settings = try .decode(&reader, testing.allocator);
    defer settings.deinit(testing.allocator);

    // LOW = 1, the first value of Level, not 0.
    try testing.expectEqual(.LOW, settings.kind);
    // end::closed-enum[]
}
