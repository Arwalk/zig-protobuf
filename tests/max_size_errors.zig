//! Uses of `maxEncodedSize` that must not compile, one per `case` (see the
//! compile-error steps of `build.zig`).
const std = @import("std");
const protobuf = @import("protobuf");
const case = @import("build_options").case;

comptime {
    if (std.mem.eql(u8, case, "size_of_infinite")) {
        _ = [protobuf.maxEncodedSize(protobuf.wkt.Any).size]u8;
    } else if (std.mem.eql(u8, case, "not_a_message")) {
        _ = protobuf.maxEncodedSize(u32);
    } else if (std.mem.eql(u8, case, "pointer")) {
        _ = protobuf.maxEncodedSize(*protobuf.wkt.Timestamp);
    } else if (std.mem.eql(u8, case, "encode_no_alloc_infinite")) {
        _ = &encodeAny;
    } else {
        @compileError("unknown case " ++ case);
    }
}

fn encodeAny(writer: *std.Io.Writer) !void {
    try protobuf.encodeNoAlloc(writer, protobuf.wkt.Any{});
}
