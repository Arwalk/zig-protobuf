//! `maxEncodedSize` of every generated message that has a limit is what the
//! fullest value of the message encodes to.
const std = @import("std");
const testing = std.testing;
const protobuf = @import("protobuf");

const generated = .{
    @import("./generated/google/protobuf.pb.zig"),
    @import("./generated/graphics.pb.zig"),
    @import("./generated/jspb/test.pb.zig"),
    @import("./generated/oneofselfref.pb.zig"),
    @import("./generated/opentelemetry/proto/common/v1.pb.zig"),
    @import("./generated/opentelemetry/proto/logs/v1.pb.zig"),
    @import("./generated/opentelemetry/proto/metrics/v1.pb.zig"),
    @import("./generated/opentelemetry/proto/resource/v1.pb.zig"),
    @import("./generated/protobuf_test_messages/proto3.pb.zig"),
    @import("./generated/selfref.pb.zig"),
    @import("./generated/some/really/long/name/which/does/not/really/make/any/sense/but/sometimes/we/still/see/stuff/like/this.pb.zig"),
    @import("./generated/test.pb.zig"),
    @import("./generated/tests.pb.zig"),
    @import("./generated/tests/editions.pb.zig"),
    @import("./generated/tests/editions2026.pb.zig"),
    @import("./generated/tests/extensions.pb.zig"),
    @import("./generated/tests/extensions/editions.pb.zig"),
    @import("./generated/tests/keywords.pb.zig"),
    @import("./generated/tests/longs.pb.zig"),
    @import("./generated/tests/merge.pb.zig"),
    @import("./generated/tests/oneof.pb.zig"),
    @import("./generated/tests/options.pb.zig"),
    @import("./generated/tests/service.pb.zig"),
    @import("./generated/unittest.pb.zig"),
    @import("./generated/upstream/google/protobuf.pb.zig"),
    @import("./generated/upstream/ported/options2024.pb.zig"),
    @import("./generated/upstream/ported_options.pb.zig"),
    @import("./generated/upstream/proto2_unittest.pb.zig"),
    @import("./generated/upstream/proto2_unittest_import_option.pb.zig"),
    @import("./generated/upstream/proto2_unittest_unlinked.pb.zig"),
    @import("./generated/vector_tile.pb.zig"),
};

const googleads = .{
    @import("./.generated/googleads/google/ads/googleads/v26/common.pb.zig"),
    @import("./.generated/googleads/google/ads/googleads/v26/enums.pb.zig"),
    @import("./.generated/googleads/google/ads/googleads/v26/errors.pb.zig"),
    @import("./.generated/googleads/google/ads/googleads/v26/resources.pb.zig"),
    @import("./.generated/googleads/google/ads/googleads/v26/services.pb.zig"),
    @import("./.generated/googleads/google/protobuf.pb.zig"),
};

/// The message types declared in `files` and in the messages they declare,
/// each once.
fn messagesIn(comptime files: anytype) []const type {
    comptime {
        @setEvalBranchQuota(50_000_000);
        var found: []const type = &.{};
        for (files) |File| found = collect(File, found);
        return found;
    }
}

fn collect(comptime Container: type, comptime found: []const type) []const type {
    comptime {
        var result = found;
        for (@typeInfo(Container).@"struct".decl_names) |name| {
            if (std.mem.eql(u8, name, "StreamDecoder")) continue;
            if (@TypeOf(@field(Container, name)) != type) continue;
            const T = @field(Container, name);
            if (@typeInfo(T) != .@"struct" or !@hasDecl(T, "_desc_table")) continue;
            if (std.mem.indexOfScalar(type, result, T) != null) continue;
            result = collect(T, result ++ .{T});
        }
        return result;
    }
}

/// Whether `T` is a well-known type of `protobuf.wkt`, which the bindings
/// of `google/protobuf` alias.
fn isWellKnown(comptime T: type) bool {
    return std.mem.startsWith(u8, @typeName(T), "wkt.");
}

/// Encodes the fullest value of each message of `types` that has a limit,
/// and checks its length. Returns the number of messages with a limit, those
/// of `protobuf.wkt` apart, and the largest limit.
fn checkAll(comptime types: []const type) !struct { bounded: usize, bounded_wkt: usize, largest: usize } {
    @setEvalBranchQuota(10_000_000);
    var bounded: usize = 0;
    var bounded_wkt: usize = 0;
    var largest: usize = 0;
    inline for (types) |T| {
        const max = comptime protobuf.maxEncodedSize(T);
        if (comptime max == .infinite) continue;
        const msg = try fullest(T);
        const len = try encodedLen(msg);
        testing.expectEqual(max.size, len) catch |err| {
            std.debug.print("{s}: maxEncodedSize {d}, fullest value {d} bytes\n", .{ @typeName(T), max.size, len });
            return err;
        };
        if (comptime isWellKnown(T)) bounded_wkt += 1 else bounded += 1;
        largest = @max(largest, max.size);
    }
    return .{ .bounded = bounded, .bounded_wkt = bounded_wkt, .largest = largest };
}

