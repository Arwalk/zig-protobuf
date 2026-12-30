//! A sample of the page "Compile time" of the documentation, which must not compile: see build.zig.

const std = @import("std");
const Ports = @import("comptime_sample").Ports;

// ports = [80, 443]
const ports_bytes = [_]u8{ 0x0A, 0x03, 0x50, 0xBB, 0x03 };

// tag::error[]
const port_count = decoded: {
    var buffer: [64]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buffer);
    var reader: std.Io.Reader = .fixed(&ports_bytes);
    // Does not compile: the list of u32 needs an alignment.
    const ports = Ports.decode(&reader, fba.allocator()) catch |err|
        @compileError("cannot decode: " ++ @errorName(err));
    break :decoded ports.ports.items.len;
};
// end::error[]

comptime {
    _ = port_count;
}
