//! The samples of the page "Memory" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
const Book = @import("generated/memory.pb.zig").Book;
// end::imports[]

// tag::bytes[]
// title = "Zig", tags = ["a", "b"], sequel = { title = "Zag" }
const encoded = [_]u8{
    0x0A, 0x03, 'Z', 'i', 'g', //
    0x12, 0x01, 'a',  0x12, 0x01, 'b', //
    0x1A, 0x05, 0x0A, 0x03, 'Z',  'a',
    'g',
};
// end::bytes[]

test "decode allocates, deinit frees" {
    // tag::decode-deinit[]
    var reader: std.Io.Reader = .fixed(&encoded);
    var book: Book = try .decode(&reader, testing.allocator);
    // Frees the title, the tags, the list of the tags, and the sequel with all that it holds.
    defer book.deinit(testing.allocator);

    try testing.expectEqualStrings("Zig", book.title);
    try testing.expectEqual(2, book.tags.items.len);
    try testing.expectEqualStrings("Zag", book.sequel.?.title);
    // end::decode-deinit[]
}

test "a decoded message owns its strings" {
    // tag::owned[]
    // The input is a buffer that the program frees before it uses the message.
    const input = try testing.allocator.dupe(u8, &encoded);
    var reader: std.Io.Reader = .fixed(input);
    var book: Book = try .decode(&reader, testing.allocator);
    defer book.deinit(testing.allocator);
    testing.allocator.free(input);

    // The decoder copied the strings: they are still there.
    try testing.expectEqualStrings("Zig", book.title);
    try testing.expectEqualStrings("b", book.tags.items[1]);
    // end::owned[]
}

test "a message built from literals" {
    // tag::literal[]
    // The strings are literals, and the sequel is on the stack: do not call deinit on this book.
    var sequel: Book = .{ .title = "Zag" };
    const book: Book = .{ .title = "Zig", .sequel = &sequel };

    var writer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer writer.deinit();
    try book.encode(&writer.writer, testing.allocator);
    // end::literal[]

    // tag::dupe[]
    // dupe copies the whole message with the allocator: the copy can be freed with deinit.
    var copy = try book.dupe(testing.allocator);
    defer copy.deinit(testing.allocator);
    try testing.expectEqualStrings("Zag", copy.sequel.?.title);
    // end::dupe[]
}

test "encode only allocates temporary memory" {
    // tag::encode[]
    var reader: std.Io.Reader = .fixed(&encoded);
    var book: Book = try .decode(&reader, testing.allocator);
    defer book.deinit(testing.allocator);

    // The buffer of the output is the only memory left after encode: testing.allocator would
    // report anything else as a leak.
    var writer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer writer.deinit();
    try book.encode(&writer.writer, testing.allocator);
    try testing.expectEqualSlices(u8, &encoded, writer.written());
    // end::encode[]
}

test "decode many messages into an arena" {
    // tag::arena[]
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    // Frees all the books at once: no deinit for each of them.
    defer arena.deinit();

    var books: [3]Book = undefined;
    for (&books) |*book| {
        var reader: std.Io.Reader = .fixed(&encoded);
        book.* = try .decode(&reader, arena.allocator());
    }
    try testing.expectEqualStrings("Zag", books[2].sequel.?.title);
    // end::arena[]
}
