//! The most bytes that encoding a message can take, known at compile time.

const std = @import("std");

const protobuf = @import("protobuf.zig");
const FieldDescriptor = protobuf.FieldDescriptor;
const FieldType = protobuf.FieldType;
const evalBranchQuotaFor = protobuf.evalBranchQuotaFor;

/// The most bytes that encoding a message of some type can take.
pub const MaxEncodedSize = union(enum) {
    /// At most this number of bytes.
    size: usize,
    /// No limit, or one above `largest_size`.
    infinite,
};

/// The most bytes that a message may take: 2 GiB, or what a `usize` holds.
const largest_size = @min(std.math.maxInt(i32), std.math.maxInt(usize));

/// The most bytes that `encode` writes for a message of type `T`, whatever its
/// value. It is `.infinite` when a `T` can hold a string, bytes, a list, a
/// map, extensions, unknown fields or a message through a pointer, itself or in
/// the messages it holds. A recursive message holds one of its type through a
/// pointer or a list.
///
/// Other encoders may write more bytes for the same message, and a newer
/// schema has another limit: do not size a buffer for what a peer sends with
/// it, and do not store it. It cannot be used in a default value or in a field
/// type of `T` or of a message that `T` holds.
pub inline fn maxEncodedSize(comptime T: type) MaxEncodedSize {
    // An inline call counts among the branches of its caller.
    @setEvalBranchQuota(comptime evalBranchQuotaFor(T));
    return comptime MaxSize(T).result;
}

/// The size of the messages of type `T`, in container-level constants: they are
/// computed once, whatever the number of messages that hold a `T`, and with a
/// count of branches of their own.
fn MaxSize(comptime T: type) type {
    if (@typeInfo(T) != .@"struct" or !@hasDecl(T, "_desc_table")) {
        @compileError("expected a message type, found " ++ @typeName(T));
    }
    return struct {
        /// The size; null: no limit.
        const value: ?comptime_int = value: {
            @setEvalBranchQuota(evalBranchQuotaFor(T));
            if (@hasField(T, "_extensions") or @hasField(T, "_unknown_fields")) break :value null;
            var size = 0;
            for (@typeInfo(T).@"struct".field_names) |name| {
                // As `encode` does.
                if (!@hasField(@TypeOf(T._desc_table), name)) continue;
                size += fieldSize(@field(T._desc_table, name), @FieldType(T, name)) orelse break :value null;
            }
            break :value if (size > largest_size) null else size;
        };

        const result: MaxEncodedSize = if (value) |size| .{ .size = size } else .infinite;
    };
}

/// The most bytes that a field or oneof member of type `F` takes, with its
/// tag; null: no limit.
fn fieldSize(comptime desc: FieldDescriptor, comptime F: type) ?comptime_int {
    switch (desc.ftype) {
        .scalar => |scalar| return tagSize(desc) + (scalarSize(scalar, Unwrapped(F)) orelse return null),
        .@"enum" => return tagSize(desc) + EnumSize(Unwrapped(F)).value,
        .submessage => {
            const Held = Unwrapped(F);
            // A message cannot hold itself by value, so a message that leads to
            // itself does so through a pointer or a list: stopping at both ends
            // the recursion.
            if (@typeInfo(Held) == .pointer) return null;
            const size = MaxSize(Held).value orelse return null;
            // A group has an end tag, and the other messages a length.
            return tagSize(desc) + size + if (desc.isDelimited()) tagSize(desc) else varintSize(size);
        },
        .oneof => |OneOf| {
            var most = 0;
            for (@typeInfo(@TypeOf(OneOf._desc_table)).@"struct".field_names) |member| {
                const size = fieldSize(@field(OneOf._desc_table, member), @FieldType(Unwrapped(F), member));
                most = @max(most, size orelse return null);
            }
            return most;
        },
        .repeated, .packed_repeated => return null,
    }
}

/// The most bytes that a scalar held in a `V` takes without its tag; null: no
/// limit. The width is that of `V`, as `writeFixed` and `writeAsVarint` do: the
/// field of a hand-written message may be wider than its descriptor.
fn scalarSize(scalar: FieldType.Scalar, comptime V: type) ?comptime_int {
    if (scalar.isSlice()) return null;
    if (scalar.isFixed()) return @bitSizeOf(V) / 8;
    return if (V == bool) 1 else varintSizeOf(V, scalar.isZigZag());
}

/// The most bytes that a value of the enum `E` takes without its tag. It is
/// apart as each container-level constant has its own count of branches.
fn EnumSize(comptime E: type) type {
    return struct {
        const value = value: {
            const info = @typeInfo(E).@"enum";
            // An open enum holds any value of its integer type.
            if (info.mode == .nonexhaustive) break :value varintSizeOf(info.tag_type, false);
            @setEvalBranchQuota(1000 + 2 * info.field_values.len);
            var most = 0;
            for (info.field_values) |v| {
                if (v < 0) break :value varintSize(std.math.maxInt(u64));
                most = @max(most, v);
            }
            break :value varintSize(most);
        };
    };
}

/// The most bytes that the varint of an `Int` takes.
fn varintSizeOf(comptime Int: type, zigzag: bool) comptime_int {
    const info = @typeInfo(Int).int;
    // A negative value is sign-extended to 64 bits, but for zigzag.
    if (info.signedness == .signed and !zigzag) return varintSize(std.math.maxInt(u64));
    return varintSize(std.math.maxInt(@Int(.unsigned, info.bits)));
}

