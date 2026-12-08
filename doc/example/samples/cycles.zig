//! The samples of the page "Cycles" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
const protobuf = @import("protobuf");
const Node = @import("generated/cycles.pb.zig").Node;
const Leaf = @import("generated/cycles.pb.zig").Leaf;
// end::imports[]

test "a field of the type of its message is a pointer" {
    // tag::type[]
    try testing.expectEqual(?*Node, @FieldType(Node, "next"));
    // end::type[]
}

test "hasCycle finds a cycle" {
    // tag::has-cycle[]
    // deinit frees the messages that the pointer fields point to: create them with its allocator.
    const a = try testing.allocator.create(Node);
    a.* = .{ .id = 1 };
    const b = try testing.allocator.create(Node);
    b.* = .{ .id = 2 };
    a.next = b;
    b.next = a;
    try testing.expect(try protobuf.hasCycle(a, testing.allocator));

    // Break the cycle before deinit, encode or dupe.
    b.next = null;
    try testing.expect(!try protobuf.hasCycle(a, testing.allocator));

    // Frees b, then a itself.
    a.deinit(testing.allocator);
    testing.allocator.destroy(a);
    // end::has-cycle[]
}

test "a decoded message has no cycle" {
    // tag::decoded[]
    // id = 1, next = { id = 2 }
    var reader: std.Io.Reader = .fixed(&.{ 0x08, 0x01, 0x12, 0x02, 0x08, 0x02 });
    var node: Node = try .decode(&reader, testing.allocator);
    defer node.deinit(testing.allocator);

    try testing.expectEqual(2, node.next.?.id);
    try testing.expect(!try protobuf.hasCycle(&node, testing.allocator));
    // end::decoded[]
}

// tag::guard[]
/// Encodes the node, unless it leads back to itself.
fn encodeChecked(node: *const Node, writer: *std.Io.Writer, allocator: std.mem.Allocator) !void {
    if (try protobuf.hasCycle(node, allocator)) return error.CyclicMessage;
    try node.encode(writer, allocator);
}
// end::guard[]

test "check for a cycle before encoding" {
    // tag::guard-use[]
    var a: Node = .{ .id = 1 };
    a.next = &a;

    var writer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer writer.deinit();
    try testing.expectError(error.CyclicMessage, encodeChecked(&a, &writer.writer, testing.allocator));

    // A message, or a pointer to it.
    try testing.expect(try protobuf.hasCycle(a, testing.allocator));
    // end::guard-use[]
}

test "a message type that cannot hold a cycle" {
    // tag::compile-time[]
    const leaf: Leaf = .{ .id = 1 };

    // Leaf has no pointer: the result is false at compile time, and the branch is not compiled.
    if (try protobuf.hasCycle(&leaf, testing.allocator)) @compileError("Leaf cannot hold a cycle");
    // end::compile-time[]
}
