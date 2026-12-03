//! A JSON converter module, imported as "Hex" by the generated code of
//! json_override.proto (see `json_converter hex=Hex` in its options file).
//! Writes bytes and unsigned integers as lowercase hex strings: one converter
//! for fields of several types, which switches on `f.Value`.
const std = @import("std");
const protobuf = @import("protobuf");

pub fn encode(comptime f: protobuf.json.FieldContext, value: f.Value, jws: *std.json.Stringify) std.json.Stringify.Error!void {
    switch (@typeInfo(f.Value)) {
        .pointer => {
            try jws.beginWriteRaw();
            try jws.writer.writeByte('"');
            for (value) |byte| try jws.writer.writeAll(&std.fmt.hex(byte));
            try jws.writer.writeByte('"');
            jws.endWriteRaw();
        },
        .int => try jws.print("\"{x}\"", .{value}),
        else => @compileError("hex: unsupported field " ++ @typeName(f.Message) ++ "." ++ f.field_name),
    }
}

pub fn decode(comptime f: protobuf.json.FieldContext, allocator: std.mem.Allocator, value: std.json.Value) std.json.ParseFromValueError!f.Value {
    const text = switch (value) {
        .string => |s| s,
        else => return error.UnexpectedToken,
    };
    switch (@typeInfo(f.Value)) {
        .pointer => {
            if (text.len % 2 != 0) return error.UnexpectedToken;
            const bytes = try allocator.alloc(u8, text.len / 2);
            _ = std.fmt.hexToBytes(bytes, text) catch return error.UnexpectedToken;
            return bytes;
        },
        .int => return std.fmt.parseInt(f.Value, text, 16),
        else => @compileError("hex: unsupported field " ++ @typeName(f.Message) ++ "." ++ f.field_name),
    }
}