/// The bytes of the varint `value`.
pub fn varintSize(comptime value: u64) comptime_int {
    return (@bitSizeOf(u64) - @clz(value | 1) + 6) / 7;
}

/// The bytes of the tag of a field.
fn tagSize(comptime desc: FieldDescriptor) comptime_int {
    return varintSize(desc.field_number.? << 3);
}

fn Unwrapped(comptime F: type) type {
    return switch (@typeInfo(F)) {
        .optional => |o| o.child,
        else => F,
    };
}

// Tests

const testing = std.testing;
const fd = protobuf.fd;
const fdf = protobuf.fdf;
const wkt = protobuf.wkt;

/// Checks that `T` has the limit `n`, and that its fullest value encodes to
/// exactly `n` bytes.
fn expectFullest(comptime T: type, comptime n: usize) !void {
    try testing.expectEqual(MaxEncodedSize{ .size = n }, maxEncodedSize(T));
    const msg = try fullest(T, testing.allocator);
    try testing.expectEqual(n, try encodedLen(msg));
}

fn expectSize(comptime T: type, comptime n: usize) !void {
    try testing.expectEqual(MaxEncodedSize{ .size = n }, maxEncodedSize(T));
}

fn expectInfinite(comptime T: type) !void {
    try testing.expectEqual(MaxEncodedSize.infinite, maxEncodedSize(T));
}

fn encodedLen(msg: anytype) !usize {
    var w: std.Io.Writer.Allocating = .init(testing.allocator);
    defer w.deinit();
    try protobuf.encode(&w.writer, testing.allocator, msg);
    return w.written().len;
}

