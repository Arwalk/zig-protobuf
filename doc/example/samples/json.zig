//! The samples of the page "JSON" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
const protobuf = @import("protobuf");
const pb = @import("generated/json.pb.zig");
const google_protobuf = @import("generated/google/protobuf.pb.zig");
// end::imports[]

test "encode a message to JSON" {
    // tag::encode[]
    var event: pb.Event = .{ .event_name = "launch", .big = 1 << 40, .color = .RED };
    defer event.counts.deinit(testing.allocator);
    try event.counts.append(testing.allocator, .{ .key = "a", .value = 1 });

    const json = try event.jsonEncode(.{}, .{}, testing.allocator);
    defer testing.allocator.free(json);

    // Field names in lowerCamelCase, a 64-bit integer as a string, an enum by its name, and a map
    // as an object.
    try testing.expectEqualStrings(
        \\{"eventName":"launch","big":"1099511627776","color":"RED","counts":{"a":1}}
    , json);
    // end::encode[]
}

test "decode a message from JSON" {
    // tag::decode[]
    const json =
        \\{"eventName":"launch","big":1099511627776,"color":"RED","counts":{"a":1}}
    ;
    const parsed = try pb.Event.jsonDecode(json, .{}, testing.allocator);
    defer parsed.deinit();
    const event = parsed.value;

    try testing.expectEqualStrings("launch", event.event_name);
    // A 64-bit integer may also be a number.
    try testing.expectEqual(1 << 40, event.big);
    try testing.expectEqual(.RED, event.color);
    try testing.expectEqualStrings("a", event.counts.items[0].key);
    try testing.expectEqual(1, event.counts.items[0].value);
    // end::decode[]
}

test "unknown fields in JSON" {
    // tag::unknown[]
    const json =
        \\{"eventName":"launch","unknownField":1}
    ;
    try testing.expectError(error.UnknownField, pb.Event.jsonDecode(json, .{}, testing.allocator));

    const parsed = try pb.Event.jsonDecode(json, .{ .ignore_unknown_fields = true }, testing.allocator);
    defer parsed.deinit();
    try testing.expectEqualStrings("launch", parsed.value.event_name);
    // end::unknown[]
}

test "the well-known types have their own JSON form" {
    // tag::wkt[]
    // The Struct, the JSON and the parsed message are allocated in an arena, freed at once.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var extra: google_protobuf.Struct = .{};
    try extra.fields.append(allocator, .{ .key = "k", .value = .{ .kind = .{ .string_value = "v" } } });
    const event: pb.Event = .{
        .at = .{ .seconds = 1, .nanos = 5_000_000 },
        .took = .{ .seconds = 1, .nanos = 500_000_000 },
        .maybe = .{ .value = 7 },
        .extra = extra,
    };

    const json = try event.jsonEncode(.{}, .{}, allocator);
    // Timestamp and Duration are strings, a wrapper is its value, and a Struct is a JSON object.
    try testing.expectEqualStrings(
        \\{"at":"1970-01-01T00:00:01.005Z","took":"1.500s","maybe":7,"extra":{"k":"v"}}
    , json);

    const parsed = try pb.Event.jsonDecode(json, .{}, allocator);
    try testing.expectEqual(5_000_000, parsed.value.at.?.nanos);
    try testing.expectEqual(7, parsed.value.maybe.?.value);
    // end::wkt[]
}

// tag::any-resolver[]
const event_url = "type.googleapis.com/json.Event";

/// Converts the JSON object of an `Any` that holds an `Event` to the encoded `Event`.
fn anyFromJson(
    type_url: []const u8,
    object: std.json.ObjectMap,
    allocator: std.mem.Allocator,
    options: protobuf.DecodeOptions,
) anyerror![]const u8 {
    if (!std.mem.eql(u8, type_url, event_url)) return error.UnknownType;

    // The object has the fields of the Event, and "@type".
    var fields = try object.clone(allocator);
    defer fields.deinit(allocator);
    _ = fields.swapRemove("@type");
    const json = try std.json.Stringify.valueAlloc(allocator, std.json.Value{ .object = fields }, .{});
    defer allocator.free(json);

    const parsed = try protobuf.json.decodeWithOptions(pb.Event, json, .{}, options, allocator);
    defer parsed.deinit();
    var writer: std.Io.Writer.Allocating = .init(allocator);
    errdefer writer.deinit();
    try parsed.value.encode(&writer.writer, allocator);
    return writer.toOwnedSlice();
}

