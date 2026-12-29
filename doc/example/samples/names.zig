//! The samples of the page "Generated names" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
const Result = @import("generated/names.pb.zig").Result;
// end::imports[]

test "names that are Zig keywords are quoted" {
    // tag::keyword[]
    const result: Result = .{ .status = .@"error", .@"const" = 2 };

    var writer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer writer.deinit();
    try result.encode(&writer.writer, testing.allocator);

    // status = error (1), const = 2
    try testing.expectEqualSlices(u8, &.{ 0x08, 0x01, 0x10, 0x02 }, writer.written());
    // end::keyword[]
}