test "maxEncodedSize: the fullest value of each message of tests/generated" {
    const types = comptime messagesIn(generated);
    comptime var own = 0;
    inline for (types) |T| {
        if (comptime !isWellKnown(T)) own += 1;
    }
    const result = try checkAll(types);
    // Map entries included.
    try testing.expectEqual(386, own);
    try testing.expectEqual(129, result.bounded);
    try testing.expectEqual(406, result.largest);
    // The 17 well-known types that the bindings alias, 9 with a limit.
    try testing.expectEqual(17, types.len - own);
    try testing.expectEqual(9, result.bounded_wkt);
}

test "maxEncodedSize: the fullest value of each message of Google Ads" {
    const types = comptime messagesIn(googleads);
    const result = try checkAll(types);
    try testing.expect(result.bounded > 0);
}

fn encodedLen(msg: anytype) !usize {
    var w: std.Io.Writer.Allocating = .init(testing.allocator);
    defer w.deinit();
    try protobuf.encode(&w.writer, testing.allocator, msg);
    return w.written().len;
}

/// The value of the bounded message `T` with the longest encoding: every
/// optional set, the least signed and the greatest unsigned integers, the
/// longest value of a closed enum, -1 for an open one, and the oneof member
/// that encodes the longest, measured with `encode`.
fn fullest(comptime T: type) !T {
    // Required fields have no default: every field is set below.
    var msg: T = undefined;
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names) |name| {
        if (comptime !@hasField(@TypeOf(T._desc_table), name)) @compileError(@typeName(T) ++ "." ++ name ++ " has no descriptor");
        const desc: protobuf.FieldDescriptor = @field(T._desc_table, name);
        if (comptime desc.ftype == .oneof) {
            @field(msg, name) = null;
            continue;
        }
        @field(msg, name) = try fullestValue(desc, @FieldType(T, name));
    }
    inline for (info.field_names) |name| {
        if (comptime !@hasField(@TypeOf(T._desc_table), name)) continue;
        const desc: protobuf.FieldDescriptor = @field(T._desc_table, name);
        switch (comptime desc.ftype) {
            .oneof => |OneOf| {
                const U = @typeInfo(@FieldType(T, name)).optional.child;
                var best: usize = 0;
                var best_msg = msg;
                inline for (@typeInfo(@TypeOf(OneOf._desc_table)).@"struct".field_names) |member| {
                    const value = try fullestValue(@field(OneOf._desc_table, member), @FieldType(U, member));
                    var candidate = msg;
                    @field(candidate, name) = @unionInit(U, member, value);
                    const len = try encodedLen(candidate);
                    if (len > best) {
                        best = len;
                        best_msg = candidate;
                    }
                }
                msg = best_msg;
            },
            else => {},
        }
    }
    return msg;
}

fn fullestValue(comptime desc: protobuf.FieldDescriptor, comptime F: type) !F {
    if (@typeInfo(F) == .optional) return try fullestValue(desc, @typeInfo(F).optional.child);
    return switch (comptime desc.ftype) {
        .scalar, .@"enum" => fullestScalar(F),
        .submessage => try fullest(F),
        else => @compileError("not a bounded field"),
    };
}

fn fullestScalar(comptime V: type) V {
    return switch (@typeInfo(V)) {
        .bool => true,
        .int => |i| if (i.signedness == .signed) std.math.minInt(V) else std.math.maxInt(V),
        .float => -1.0,
        .@"enum" => |e| if (e.mode == .nonexhaustive)
            @fromBackingInt(if (@typeInfo(e.tag_type).int.signedness == .signed) -1 else std.math.maxInt(e.tag_type))
        else
            comptime longestEnumValue(V),
        else => @compileError("not a scalar: " ++ @typeName(V)),
    };
}

/// The value of the closed enum `E` with the longest encoding.
fn longestEnumValue(comptime E: type) E {
    const values = @typeInfo(E).@"enum".field_values;
    @setEvalBranchQuota(1000 + 2 * values.len);
    var most = values[0];
    for (values) |v| {
        if (v < 0) return @fromBackingInt(v);
        most = @max(most, v);
    }
    return @fromBackingInt(most);
}