/// The value of the bounded message `T` with the longest encoding: every
/// optional set, the least signed and the greatest unsigned integers, the
/// longest enum value, and the oneof member that encodes the longest,
/// measured with `encode`.
fn fullest(comptime T: type, gpa: std.mem.Allocator) !T {
    var msg: T = .{};
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names) |name| {
        if (comptime !@hasField(@TypeOf(T._desc_table), name)) continue;
        const desc: FieldDescriptor = @field(T._desc_table, name);
        if (comptime desc.ftype == .oneof) continue;
        @field(msg, name) = try fullestValue(desc, @FieldType(T, name), gpa);
    }
    inline for (info.field_names) |name| {
        if (comptime !@hasField(@TypeOf(T._desc_table), name)) continue;
        const desc: FieldDescriptor = @field(T._desc_table, name);
        switch (comptime desc.ftype) {
            .oneof => |OneOf| {
                const U = Unwrapped(@FieldType(T, name));
                var best: usize = 0;
                var best_msg = msg;
                inline for (@typeInfo(@TypeOf(OneOf._desc_table)).@"struct".field_names) |member| {
                    const value = try fullestValue(@field(OneOf._desc_table, member), @FieldType(U, member), gpa);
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

fn fullestValue(comptime desc: FieldDescriptor, comptime F: type, gpa: std.mem.Allocator) !F {
    if (@typeInfo(F) == .optional) return try fullestValue(desc, @typeInfo(F).optional.child, gpa);
    return switch (comptime desc.ftype) {
        .scalar, .@"enum" => fullestScalar(F),
        .submessage => try fullest(F, gpa),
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

/// A message holding one field of type `F`, described as `ftype`, numbered `number`.
fn One(comptime F: type, comptime number: u32, comptime ftype: FieldType) type {
    return struct {
        f: F = std.mem.zeroes(F),
        pub const _desc_table = .{ .f = fd(number, ftype) };
    };
}

/// A message holding an optional `C` at field 1.
fn In(comptime C: type) type {
    return struct {
        c: ?C = null,
        pub const _desc_table = .{ .c = fd(1, .submessage) };
    };
}

/// A message of exactly `n` bytes: 0 is empty; 2 to 4, a bool numbered 1, 16
/// or 2048; 5 to 7, a fixed32 with the same numbers; above, two groups at
/// fields 1 and 2 (4 bytes of tags) that share `n - 4`.
fn Sized(comptime n: usize) type {
    const numbers = [_]u32{ 1, 16, 2048 };
    if (n == 0) return struct {
        pub const _desc_table = .{};
    };
    if (n == 1) @compileError("no message has 1 byte");
    if (n <= 4) return struct {
        f: bool = false,
        pub const _desc_table = .{ .f = fd(numbers[n - 2], .{ .scalar = .bool }) };
    };
    if (n <= 7) return struct {
        f: u32 = 0,
        pub const _desc_table = .{ .f = fd(numbers[n - 5], .{ .scalar = .fixed32 }) };
    };
    const half = (n - 4) / 2;
    return struct {
        a: ?Sized(half) = null,
        b: ?Sized(n - 4 - half) = null,
        pub const _desc_table = .{
            .a = fdf(1, .submessage, .{ .message_encoding = .delimited }),
            .b = fdf(2, .submessage, .{ .message_encoding = .delimited }),
        };
    };
}

test "maxEncodedSize: each scalar kind" {
    try expectFullest(One(i32, 1, .{ .scalar = .int32 }), 11);
    try expectFullest(One(i64, 1, .{ .scalar = .int64 }), 11);
    try expectFullest(One(u32, 1, .{ .scalar = .uint32 }), 6);
    try expectFullest(One(u64, 1, .{ .scalar = .uint64 }), 11);
    try expectFullest(One(i32, 1, .{ .scalar = .sint32 }), 6);
    try expectFullest(One(i64, 1, .{ .scalar = .sint64 }), 11);
    try expectFullest(One(bool, 1, .{ .scalar = .bool }), 2);
    try expectFullest(One(f32, 1, .{ .scalar = .float }), 5);
    try expectFullest(One(f64, 1, .{ .scalar = .double }), 9);
    try expectFullest(One(u32, 1, .{ .scalar = .fixed32 }), 5);
    try expectFullest(One(u64, 1, .{ .scalar = .fixed64 }), 9);
    try expectFullest(One(i32, 1, .{ .scalar = .sfixed32 }), 5);
    try expectFullest(One(i64, 1, .{ .scalar = .sfixed64 }), 9);
}

test "maxEncodedSize: optional, required and implicit fields" {
    try expectFullest(One(?i32, 1, .{ .scalar = .int32 }), 11);
    try expectFullest(One(i32, 1, .{ .scalar = .int32 }), 11);
    try expectFullest(struct {
        f: i32 = 0,
        pub const _desc_table = .{ .f = fdf(1, .{ .scalar = .int32 }, .{ .legacy_required = true }) };
    }, 11);
}

test "maxEncodedSize: tags" {
    try expectFullest(One(bool, 15, .{ .scalar = .bool }), 2);
    try expectFullest(One(bool, 16, .{ .scalar = .bool }), 3);
    try expectFullest(One(bool, 2047, .{ .scalar = .bool }), 3);
    try expectFullest(One(bool, 2048, .{ .scalar = .bool }), 4);
    try expectFullest(One(bool, 262143, .{ .scalar = .bool }), 4);
    try expectFullest(One(bool, 262144, .{ .scalar = .bool }), 5);
    try expectFullest(One(bool, 33554431, .{ .scalar = .bool }), 5);
    try expectFullest(One(bool, 33554432, .{ .scalar = .bool }), 6);
    try expectFullest(One(bool, (1 << 29) - 1, .{ .scalar = .bool }), 6);
}

test "maxEncodedSize: length prefixes" {
    try expectFullest(Sized(0), 0);
    try expectFullest(Sized(127), 127);
    try expectFullest(In(Sized(0)), 2);
    try expectFullest(In(Sized(127)), 1 + 1 + 127);
    try expectFullest(In(Sized(128)), 1 + 2 + 128);
    try expectFullest(In(Sized(16383)), 1 + 2 + 16383);
    try expectFullest(In(Sized(16384)), 1 + 3 + 16384);
}

test "maxEncodedSize: a group has two tags and no length" {
    try expectFullest(struct {
        g: ?Sized(2) = null,
        pub const _desc_table = .{ .g = fdf(16, .submessage, .{ .message_encoding = .delimited }) };
    }, 2 + 2 + 2);
}

/// A message holding a oneof of the members `U`, described by `D`.
fn WithOneOf(comptime U: type, comptime D: type) type {
    return struct {
        o: ?U = null,
        pub const _desc_table = .{ .o = fd(null, .{ .oneof = D }) };
    };
}

test "maxEncodedSize: a oneof counts for its largest member" {
    const U = union(enum) {
        small: bool,
        large: u64,
        pub const _desc_table = .{
            .small = fd(1, .{ .scalar = .bool }),
            .large = fd(2, .{ .scalar = .fixed64 }),
        };
    };
    try expectFullest(WithOneOf(U, U), 9);
    // A smaller body with a wider tag.
    const W = union(enum) {
        wide_tag: bool,
        larger_body: u32,
        pub const _desc_table = .{
            .wide_tag = fd(33554432, .{ .scalar = .bool }),
            .larger_body = fd(1, .{ .scalar = .fixed32 }),
        };
    };
    try expectFullest(WithOneOf(W, W), 6);
    const S = union(enum) {
        number: i32,
        text: []const u8,
        pub const _desc_table = .{
            .number = fd(1, .{ .scalar = .int32 }),
            .text = fd(2, .{ .scalar = .string }),
        };
    };
    try expectInfinite(WithOneOf(S, S));
}

test "maxEncodedSize: oneof members have the types of the field's union" {
    const Narrow = union(enum) {
        a: u32,
        pub const _desc_table = .{ .a = fd(1, .{ .scalar = .uint32 }) };
    };
    const Wider = union(enum) { a: u64 };
    try expectFullest(WithOneOf(Wider, Narrow), 11);
}

test "maxEncodedSize: enums" {
    const Closed = enum(i32) { a = 0, b = 300 };
    try expectFullest(One(?Closed, 1, .@"enum"), 3);
    const Negative = enum(i32) { a = 0, n = -1 };
    try expectFullest(One(?Negative, 1, .@"enum"), 11);
    const Open = enum(i32) { a = 0, _ };
    try expectFullest(One(?Open, 1, .@"enum"), 11);
    const OpenByte = enum(u8) { a = 0, _ };
    try expectFullest(One(?OpenByte, 1, .@"enum"), 3);
    try expectFullest(One(?Many, 1, .@"enum"), 3);
}

/// A closed enum of 5,000 values, 0 to 4,999.
const Many = many: {
    @setEvalBranchQuota(10_000_000);
    var names: [5000][]const u8 = undefined;
    var values: [5000]i32 = undefined;
    for (0..5000) |i| {
        names[i] = std.fmt.comptimePrint("v{d}", .{i});
        values[i] = i;
    }
    const final_names = names;
    const final_values = values;
    break :many @Enum(i32, .exhaustive, &final_names, &final_values);
};

const Leaf = One(i32, 1, .{ .scalar = .int32 });

test "maxEncodedSize: what has no limit" {
    const causes = .{
        One([]const u8, 1, .{ .scalar = .string }),
        One([]const u8, 1, .{ .scalar = .bytes }),
        One(std.ArrayList(i32), 1, .{ .repeated = .{ .scalar = .int32 } }),
        One(std.ArrayList(i32), 1, .{ .packed_repeated = .{ .scalar = .int32 } }),
        One(std.ArrayList(Leaf), 1, .{ .repeated = .submessage }),
        One(?*Leaf, 1, .submessage),
        struct {
            v: i32 = 0,
            _extensions: protobuf.ExtensionSet = .empty,
            pub const _desc_table = .{ .v = fd(1, .{ .scalar = .int32 }) };
        },
        struct {
            v: i32 = 0,
            _unknown_fields: []const u8 = &.{},
            pub const _desc_table = .{ .v = fd(1, .{ .scalar = .int32 }) };
        },
        Level(28),
    };
    inline for (causes) |Cause| {
        try expectInfinite(Cause);
        try expectInfinite(In(Cause));
    }
}

test "maxEncodedSize: a map has no limit" {
    const Entry = struct {
        key: i32 = 0,
        value: i32 = 0,
        pub const _desc_table = .{
            .key = fd(1, .{ .scalar = .int32 }),
            .value = fd(2, .{ .scalar = .int32 }),
        };
    };
    try expectSize(Entry, 22);
    try expectInfinite(One(std.ArrayList(Entry), 1, .{ .repeated = .submessage }));
}

test "maxEncodedSize: only the fields that encode writes count" {
    // A field without a descriptor.
    try expectFullest(struct {
        v: bool = false,
        extra: u64 = 0,
        pub const _desc_table = .{ .v = fd(1, .{ .scalar = .bool }) };
    }, 2);
    // A descriptor without a field.
    try expectFullest(struct {
        v: bool = false,
        pub const _desc_table = .{
            .v = fd(1, .{ .scalar = .bool }),
            .ghost = fd(2, .{ .scalar = .fixed64 }),
        };
    }, 2);
}

/// Recursive types. Each set is apart, so that each test evaluates its types
/// first: the structs capture `set`, or Zig would merge the two sets.
fn Loops(comptime set: u8) type {
    return struct {
        const Self = struct {
            id: u8 = set,
            next: ?*Self = null,
            pub const _desc_table = .{ .next = fd(1, .submessage) };
        };
        const A = struct {
            id: u8 = set,
            b: ?*B = null,
            pub const _desc_table = .{ .b = fd(1, .submessage) };
        };
        const B = struct {
            id: u8 = set,
            a: ?A = null,
            pub const _desc_table = .{ .a = fd(1, .submessage) };
        };
        const X = struct {
            id: u8 = set,
            y: ?*Y = null,
            pub const _desc_table = .{ .y = fd(1, .submessage) };
        };
        const Y = struct {
            id: u8 = set,
            z: ?Z = null,
            pub const _desc_table = .{ .z = fd(1, .submessage) };
        };
        const Z = struct {
            id: u8 = set,
            x: ?X = null,
            pub const _desc_table = .{ .x = fd(1, .submessage) };
        };
        const ThroughOneOf = struct {
            id: u8 = set,
            o: ?U = null,
            const U = union(enum) {
                again: *ThroughOneOf,
                pub const _desc_table = .{ .again = fd(1, .submessage) };
            };
            pub const _desc_table = .{ .o = fd(null, .{ .oneof = U }) };
        };
        const ThroughList = struct {
            id: u8 = set,
            l: std.ArrayList(ThroughList) = .empty,
            pub const _desc_table = .{ .l = fd(1, .{ .repeated = .submessage }) };
        };
        const Outside = struct {
            id: u8 = set,
            loop: ?A = null,
            pub const _desc_table = .{ .loop = fd(1, .submessage) };
        };
        const all = .{ Self, A, B, X, Y, Z, ThroughOneOf, ThroughList, Outside };
    };
}

test "maxEncodedSize: recursive messages, in order" {
    const L = Loops(0);
    inline for (L.all) |T| try expectInfinite(T);
}

test "maxEncodedSize: recursive messages, in reverse order" {
    const L = Loops(1);
    comptime var i = L.all.len;
    inline while (i > 0) {
        i -= 1;
        try expectInfinite(L.all[i]);
    }
}

/// `n` levels that each hold two of the next one by value, over a leaf with
/// one `int32`. Never make a value of one.
fn Level(comptime n: usize) type {
    if (n == 0) return Leaf;
    return struct {
        a: ?Level(n - 1) = null,
        b: ?Level(n - 1) = null,
        pub const _desc_table = .{
            .a = fd(1, .submessage),
            .b = fd(2, .submessage),
        };
    };
}

test "maxEncodedSize: messages held twice" {
    try expectSize(Level(1), 26);
    try expectSize(Level(27), 2_030_175_228);
    try expectInfinite(Level(28));
}

test "maxEncodedSize: widths come from the Zig type of the field" {
    // Above the width of the descriptor.
    try expectFullest(One(u64, 1, .{ .scalar = .uint32 }), 11);
    try expectFullest(One(i64, 1, .{ .scalar = .sint32 }), 11);
    try expectFullest(One(i32, 1, .{ .scalar = .uint32 }), 11);
    try expectFullest(One(f64, 1, .{ .scalar = .float }), 9);
    try expectFullest(One(u64, 1, .{ .scalar = .fixed32 }), 9);
    try expectFullest(One(i64, 1, .{ .scalar = .fixed32 }), 9);
    try expectFullest(One(u64, 1, .{ .scalar = .bool }), 11);
    // Below it.
    try expectFullest(One(bool, 1, .{ .scalar = .uint64 }), 2);
    try expectFullest(One(u8, 1, .{ .scalar = .fixed32 }), 2);
    try expectFullest(One(u32, 1, .{ .scalar = .int32 }), 6);
    try expectFullest(One(u8, 1, .{ .scalar = .uint32 }), 3);
    try expectFullest(One(i8, 1, .{ .scalar = .int32 }), 11);
    try expectFullest(One(u32, 1, .{ .scalar = .uint64 }), 6);
    try expectFullest(One(f32, 1, .{ .scalar = .double }), 5);
    try expectFullest(One(i32, 1, .{ .scalar = .sint64 }), 6);
}

test "maxEncodedSize: the well-known types" {
    try expectFullest(wkt.Timestamp, 22);
    try expectFullest(wkt.Duration, 22);
    try expectFullest(wkt.DoubleValue, 9);
    try expectFullest(wkt.FloatValue, 5);
    try expectFullest(wkt.Int64Value, 11);
    try expectFullest(wkt.UInt64Value, 11);
    try expectFullest(wkt.Int32Value, 11);
    try expectFullest(wkt.UInt32Value, 6);
    try expectFullest(wkt.BoolValue, 2);
    try expectFullest(wkt.Empty, 0);
    inline for (.{ wkt.Any, wkt.FieldMask, wkt.Struct, wkt.Value, wkt.ListValue, wkt.StringValue, wkt.BytesValue }) |T| {
        try expectInfinite(T);
    }
}

test "maxEncodedSize: a buffer of the size holds the fullest value" {
    const ts: wkt.Timestamp = .{ .seconds = std.math.minInt(i64), .nanos = std.math.minInt(i32) };
    var buffer: [maxEncodedSize(wkt.Timestamp).size]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try protobuf.encode(&w, testing.failing_allocator, ts);
    try testing.expectEqual(buffer.len, w.end);

    var short: [buffer.len - 1]u8 = undefined;
    var short_w: std.Io.Writer = .fixed(&short);
    try testing.expectError(error.WriteFailed, protobuf.encode(&short_w, testing.failing_allocator, ts));
}

test "maxEncodedSize: the result in a variable" {
    var infinite = maxEncodedSize(wkt.Any);
    _ = &infinite;
    try testing.expect(infinite == .infinite);
    var bounded = maxEncodedSize(wkt.Timestamp);
    _ = &bounded;
    try testing.expect(bounded == .size);
    try testing.expectEqual(22, bounded.size);
}

/// A message with one bool, numbered `i + 1`.
fn Numbered(comptime i: u32) type {
    return One(bool, i + 1, .{ .scalar = .bool });
}

test "maxEncodedSize: 900 calls in one function" {
    var total: usize = 0;
    inline for (0..900) |i| total += maxEncodedSize(Numbered(i)).size;
    // 15 fields with a tag of one byte, 885 of two.
    try testing.expectEqual(15 * 2 + 885 * 3, total);
}

test "maxEncodedSize: a message of 200 fields" {
    // 15 fields with a tag of one byte, 185 of two.
    try expectFullest(Wide, 15 * 2 + 185 * 3);
}

/// A message of 200 bools, numbered 1 to 200.
const Wide = struct {
    f1: bool = false,
    f2: bool = false,
    f3: bool = false,
    f4: bool = false,
    f5: bool = false,
    f6: bool = false,
    f7: bool = false,
    f8: bool = false,
    f9: bool = false,
    f10: bool = false,
    f11: bool = false,
    f12: bool = false,
    f13: bool = false,
    f14: bool = false,
    f15: bool = false,
    f16: bool = false,
    f17: bool = false,
    f18: bool = false,
    f19: bool = false,
    f20: bool = false,
    f21: bool = false,
    f22: bool = false,
    f23: bool = false,
    f24: bool = false,
    f25: bool = false,
    f26: bool = false,
    f27: bool = false,
    f28: bool = false,
    f29: bool = false,
    f30: bool = false,
    f31: bool = false,
    f32: bool = false,
    f33: bool = false,
    f34: bool = false,
    f35: bool = false,
    f36: bool = false,
    f37: bool = false,
    f38: bool = false,
    f39: bool = false,
    f40: bool = false,
    f41: bool = false,
    f42: bool = false,
    f43: bool = false,
    f44: bool = false,
    f45: bool = false,
    f46: bool = false,
    f47: bool = false,
    f48: bool = false,
    f49: bool = false,
    f50: bool = false,
    f51: bool = false,
    f52: bool = false,
    f53: bool = false,
    f54: bool = false,
    f55: bool = false,
    f56: bool = false,
    f57: bool = false,
    f58: bool = false,
    f59: bool = false,
    f60: bool = false,
    f61: bool = false,
    f62: bool = false,
    f63: bool = false,
    f64: bool = false,
    f65: bool = false,
    f66: bool = false,
    f67: bool = false,
    f68: bool = false,
    f69: bool = false,
    f70: bool = false,
    f71: bool = false,
    f72: bool = false,
    f73: bool = false,
    f74: bool = false,
    f75: bool = false,
    f76: bool = false,
    f77: bool = false,
    f78: bool = false,
    f79: bool = false,
    f80: bool = false,
    f81: bool = false,
    f82: bool = false,
    f83: bool = false,
    f84: bool = false,
    f85: bool = false,
    f86: bool = false,
    f87: bool = false,
    f88: bool = false,
    f89: bool = false,
    f90: bool = false,
    f91: bool = false,
    f92: bool = false,
    f93: bool = false,
    f94: bool = false,
    f95: bool = false,
    f96: bool = false,
    f97: bool = false,
    f98: bool = false,
    f99: bool = false,
    f100: bool = false,
    f101: bool = false,
    f102: bool = false,
    f103: bool = false,
    f104: bool = false,
    f105: bool = false,
    f106: bool = false,
    f107: bool = false,
    f108: bool = false,
    f109: bool = false,
    f110: bool = false,
    f111: bool = false,
    f112: bool = false,
    f113: bool = false,
    f114: bool = false,
    f115: bool = false,
    f116: bool = false,
    f117: bool = false,
    f118: bool = false,
    f119: bool = false,
    f120: bool = false,
    f121: bool = false,
    f122: bool = false,
    f123: bool = false,
    f124: bool = false,
    f125: bool = false,
    f126: bool = false,
    f127: bool = false,
    f128: bool = false,
    f129: bool = false,
    f130: bool = false,
    f131: bool = false,
    f132: bool = false,
    f133: bool = false,
    f134: bool = false,
    f135: bool = false,
    f136: bool = false,
    f137: bool = false,
    f138: bool = false,
    f139: bool = false,
    f140: bool = false,
    f141: bool = false,
    f142: bool = false,
    f143: bool = false,
    f144: bool = false,
    f145: bool = false,
    f146: bool = false,
    f147: bool = false,
    f148: bool = false,
    f149: bool = false,
    f150: bool = false,
    f151: bool = false,
    f152: bool = false,
    f153: bool = false,
    f154: bool = false,
    f155: bool = false,
    f156: bool = false,
    f157: bool = false,
    f158: bool = false,
    f159: bool = false,
    f160: bool = false,
    f161: bool = false,
    f162: bool = false,
    f163: bool = false,
    f164: bool = false,
    f165: bool = false,
    f166: bool = false,
    f167: bool = false,
    f168: bool = false,
    f169: bool = false,
    f170: bool = false,
    f171: bool = false,
    f172: bool = false,
    f173: bool = false,
    f174: bool = false,
    f175: bool = false,
    f176: bool = false,
    f177: bool = false,
    f178: bool = false,
    f179: bool = false,
    f180: bool = false,
    f181: bool = false,
    f182: bool = false,
    f183: bool = false,
    f184: bool = false,
    f185: bool = false,
    f186: bool = false,
    f187: bool = false,
    f188: bool = false,
    f189: bool = false,
    f190: bool = false,
    f191: bool = false,
    f192: bool = false,
    f193: bool = false,
    f194: bool = false,
    f195: bool = false,
    f196: bool = false,
    f197: bool = false,
    f198: bool = false,
    f199: bool = false,
    f200: bool = false,

    pub const _desc_table = .{
        .f1 = fd(1, .{ .scalar = .bool }),
        .f2 = fd(2, .{ .scalar = .bool }),
        .f3 = fd(3, .{ .scalar = .bool }),
        .f4 = fd(4, .{ .scalar = .bool }),
        .f5 = fd(5, .{ .scalar = .bool }),
        .f6 = fd(6, .{ .scalar = .bool }),
        .f7 = fd(7, .{ .scalar = .bool }),
        .f8 = fd(8, .{ .scalar = .bool }),
        .f9 = fd(9, .{ .scalar = .bool }),
        .f10 = fd(10, .{ .scalar = .bool }),
        .f11 = fd(11, .{ .scalar = .bool }),
        .f12 = fd(12, .{ .scalar = .bool }),
        .f13 = fd(13, .{ .scalar = .bool }),
        .f14 = fd(14, .{ .scalar = .bool }),
        .f15 = fd(15, .{ .scalar = .bool }),
        .f16 = fd(16, .{ .scalar = .bool }),
        .f17 = fd(17, .{ .scalar = .bool }),
        .f18 = fd(18, .{ .scalar = .bool }),
        .f19 = fd(19, .{ .scalar = .bool }),
        .f20 = fd(20, .{ .scalar = .bool }),
        .f21 = fd(21, .{ .scalar = .bool }),
        .f22 = fd(22, .{ .scalar = .bool }),
        .f23 = fd(23, .{ .scalar = .bool }),
        .f24 = fd(24, .{ .scalar = .bool }),
        .f25 = fd(25, .{ .scalar = .bool }),
        .f26 = fd(26, .{ .scalar = .bool }),
        .f27 = fd(27, .{ .scalar = .bool }),
        .f28 = fd(28, .{ .scalar = .bool }),
        .f29 = fd(29, .{ .scalar = .bool }),
        .f30 = fd(30, .{ .scalar = .bool }),
        .f31 = fd(31, .{ .scalar = .bool }),
        .f32 = fd(32, .{ .scalar = .bool }),
        .f33 = fd(33, .{ .scalar = .bool }),
        .f34 = fd(34, .{ .scalar = .bool }),
        .f35 = fd(35, .{ .scalar = .bool }),
        .f36 = fd(36, .{ .scalar = .bool }),
        .f37 = fd(37, .{ .scalar = .bool }),
        .f38 = fd(38, .{ .scalar = .bool }),
        .f39 = fd(39, .{ .scalar = .bool }),
        .f40 = fd(40, .{ .scalar = .bool }),
        .f41 = fd(41, .{ .scalar = .bool }),
        .f42 = fd(42, .{ .scalar = .bool }),
        .f43 = fd(43, .{ .scalar = .bool }),
        .f44 = fd(44, .{ .scalar = .bool }),
        .f45 = fd(45, .{ .scalar = .bool }),
        .f46 = fd(46, .{ .scalar = .bool }),
        .f47 = fd(47, .{ .scalar = .bool }),
        .f48 = fd(48, .{ .scalar = .bool }),
        .f49 = fd(49, .{ .scalar = .bool }),
        .f50 = fd(50, .{ .scalar = .bool }),
        .f51 = fd(51, .{ .scalar = .bool }),
        .f52 = fd(52, .{ .scalar = .bool }),
        .f53 = fd(53, .{ .scalar = .bool }),
        .f54 = fd(54, .{ .scalar = .bool }),
        .f55 = fd(55, .{ .scalar = .bool }),
        .f56 = fd(56, .{ .scalar = .bool }),
        .f57 = fd(57, .{ .scalar = .bool }),
        .f58 = fd(58, .{ .scalar = .bool }),
        .f59 = fd(59, .{ .scalar = .bool }),
        .f60 = fd(60, .{ .scalar = .bool }),
        .f61 = fd(61, .{ .scalar = .bool }),
        .f62 = fd(62, .{ .scalar = .bool }),
        .f63 = fd(63, .{ .scalar = .bool }),
        .f64 = fd(64, .{ .scalar = .bool }),
        .f65 = fd(65, .{ .scalar = .bool }),
        .f66 = fd(66, .{ .scalar = .bool }),
        .f67 = fd(67, .{ .scalar = .bool }),
        .f68 = fd(68, .{ .scalar = .bool }),
        .f69 = fd(69, .{ .scalar = .bool }),
        .f70 = fd(70, .{ .scalar = .bool }),
        .f71 = fd(71, .{ .scalar = .bool }),
        .f72 = fd(72, .{ .scalar = .bool }),
        .f73 = fd(73, .{ .scalar = .bool }),
        .f74 = fd(74, .{ .scalar = .bool }),
        .f75 = fd(75, .{ .scalar = .bool }),
        .f76 = fd(76, .{ .scalar = .bool }),
        .f77 = fd(77, .{ .scalar = .bool }),
        .f78 = fd(78, .{ .scalar = .bool }),
        .f79 = fd(79, .{ .scalar = .bool }),
        .f80 = fd(80, .{ .scalar = .bool }),
        .f81 = fd(81, .{ .scalar = .bool }),
        .f82 = fd(82, .{ .scalar = .bool }),
        .f83 = fd(83, .{ .scalar = .bool }),
        .f84 = fd(84, .{ .scalar = .bool }),
        .f85 = fd(85, .{ .scalar = .bool }),
        .f86 = fd(86, .{ .scalar = .bool }),
        .f87 = fd(87, .{ .scalar = .bool }),
        .f88 = fd(88, .{ .scalar = .bool }),
        .f89 = fd(89, .{ .scalar = .bool }),
        .f90 = fd(90, .{ .scalar = .bool }),
        .f91 = fd(91, .{ .scalar = .bool }),
        .f92 = fd(92, .{ .scalar = .bool }),
        .f93 = fd(93, .{ .scalar = .bool }),
        .f94 = fd(94, .{ .scalar = .bool }),
        .f95 = fd(95, .{ .scalar = .bool }),
        .f96 = fd(96, .{ .scalar = .bool }),
        .f97 = fd(97, .{ .scalar = .bool }),
        .f98 = fd(98, .{ .scalar = .bool }),
        .f99 = fd(99, .{ .scalar = .bool }),
        .f100 = fd(100, .{ .scalar = .bool }),
        .f101 = fd(101, .{ .scalar = .bool }),
        .f102 = fd(102, .{ .scalar = .bool }),
        .f103 = fd(103, .{ .scalar = .bool }),
        .f104 = fd(104, .{ .scalar = .bool }),
        .f105 = fd(105, .{ .scalar = .bool }),
        .f106 = fd(106, .{ .scalar = .bool }),
        .f107 = fd(107, .{ .scalar = .bool }),
        .f108 = fd(108, .{ .scalar = .bool }),
        .f109 = fd(109, .{ .scalar = .bool }),
        .f110 = fd(110, .{ .scalar = .bool }),
        .f111 = fd(111, .{ .scalar = .bool }),
        .f112 = fd(112, .{ .scalar = .bool }),
        .f113 = fd(113, .{ .scalar = .bool }),
        .f114 = fd(114, .{ .scalar = .bool }),
        .f115 = fd(115, .{ .scalar = .bool }),
        .f116 = fd(116, .{ .scalar = .bool }),
        .f117 = fd(117, .{ .scalar = .bool }),
        .f118 = fd(118, .{ .scalar = .bool }),
        .f119 = fd(119, .{ .scalar = .bool }),
        .f120 = fd(120, .{ .scalar = .bool }),
        .f121 = fd(121, .{ .scalar = .bool }),
        .f122 = fd(122, .{ .scalar = .bool }),
        .f123 = fd(123, .{ .scalar = .bool }),
        .f124 = fd(124, .{ .scalar = .bool }),
        .f125 = fd(125, .{ .scalar = .bool }),
        .f126 = fd(126, .{ .scalar = .bool }),
        .f127 = fd(127, .{ .scalar = .bool }),
        .f128 = fd(128, .{ .scalar = .bool }),
        .f129 = fd(129, .{ .scalar = .bool }),
        .f130 = fd(130, .{ .scalar = .bool }),
        .f131 = fd(131, .{ .scalar = .bool }),
        .f132 = fd(132, .{ .scalar = .bool }),
        .f133 = fd(133, .{ .scalar = .bool }),
        .f134 = fd(134, .{ .scalar = .bool }),
        .f135 = fd(135, .{ .scalar = .bool }),
        .f136 = fd(136, .{ .scalar = .bool }),
        .f137 = fd(137, .{ .scalar = .bool }),
        .f138 = fd(138, .{ .scalar = .bool }),
        .f139 = fd(139, .{ .scalar = .bool }),
        .f140 = fd(140, .{ .scalar = .bool }),
        .f141 = fd(141, .{ .scalar = .bool }),
        .f142 = fd(142, .{ .scalar = .bool }),
        .f143 = fd(143, .{ .scalar = .bool }),
        .f144 = fd(144, .{ .scalar = .bool }),
        .f145 = fd(145, .{ .scalar = .bool }),
        .f146 = fd(146, .{ .scalar = .bool }),
        .f147 = fd(147, .{ .scalar = .bool }),
        .f148 = fd(148, .{ .scalar = .bool }),
        .f149 = fd(149, .{ .scalar = .bool }),
        .f150 = fd(150, .{ .scalar = .bool }),
        .f151 = fd(151, .{ .scalar = .bool }),
        .f152 = fd(152, .{ .scalar = .bool }),
        .f153 = fd(153, .{ .scalar = .bool }),
        .f154 = fd(154, .{ .scalar = .bool }),
        .f155 = fd(155, .{ .scalar = .bool }),
        .f156 = fd(156, .{ .scalar = .bool }),
        .f157 = fd(157, .{ .scalar = .bool }),
        .f158 = fd(158, .{ .scalar = .bool }),
        .f159 = fd(159, .{ .scalar = .bool }),
        .f160 = fd(160, .{ .scalar = .bool }),
        .f161 = fd(161, .{ .scalar = .bool }),
        .f162 = fd(162, .{ .scalar = .bool }),
        .f163 = fd(163, .{ .scalar = .bool }),
        .f164 = fd(164, .{ .scalar = .bool }),
        .f165 = fd(165, .{ .scalar = .bool }),
        .f166 = fd(166, .{ .scalar = .bool }),
        .f167 = fd(167, .{ .scalar = .bool }),
        .f168 = fd(168, .{ .scalar = .bool }),
        .f169 = fd(169, .{ .scalar = .bool }),
        .f170 = fd(170, .{ .scalar = .bool }),
        .f171 = fd(171, .{ .scalar = .bool }),
        .f172 = fd(172, .{ .scalar = .bool }),
        .f173 = fd(173, .{ .scalar = .bool }),
        .f174 = fd(174, .{ .scalar = .bool }),
        .f175 = fd(175, .{ .scalar = .bool }),
        .f176 = fd(176, .{ .scalar = .bool }),
        .f177 = fd(177, .{ .scalar = .bool }),
        .f178 = fd(178, .{ .scalar = .bool }),
        .f179 = fd(179, .{ .scalar = .bool }),
        .f180 = fd(180, .{ .scalar = .bool }),
        .f181 = fd(181, .{ .scalar = .bool }),
        .f182 = fd(182, .{ .scalar = .bool }),
        .f183 = fd(183, .{ .scalar = .bool }),
        .f184 = fd(184, .{ .scalar = .bool }),
        .f185 = fd(185, .{ .scalar = .bool }),
        .f186 = fd(186, .{ .scalar = .bool }),
        .f187 = fd(187, .{ .scalar = .bool }),
        .f188 = fd(188, .{ .scalar = .bool }),
        .f189 = fd(189, .{ .scalar = .bool }),
        .f190 = fd(190, .{ .scalar = .bool }),
        .f191 = fd(191, .{ .scalar = .bool }),
        .f192 = fd(192, .{ .scalar = .bool }),
        .f193 = fd(193, .{ .scalar = .bool }),
        .f194 = fd(194, .{ .scalar = .bool }),
        .f195 = fd(195, .{ .scalar = .bool }),
        .f196 = fd(196, .{ .scalar = .bool }),
        .f197 = fd(197, .{ .scalar = .bool }),
        .f198 = fd(198, .{ .scalar = .bool }),
        .f199 = fd(199, .{ .scalar = .bool }),
        .f200 = fd(200, .{ .scalar = .bool }),
    };
};
