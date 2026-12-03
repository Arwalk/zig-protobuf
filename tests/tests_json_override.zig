//! Fields whose JSON is written and read by a converter module. The options
//! file of the generator (tests/protos_for_test/json_override.options)
//! declares the converter, `json_converter hex=Hex`, and the fields that use
//! it, `json_override=hex`. The generated file holds them in its
//! `json_options`, which its methods give to `protobuf.json`: the normal
//! JSON calls use them, with no extra argument.
const std = @import("std");
const testing = std.testing;
const protobuf = @import("protobuf");
const tests = @import("./generated/tests/json_override.pb.zig");
const lib = @import("./generated/tests/json_override_lib.pb.zig");

test "json_override: the options file reaches the field descriptors" {
    try testing.expectEqualStrings("hex", tests.Record._desc_table.id.options.json_override.?);
    try testing.expectEqualStrings("hex", tests.Inner._desc_table.digest.options.json_override.?);
    try testing.expectEqual(null, tests.Record._desc_table.raw.options.json_override);
}

test "json_override: each generated file imports the converters of its own fields" {
    // json_override.options gives the key hex the module "Hex", the options
    // file of the library gives it "HexUpper".
    const converters = @TypeOf(tests.Record._json_options.converters);
    try testing.expectEqual(1, @typeInfo(converters).@"struct".field_names.len);
    try testing.expect(tests.Record._json_options.converters.hex == @import("Hex"));
    try testing.expect(lib.Digest._json_options.converters.hex == @import("HexUpper"));
    // Messages without converted fields declare none.
    try testing.expect(!@hasDecl(lib.Plain, "_json_options"));
}

const record: tests.Record = .{
    .id = "\x00\xff\x10",
    .mask = 0xdeadbeef,
    .tag = "",
    .name = "n",
    .raw = "\x01\x02",
    .inner = .{ .digest = "\xab\xcd" },
    .lib_digest = .{ .value = "\xab\xcd" },
};

const record_json =
    \\{"id":"00ff10","mask":"deadbeef","tag":"","name":"n","raw":"AQI=","inner":{"digest":"abcd"},"libDigest":{"value":"ABCD"}}
;

test "json_override: jsonEncode writes the fields with their converters, nested messages included" {
    const text = try record.jsonEncode(.{}, .{}, testing.allocator);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(record_json, text);
}

fn expectRecord(r: tests.Record) !void {
    try testing.expectEqualSlices(u8, record.id, r.id);
    try testing.expectEqual(record.mask, r.mask);
    try testing.expectEqualSlices(u8, "", r.tag.?);
    try testing.expectEqualStrings("n", r.name);
    try testing.expectEqualSlices(u8, record.raw, r.raw);
    try testing.expectEqualSlices(u8, record.inner.?.digest, r.inner.?.digest);
    try testing.expectEqualSlices(u8, record.lib_digest.?.value, r.lib_digest.?.value);
}

test "json_override: jsonDecode reads the fields with the converter" {
    const parsed = try tests.Record.jsonDecode(record_json, .{}, testing.allocator);
    defer parsed.deinit();
    try expectRecord(parsed.value);
}

test "json_override: std.json alone decodes with the converter" {
    const parsed = try std.json.parseFromSlice(tests.Record, testing.allocator, record_json, .{});
    defer parsed.deinit();
    try expectRecord(parsed.value);
}

test "json_override: decode with options (extensions, recursion limit) keeps the converter" {
    const parsed = try protobuf.json.decodeWithOptions(tests.Record, record_json, .{}, .{ .recursion_limit = 10 }, testing.allocator);
    defer parsed.deinit();
    try expectRecord(parsed.value);
}

test "json_override: defaults are not written, null reads as the default" {
    const text = try (tests.Record{}).jsonEncode(.{}, .{}, testing.allocator);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("{}", text);

    const parsed = try tests.Record.jsonDecode(
        \\{"id":null,"mask":null,"tag":null}
    , .{}, testing.allocator);
    defer parsed.deinit();
    try testing.expectEqualSlices(u8, "", parsed.value.id);
    try testing.expectEqual(0, parsed.value.mask);
    try testing.expectEqual(null, parsed.value.tag);
}

test "json_override: a nested message of the library is decoded with its own converter" {
    // HexUpper rejects lowercase: the converter of json_override.proto
    // would accept it.
    try testing.expectError(error.UnexpectedToken, tests.Record.jsonDecode(
        \\{"libDigest":{"value":"abcd"}}
    , .{}, testing.allocator));
    const parsed = try tests.Record.jsonDecode(
        \\{"libDigest":{"value":"ABCD"}}
    , .{}, testing.allocator);
    defer parsed.deinit();
    try testing.expectEqualSlices(u8, "\xab\xcd", parsed.value.lib_digest.?.value);
}

test "json_override: the library's message alone uses its converter" {
    const digest: lib.Digest = .{ .value = "\x01\xef" };
    const text = try digest.jsonEncode(.{}, .{}, testing.allocator);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(
        \\{"value":"01EF"}
    , text);
}

test "json_override: a value the converter rejects fails the decode" {
    try testing.expectError(error.UnexpectedToken, tests.Record.jsonDecode(
        \\{"id":"zz"}
    , .{}, testing.allocator));
    try testing.expectError(error.UnexpectedToken, tests.Record.jsonDecode(
        \\{"id":12}
    , .{}, testing.allocator));
}