/// Converts an encoded `Event` to the JSON fields of its `Any`. The output is not freed: the
/// allocator is an arena.
fn anyToJson(type_url: []const u8, bytes: []const u8, allocator: std.mem.Allocator) anyerror!protobuf.wkt.AnyJsonOutput {
    if (!std.mem.eql(u8, type_url, event_url)) return error.UnknownType;

    var reader: std.Io.Reader = .fixed(bytes);
    var event: pb.Event = try .decode(&reader, allocator);
    defer event.deinit(allocator);
    const json = try event.jsonEncode(.{}, .{}, allocator);
    const value = try std.json.parseFromSliceLeaky(std.json.Value, allocator, json, .{});
    return .{ .message = value.object };
}
// end::any-resolver[]

test "an Any in JSON, through a resolver" {
    // tag::any[]
    // to_json allocates with the allocator of jsonEncode, and the library never frees it: use an
    // arena.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // The resolver is a global variable: set it, and put the previous one back.
    const previous = protobuf.wkt.any_json_resolver;
    defer protobuf.wkt.any_json_resolver = previous;
    protobuf.wkt.any_json_resolver = .{ .from_json = &anyFromJson, .to_json = &anyToJson };

    // An Any that holds an encoded Event.
    const inner: pb.Event = .{ .event_name = "x" };
    var writer: std.Io.Writer.Allocating = .init(allocator);
    try inner.encode(&writer.writer, allocator);
    const event: pb.Event = .{ .payload = .{ .type_url = event_url, .value = writer.written() } };

    const json = try event.jsonEncode(.{}, .{}, allocator);
    try testing.expectEqualStrings(
        \\{"payload":{"@type":"type.googleapis.com/json.Event","eventName":"x"}}
    , json);

    const parsed = try pb.Event.jsonDecode(json, .{}, allocator);
    var reader: std.Io.Reader = .fixed(parsed.value.payload.?.value);
    const decoded: pb.Event = try .decode(&reader, allocator);
    try testing.expectEqualStrings("x", decoded.event_name);
    // end::any[]
}

test "the JSON form of a oneof" {
    // tag::oneof[]
    const event: pb.Event = .{ .target = .{ .url = "x" } };

    // By default, the active field is wrapped in an object named after the oneof.
    const wrapped = try event.jsonEncode(.{}, .{}, testing.allocator);
    defer testing.allocator.free(wrapped);
    try testing.expectEqualStrings(
        \\{"target":{"url":"x"}}
    , wrapped);

    // The protobuf JSON format writes it as a field of the message.
    const flat = try event.jsonEncode(.{}, .{ .emit_oneof_field_name = false }, testing.allocator);
    defer testing.allocator.free(flat);
    try testing.expectEqualStrings(
        \\{"url":"x"}
    , flat);

    // The decoder reads both forms.
    for ([_][]const u8{ wrapped, flat }) |json| {
        const parsed = try pb.Event.jsonDecode(json, .{}, testing.allocator);
        defer parsed.deinit();
        try testing.expectEqualStrings("x", parsed.value.target.?.url);
    }
    // end::oneof[]
}

test "an Any without a resolver" {
    // tag::any-without[]
    try testing.expectEqual(null, protobuf.wkt.any_json_resolver);

    const event: pb.Event = .{ .payload = .{ .type_url = event_url, .value = &.{} } };
    // std.json reports every failure of its writer as error.OutOfMemory.
    try testing.expectError(error.OutOfMemory, event.jsonEncode(.{}, .{}, testing.allocator));

    const json =
        \\{"payload":{"@type":"type.googleapis.com/json.Event","eventName":"x"}}
    ;
    try testing.expectError(error.UnexpectedToken, pb.Event.jsonDecode(json, .{}, testing.allocator));
    // end::any-without[]
}
