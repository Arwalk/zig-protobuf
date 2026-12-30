//! A sample of the page "Compile time" of the documentation, which must not compile: see build.zig.

const std = @import("std");
const Hello = @import("comptime_sample").Hello;

// name = "zig"
const hello_bytes = [_]u8{ 0x0A, 0x03, 'z', 'i', 'g' };

// tag::error[]
const hello: Hello = decoded: {
    var buffer: [64]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buffer);
    var reader: std.Io.Reader = .fixed(&hello_bytes);
    // Does not compile: the name of the message points into `buffer`.
    break :decoded Hello.decode(&reader, fba.allocator()) catch |err|
        @compileError("cannot decode: " ++ @errorName(err));
};
// end::error[]

comptime {
    _ = hello;
}
