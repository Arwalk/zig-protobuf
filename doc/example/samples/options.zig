//! The samples of the page "Options" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
const pb = @import("generated/options.pb.zig");
// The descriptors of protobuf, which the generator wrote with options.pb.zig.
const google_protobuf = @import("generated/google/protobuf.pb.zig");
// end::imports[]

test "standard options" {
    // tag::standard[]
    // DATA_SEARCH = 1 [deprecated = true]
    try testing.expectEqual(true, pb.Data._value_options.DATA_SEARCH.deprecated);

    // int32 old = 2 [deprecated = true]
    try testing.expectEqual(true, pb.Item._field_options.old.deprecated);
    // end::standard[]
}

test "custom options" {
    // tag::custom[]
    // DATA_DISPLAY = 2 [(display_name) = "Display"]
    const options = pb.Data._value_options.DATA_DISPLAY;
    try testing.expectEqualStrings("Display", options.@"options.display_name");
    // end::custom[]
}

test "the encoded options" {
    // tag::raw[]
    const raw = pb.Data._value_options.DATA_DISPLAY.@"#raw";

    var name = try pb.display_name.getFromBytes(raw, testing.allocator);
    defer pb.display_name.deinitValue(&name, testing.allocator);
    try testing.expectEqualStrings("Display", name.?);
    // end::raw[]
}

test "the encoded standard options" {
    // tag::raw-standard[]
    var reader: std.Io.Reader = .fixed(pb.Item._field_options.old.@"#raw");
    var options: google_protobuf.FieldOptions = try .decode(&reader, testing.allocator);
    defer options.deinit(testing.allocator);
    try testing.expectEqual(true, options.deprecated.?);
    // end::raw-standard[]
}

test "declarations without options" {
    // tag::without[]
    // Only the declarations that have options are listed.
    try testing.expect(!@hasField(@TypeOf(pb.Item._field_options), "id"));
    try testing.expect(!@hasField(@TypeOf(pb.Data._value_options), "DATA_UNSPECIFIED"));
    // end::without[]
}
