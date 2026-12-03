//! Uses of JSON converters that must not compile, one per `case` (see the
//! compile-error steps of `build.zig`). The generated code gets its
//! converters from the options file; a direct call to `protobuf.json.encode`
//! passes its own `json_options`, which are checked the same way.
const std = @import("std");
const protobuf = @import("protobuf");
const json = protobuf.json;
const tests = @import("generated/tests/json_override.pb.zig");
const Hex = @import("Hex");
const case = @import("build_options").case;

comptime {
    if (std.mem.eql(u8, case, "missing_converter")) {
        _ = &encodeWith(.{});
    } else if (std.mem.eql(u8, case, "not_a_type")) {
        _ = &encodeWith(.{ .converters = .{ .hex = 5 } });
    } else if (std.mem.eql(u8, case, "no_decode")) {
        _ = &encodeWith(.{ .converters = .{ .hex = NoDecode } });
    } else if (std.mem.eql(u8, case, "wrong_param")) {
        _ = &encodeWith(.{ .converters = .{ .hex = WrongParam } });
    } else if (std.mem.eql(u8, case, "wrong_error")) {
        _ = &encodeWith(.{ .converters = .{ .hex = WrongError } });
    } else if (std.mem.eql(u8, case, "wrong_return")) {
        _ = &encodeWith(.{ .converters = .{ .hex = WrongReturn } });
    } else if (std.mem.eql(u8, case, "repeated")) {
        _ = &encodeLists;
    } else {
        @compileError("unknown case " ++ case);
    }
}

fn encodeWith(comptime json_options: anytype) fn (std.mem.Allocator) anyerror![]u8 {
    return struct {
        fn f(allocator: std.mem.Allocator) anyerror![]u8 {
            return json.encode(tests.Record{}, .{}, .{}, allocator, json_options);
        }
    }.f;
}

fn encodeLists(allocator: std.mem.Allocator) ![]const u8 {
    return (tests.Lists{}).jsonEncode(.{}, .{}, allocator);
}

const NoDecode = struct {
    pub const encode = Hex.encode;
};

const WrongParam = struct {
    pub const encode = Hex.encode;
    pub fn decode(comptime f: json.FieldContext, allocator: std.mem.Allocator, value: []const u8) std.json.ParseFromValueError!f.Value {
        _ = allocator;
        return value;
    }
};

const WrongError = struct {
    pub const encode = Hex.encode;
    pub fn decode(comptime f: json.FieldContext, allocator: std.mem.Allocator, value: std.json.Value) error{NotHex}!f.Value {
        _ = allocator;
        _ = value;
        return error.NotHex;
    }
};

const WrongReturn = struct {
    pub const encode = Hex.encode;
    pub fn decode(comptime f: json.FieldContext, allocator: std.mem.Allocator, value: std.json.Value) std.json.ParseFromValueError!u32 {
        _ = f;
        _ = allocator;
        _ = value;
        return 0;
    }
};
