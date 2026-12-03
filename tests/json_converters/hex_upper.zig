//! The JSON converter of json_override_lib.proto, imported as "HexUpper":
//! bytes as uppercase hex. Decoding rejects lowercase, so that a test can
//! tell it from the converter of json_override.proto.
const std = @import("std");
const protobuf = @import("protobuf");

pub fn encode(comptime f: protobuf.json.FieldContext, value: f.Value, jws: *std.json.Stringify) std.json.Stringify.Error!void {
    if (f.Value != []const u8) @compileError("hex upper: bytes only, not " ++ @typeName(f.Message) ++ "." ++ f.field_name);
    try jws.beginWriteRaw();
    try jws.writer.writeByte('"');
    for (value) |byte| {
        const digits = std.fmt.hex(byte);
        try jws.writer.writeAll(&.{ std.ascii.toUpper(digits[0]), std.ascii.toUpper(digits[1]) });
    }
    try jws.writer.writeByte('"');
    jws.endWriteRaw();
}

pub fn decode(comptime f: protobuf.json.FieldContext, allocator: std.mem.Allocator, value: std.json.Value) std.json.ParseFromValueError!f.Value {
    if (f.Value != []const u8) @compileError("hex upper: bytes only, not " ++ @typeName(f.Message) ++ "." ++ f.field_name);
    const text = switch (value) {
        .string => |s| s,
        else => return error.UnexpectedToken,
    };
    if (text.len % 2 != 0) return error.UnexpectedToken;
    for (text) |c| if (std.ascii.isLower(c)) return error.UnexpectedToken;
    const bytes = try allocator.alloc(u8, text.len / 2);
    _ = std.fmt.hexToBytes(bytes, text) catch return error.UnexpectedToken;
    return bytes;
}
