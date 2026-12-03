const std = @import("std");
const builtin = @import("builtin");

const log = std.log.scoped(.zig_protobuf);

pub const json = @import("json.zig");
pub const wire = @import("wire.zig");
pub const wkt = @import("wkt.zig");
pub const stream = @import("stream.zig");
pub const extension = @import("extension.zig");
const cycles = @import("cycles.zig");
const max_size = @import("max_size.zig");

/// See `src/extension.zig`.
pub const Extension = extension.Extension;
pub const ExtensionRegistry = extension.ExtensionRegistry;
pub const ExtensionSet = extension.ExtensionSet;

/// See `src/cycles.zig`.
pub const hasCycle = cycles.hasCycle;

/// See `src/max_size.zig`.
pub const MaxEncodedSize = max_size.MaxEncodedSize;
pub const maxEncodedSize = max_size.maxEncodedSize;

/// Streaming pull-decoder for the generated message type `T`.
/// See `src/stream.zig`. Generated messages also expose this as
/// `MyMessage.StreamDecoder`.
pub const StreamDecoder = stream.StreamDecoder;

pub const DecodingError = error{ NotEnoughData, InvalidInput };

/// Validates that a type has all required declarations at compile time.
/// Used by generated service code to ensure ServerContext types provide
/// the necessary error set declarations for each RPC method.
///
/// Example:
///     requireDecls(ServerContext, &.{"UnaryCallError", "StreamError"});
pub fn requireDecls(comptime T: type, comptime required_decls: []const []const u8) void {
    @setEvalBranchQuota(comptime evalBranchQuotaFor(T));

    inline for (required_decls) |decl_name| {
        if (!@hasDecl(T, decl_name)) {
            @compileError("Type '" ++ @typeName(T) ++ "' must have a '" ++ decl_name ++ "' declaration");
        }
    }
}

/// Main tagged union holding the details of any field type.
pub const FieldType = union(enum) {
    scalar: Scalar,
    @"enum": void,
    submessage: void,
    repeated: Repeated,
    packed_repeated: Repeated,
    oneof: type,

    pub fn toWire(comptime ftype: FieldType) wire.Type {
        return switch (comptime ftype) {
            .scalar => |s| s.toWire(),
            .submessage, .packed_repeated => .len,
            .repeated => |inner| switch (comptime inner) {
                .scalar => |s| s.toWire(),
                .@"enum" => .varint,
                .submessage => .len,
            },
            .@"enum" => .varint,
            .oneof => @compileError(
                "Shouldn't pass a .oneof field to this function here.",
            ),
        };
    }

    pub const Tag = std.meta.Tag(FieldType);

    pub const Scalar = enum {
        /// Uses variable-length encoding. Inefficient for encoding negative
        /// numbers -- if your field is likely to have negative values, use
        /// `sint32` instead.
        int32,
        /// Uses variable-length encoding. Inefficient for encoding negative
        /// numbers -- if your field is likely to have negative values, use
        /// `sint64` instead.
        int64,
        /// Uses variable-length encoding.
        uint32,
        /// Uses variable-length encoding.
        uint64,
        /// Uses variable-length encoding. Signed int value. These more
        /// efficiently encode negative numbers than regular `int32`s.
        sint32,
        /// Uses variable-length encoding. Signed int value. These more
        /// efficiently encode negative numbers than regular `int64`s.
        sint64,
        bool,

        /// Uses IEEE 754 single-precision format.
        float,
        /// Uses IEEE 754 double-precision format.
        double,
        /// Always four bytes. More efficient than uint32 if values are often
        /// greater than 2^28.
        fixed32,
        /// Always eight bytes. More efficient than uint64 if values are often
        /// greater than 2^56.
        fixed64,
        /// Always four bytes.
        sfixed32,
        /// Always eight bytes.
        sfixed64,

        /// UTF-8 or 7-bit ASCII. Cannot be longer than 2^32.
        string,
        /// Arbitrary sequence of bytes. Cannot be longer than 2^32.
        bytes,

        pub fn isZigZag(self: @This()) bool {
            return switch (self) {
                .sint32, .sint64 => true,
                else => false,
            };
        }

        pub fn isVariable(self: @This()) bool {
            return switch (self) {
                .int32, .int64, .uint32, .uint64, .sint32, .sint64 => true,
                else => false,
            };
        }

        pub fn isFixed(self: @This()) bool {
            return switch (self) {
                .float,
                .fixed32,
                .sfixed32,
                .double,
                .fixed64,
                .sfixed64,
                => true,
                else => false,
            };
        }

        pub fn isNumeric(self: @This()) bool {
            return self != .string and self != .bytes;
        }

        pub fn isSlice(self: @This()) bool {
            return self == .string or self == .bytes;
        }

        pub fn toWire(self: @This()) wire.Type {
            return switch (self) {
                .int32,
                .int64,
                .uint32,
                .uint64,
                .sint32,
                .sint64,
                .bool,
                => .varint,
                .float, .fixed32, .sfixed32 => .fixed32,
                .double, .fixed64, .sfixed64 => .fixed64,
                .string, .bytes => .len,
            };
        }

        pub fn toType(self: @This()) type {
            return switch (self) {
                .int32, .sint32, .sfixed32 => i32,
                .int64, .sint64, .sfixed64 => i64,
                .uint32, .fixed32 => u32,
                .uint64, .fixed64 => u64,
                .bool => bool,
                .float => f32,
                .double => f64,
                .string, .bytes => []const u8,
            };
        }
    };

    pub const Repeated = union(enum) {
        scalar: Scalar,
        @"enum": void,
        submessage: void,

        pub const Tag = std.meta.Tag(Repeated);

        pub fn toWire(self: @This()) wire.Type {
            return switch (self) {
                .scalar => |scalar| scalar.toWire(),
                .@"enum" => .varint,
                .submessage => .len,
            };
        }
    };
};

/// Per-field serialization behavior, resolved by the code generator from
/// protobuf editions features (or the equivalent proto2/proto3 semantics).
///
/// Some features are not stored here because the Zig types already express
/// them: explicit field presence is an optional (`?T`) field, and closed enums
/// are exhaustive Zig enums (open enums have a `_` catch-all).
pub const Features = struct {
    /// `features.message_encoding`. Delimited submessages are encoded as a
    /// group (SGROUP tag, fields, EGROUP tag) instead of being length-prefixed.
    message_encoding: MessageEncoding = .length_prefixed,
    /// `features.utf8_validation`. With `.verify`, decoding a `string` field
    /// holding invalid UTF-8 fails with `error.InvalidInput`.
    utf8_validation: Utf8Validation = .none,
    /// `features.field_presence = LEGACY_REQUIRED` (proto2 `required`).
    /// Required fields are always serialized, even when holding a zero value.
    legacy_required: bool = false,

    pub const MessageEncoding = enum { length_prefixed, delimited };
    pub const Utf8Validation = enum { verify, none };
};

/// Structure describing a field. Most of the relevant informations are
/// In the FieldType data. Tag is optional as oneof fields are "virtual" fields.
pub const FieldDescriptor = struct {
    field_number: ?u32,
    ftype: FieldType,
    features: Features = .{},
    options: Options = .{},

    /// Options of the field set by the generator's options file
    /// (`--zig_opt=options=<path>`), not by the `.proto`.
    pub const Options = struct {
        /// Key of the converter that writes and reads the field in JSON, in
        /// the `converters` of the `json_options` of the generated file
        /// (see `json.FieldContext`).
        json_override: ?[]const u8 = null,
    };

    /// Whether the field is a submessage encoded as a group.
    pub fn isDelimited(comptime self: FieldDescriptor) bool {
        const is_message = switch (self.ftype) {
            .submessage => true,
            .repeated, .packed_repeated => |r| r == .submessage,
            else => false,
        };
        return is_message and self.features.message_encoding == .delimited;
    }

    /// Wire type used for (each element of) the field.
    pub fn toWire(comptime self: FieldDescriptor) wire.Type {
        return if (self.isDelimited()) .sgroup else self.ftype.toWire();
    }

    /// Whether string values must be validated as UTF-8 when decoding.
    pub fn verifiesUtf8(comptime self: FieldDescriptor) bool {
        const is_string = switch (self.ftype) {
            .scalar => |s| s == .string,
            .repeated, .packed_repeated => |r| r == .scalar and r.scalar == .string,
            else => false,
        };
        return is_string and self.features.utf8_validation == .verify;
    }
};

/// Helper function to build a FieldDescriptor.
pub fn fd(comptime field_number: ?u32, comptime ftype: FieldType) FieldDescriptor {
    return FieldDescriptor{ .field_number = field_number, .ftype = ftype };
}

/// Like `fd`, for fields with non-default features.
pub fn fdf(comptime field_number: ?u32, comptime ftype: FieldType, comptime features: Features) FieldDescriptor {
    return FieldDescriptor{ .field_number = field_number, .ftype = ftype, .features = features };
}

/// Like `fdf`, for fields with options from the generator's options file.
pub fn fdo(
    comptime field_number: ?u32,
    comptime ftype: FieldType,
    comptime features: Features,
    comptime options: FieldDescriptor.Options,
) FieldDescriptor {
    return FieldDescriptor{ .field_number = field_number, .ftype = ftype, .features = features, .options = options };
}

/// Default value of an enum field: its first declared value. For open enums
/// this is always zero; closed (proto2) enums may start at any value.
pub fn enumDefault(comptime E: type) E {
    const values = @typeInfo(E).@"enum".field_values;
    return if (values.len > 0) @fromBackingInt(values[0]) else @fromBackingInt(0);
}

// Eval branch quota tuning. The encode/decode/init/dupe/json routines all expand
// `inline for` loops over a message's fields and run comptime switches per field,
// which consumes the compiler's backwards-branch budget. Rather than hard-coding a
// magic `@setEvalBranchQuota`, we derive a sufficient value from the message
// structure (see `evalBranchQuotaFor`). These two constants are the only knobs.
const base_eval_quota: usize = 10_000;
const per_field_eval_quota: usize = 10_000;

/// Computes an eval branch quota sufficient to process `T` at comptime, derived
/// from its number of fields (those of its oneofs included). The messages it
/// holds are processed by the instantiations for their own types, which set
/// their own quota, so their fields do not count: counted along every path
/// to every reachable message, they grow beyond any budget in large real
/// schemas (see tests/large_schema.zig). `@setEvalBranchQuota` only ever
/// raises the limit, so calling this at the top of each comptime-heavy entry
/// point is always safe.
pub fn evalBranchQuotaFor(comptime T: type) usize {
    comptime {
        return base_eval_quota + countFields(T) * per_field_eval_quota;
    }
}

/// Counts the fields of `T` and of its oneof unions. Not a message (a
/// scalar, a slice, a pointer…): 0.
fn countFields(comptime T: type) usize {
    comptime {
        switch (@typeInfo(T)) {
            .@"struct", .@"union" => {},
            else => return 0,
        }
        if (!@hasDecl(T, "_desc_table")) return 0;
        var total: usize = 0;
        for (@typeInfo(@TypeOf(T._desc_table)).@"struct".field_names) |f_name| {
            // The counting itself grows with the fields counted.
            @setEvalBranchQuota(base_eval_quota + total * per_field_eval_quota);
            total += 1;
            const desc: FieldDescriptor = @field(T._desc_table, f_name);
            switch (desc.ftype) {
                .oneof => |OneOf| total += countFields(OneOf),
                else => {},
            }
        }
        return total;
    }
}

// encoding

/// Writes an unsigned varint value.
/// Awaits a u64 value as it's the biggest unsigned varint possible,
/// so anything can be cast to it by definition.
///
/// When the buffer of `writer` has room for the longest varint, the bytes are
/// written there with a local index and `end` is set once: a store of a `u8`
/// through `writer` could change `writer.end`, so writing byte by byte reloads
/// it after each one.
inline fn writeRawVarint(writer: *std.Io.Writer, value: u64) std.Io.Writer.Error!void {
    if (writer.buffer.len - writer.end < 10) {
        // `never_inline` calls do not run at compile time.
        if (@inComptime()) return writeRawVarintSlow(writer, value);
        return @call(.never_inline, writeRawVarintSlow, .{ writer, value });
    }
    const dest = writer.buffer[writer.end..];
    var rest = value;
    var i: usize = 0;
    while (rest > 0x7F) : (i += 1) {
        dest[i] = 0x80 | @as(u8, @truncate(rest));
        rest >>= 7;
    }
    dest[i] = @intCast(rest);
    writer.end += i + 1;
}

/// `writeRawVarint` byte by byte, for a buffer with less than 10 bytes left.
/// Never inlined, like `writeFixedSlow`.
fn writeRawVarintSlow(writer: *std.Io.Writer, value: u64) std.Io.Writer.Error!void {
    var rest = value;
    while (rest > 0x7F) {
        try writer.writeByte(0x80 | @as(u8, @truncate(rest)));
        rest >>= 7;
    }
    try writer.writeByte(@intCast(rest));
}

/// The bytes of the varint `value`: what `max_size.varintSize` gives at
/// compile time.
fn varintSize(value: u64) usize {
    return (@bitSizeOf(u64) - @clz(value | 1) + 6) / 7;
}

/// Writes a varint.
/// Mostly does the required transformations to use writeRawVarint
/// after making the value some kind of unsigned value.
fn writeAsVarint(
    writer: *std.Io.Writer,
    int: anytype,
    comptime scalar_type: FieldType.Scalar,
) std.Io.Writer.Error!void {
    try writeRawVarint(writer, intToVarint(int, scalar_type));
}

/// The unsigned value written as the varint of `int`, for a field of type
/// `scalar_type`.
fn intToVarint(int: anytype, comptime scalar_type: FieldType.Scalar) u64 {
    return blk: {
        if (comptime scalar_type.isZigZag()) {
            break :blk wire.ZigZag.encode(int);
        }

        const Int = @TypeOf(int);
        const int_ti = @typeInfo(Int);
        switch (comptime int_ti) {
            .int => |i| {
                if (comptime i.signedness == .signed) {
                    break :blk @bitCast(@as(i64, @intCast(int)));
                } else {
                    break :blk @as(u64, @intCast(int));
                }
            },
            .comptime_int => {
                if (comptime int < 0) {
                    break :blk @bitCast(@as(i64, @intCast(int)));
                } else {
                    break :blk @as(u64, @intCast(int));
                }
            },
            else => unreachable,
        }
    };
}

/// Write a value of any complex type that can be transfered as a varint
/// Only serves as an indirection to manage Enum and Booleans properly.
fn writeVarint(
    writer: *std.Io.Writer,
    value: anytype,
    comptime scalar_type: FieldType.Scalar,
) std.Io.Writer.Error!void {
    try writeRawVarint(writer, toVarint(value, scalar_type));
}

/// The unsigned value written as the varint of `value`, a bool or an integer
/// of a field of type `scalar_type`.
fn toVarint(value: anytype, comptime scalar_type: FieldType.Scalar) u64 {
    return switch (@typeInfo(@TypeOf(value))) {
        .bool => intToVarint(@as(u8, @intFromBool(value)), scalar_type),
        .int => intToVarint(value, scalar_type),
        else => @compileError("Should not pass a value of type " ++ @typeName(@TypeOf(value)) ++ " here"),
    };
}

/// The unsigned value written as the varint of an element of a list of type
/// `repeated`: an enum value is sign-extended, like an `int32`.
fn repeatedToVarint(item: anytype, comptime repeated: FieldType.Repeated) u64 {
    return switch (repeated) {
        .scalar => |scalar| toVarint(item, scalar),
        .@"enum" => @bitCast(@as(i64, @backingInt(item))),
        .submessage => @compileError("submessages are not varints"),
    };
}

/// Writes a fixed size int, little-endian, in one store when the buffer of
/// `writer` has room for it.
/// Takes care of casting any signed/float value to an appropriate unsigned type
inline fn writeFixed(writer: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    const Unsigned = @Int(.unsigned, @bitSizeOf(@TypeOf(value)));
    const size = @sizeOf(Unsigned);
    if (writer.buffer.len - writer.end >= size) {
        std.mem.writeInt(Unsigned, writer.buffer[writer.end..][0..size], @bitCast(value), .little);
        writer.end += size;
        return;
    }
    // `never_inline` calls do not run at compile time.
    if (@inComptime()) return writeFixedSlow(Unsigned, writer, @bitCast(value));
    return @call(.never_inline, writeFixedSlow, .{ Unsigned, writer, @as(Unsigned, @bitCast(value)) });
}

/// `writeFixed` for a buffer without room for the value. Never inlined: in
/// each of the many places `writeFixed` is inlined, the bytes of this path
/// keep the compiler from inlining the functions around it, and a message of
/// fixed fields takes 20 % more instructions. Not `writableArray`: a writer
/// whose buffer is smaller than the value fails its assertion.
fn writeFixedSlow(comptime Unsigned: type, writer: *std.Io.Writer, value: Unsigned) std.Io.Writer.Error!void {
    var bytes: [@sizeOf(Unsigned)]u8 = undefined;
    std.mem.writeInt(Unsigned, &bytes, value, .little);
    try writer.writeAll(&bytes);
}

/// The largest `maxEncodedSize` of a submessage that `writeSubmessage` encodes
/// in a buffer on the stack, when the writer has no room for it; above, the
/// buffer is allocated. The submessages below it are encoded in place in that
/// buffer, so only the first submessage with a limit on a path takes one.
const max_stack_submessage_size = 256;

/// Writes a submessage.
/// Recursively calls encode.
fn writeSubmessage(
    writer: *std.Io.Writer,
    memory: anytype,
    value: anytype,
) EncodeError(@TypeOf(memory))!void {
    const Message = switch (@typeInfo(@TypeOf(value))) {
        .pointer => |p| p.child,
        else => @TypeOf(value),
    };
    const size = switch (comptime maxEncodedSize(Message)) {
        .size => |size| size,
        .infinite => return writeSubmessageAllocated(writer, memory, value),
    };
    // Inside a message encoded in a buffer of its maxEncodedSize, there is
    // room for every submessage: only the first one needs the check.
    if (comptime @TypeOf(memory) == InBuffer) {
        return writeSubmessageInPlace(size, writer, value);
    }
    if (writer.unusedCapacityLen() >= comptime max_size.varintSize(size) + size) {
        return writeSubmessageInPlace(size, writer, value);
    }
    if (comptime size > max_stack_submessage_size) {
        return writeSubmessageOnHeap(size, writer, memory, value);
    }
    return writeSubmessageOnStack(size, writer, value);
}

// `writeSubmessageInPlace` and `writeSubmessageOnStack` both inline `encode`:
// with a call from each, the compiler inlines it in neither, and a small
// message takes 18 % more instructions. A message with a limit is never
// recursive, so the inlining ends.

/// `writeSubmessage` for a message of at most `size` bytes, when the buffer of
/// `writer` has room for its length and `size` bytes: the message is encoded in
/// the last `size` bytes of the buffer, then moved down behind its length.
///
/// The length takes at most as many bytes as the varint of `size`, so the
/// message never moves up, and the move is done in place. The bytes of the
/// buffer after the message keep what was encoded there.
fn writeSubmessageInPlace(
    comptime size: usize,
    writer: *std.Io.Writer,
    value: anytype,
) std.Io.Writer.Error!void {
    var w: std.Io.Writer = .fixed(writer.buffer[writer.buffer.len - size ..]);
    try @call(.always_inline, encodeWith, .{ &w, InBuffer{}, value });
    const encoded = w.buffered();
    try writeRawVarint(writer, encoded.len);
    // Not `writeAll`: its `@memcpy` must not be given overlapping bytes.
    @memmove(writer.buffer[writer.end..][0..encoded.len], encoded);
    writer.end += encoded.len;
}

/// `writeSubmessage` for a message of at most `size` bytes, encoded in a
/// buffer on the stack.
fn writeSubmessageOnStack(
    comptime size: usize,
    writer: *std.Io.Writer,
    value: anytype,
) std.Io.Writer.Error!void {
    var buffer: [size]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try @call(.always_inline, encodeWith, .{ &w, InBuffer{}, value });
    try writeRawVarint(writer, w.end);
    try writer.writeAll(w.buffered());
}

/// `writeSubmessage` for a message of at most `size` bytes, encoded in one
/// allocation of `size` bytes. Like a buffer on the stack, it has room for the
/// whole message: the submessages below it are encoded in place, with no check
/// and no other allocation.
fn writeSubmessageOnHeap(
    comptime size: usize,
    writer: *std.Io.Writer,
    allocator: std.mem.Allocator,
    value: anytype,
) (std.mem.Allocator.Error || std.Io.Writer.Error)!void {
    const buffer = try allocator.alloc(u8, size);
    defer allocator.free(buffer);
    var w: std.Io.Writer = .fixed(buffer);
    try encodeWith(&w, InBuffer{}, value);
    try writeRawVarint(writer, w.end);
    try writer.writeAll(w.buffered());
}

/// `writeSubmessage` for a message without a limit, encoded in allocated memory.
fn writeSubmessageAllocated(
    writer: *std.Io.Writer,
    allocator: std.mem.Allocator,
    value: anytype,
) (std.mem.Allocator.Error || std.Io.Writer.Error)!void {
    var w: std.Io.Writer.Allocating = .init(allocator);
    defer w.deinit();
    try encode(&w.writer, allocator, value);
    const written = w.written();
    try writeRawVarint(writer, written.len);
    try writer.writeAll(written);
}

/// Writes a packed list of fixed-size values: its length is known, so the
/// values are written after it with no buffer in between, and in one copy on a
/// little-endian target, where their bytes are those of the wire.
fn writePackedFixedList(
    writer: *std.Io.Writer,
    comptime field: FieldDescriptor,
    items: anytype,
) std.Io.Writer.Error!void {
    if (items.len == 0) return;
    try writeTag(writer, field);
    const Item = @typeInfo(@TypeOf(items)).pointer.child;
    try writeRawVarint(writer, items.len * @sizeOf(Item));
    if (comptime builtin.cpu.arch.endian() == .little) {
        try writer.writeAll(std.mem.sliceAsBytes(items));
    } else {
        for (items) |item| try writeFixed(writer, item);
    }
}

/// Writes a packed list of varints, of integers or enum values (`repeated`):
/// the sizes of the varints are added up for the length, then the varints are
/// written after it with no buffer in between.
fn writePackedVarintList(
    writer: *std.Io.Writer,
    comptime field: FieldDescriptor,
    comptime repeated: FieldType.Repeated,
    items: anytype,
) std.Io.Writer.Error!void {
    if (items.len == 0) return;
    try writeTag(writer, field);
    var size: usize = 0;
    for (items) |item| size += varintSize(repeatedToVarint(item, repeated));
    try writeRawVarint(writer, size);

    if (writer.buffer.len >= 10) {
        for (items) |item| try writeRawVarint(writer, repeatedToVarint(item, repeated));
        return;
    }
    // Without a buffer, the writer would be drained at each byte: the
    // varints are gathered in a buffer on the stack, and written by 256 bytes.
    var buffer: [256]u8 = undefined;
    var chunk: std.Io.Writer = .fixed(&buffer);
    for (items) |item| {
        if (chunk.unusedCapacityLen() < 10) {
            try writer.writeAll(chunk.buffered());
            chunk.end = 0;
        }
        writeRawVarint(&chunk, repeatedToVarint(item, repeated)) catch unreachable;
    }
    try writer.writeAll(chunk.buffered());
}

/// Writes a list of submessages. Sequentially, prepending the tag of each message.
fn writeSubmessageList(
    writer: *std.Io.Writer,
    allocator: std.mem.Allocator,
    comptime field: FieldDescriptor,
    value_list: anytype,
) (std.mem.Allocator.Error || std.Io.Writer.Error)!void {
    for (value_list.items) |*item| {
        try writeTaggedSubmessage(writer, allocator, field, item);
    }
}

/// Writes a packed list of strings.
fn writePackedStringList(
    writer: *std.Io.Writer,
    allocator: std.mem.Allocator,
    comptime field: FieldDescriptor,
    value_list: anytype,
) std.Io.Writer.Error!void {
    if (value_list.items.len > 0) {
        try writeTag(writer, field);

        var temp_buffer: std.ArrayList(u8) = .empty;
        defer temp_buffer.deinit(allocator);

        const w = temp_buffer.writer(allocator);

        for (value_list.items) |item| {
            try writeRawVarint(w.any(), item.getSlice().len);
            try w.writeAll(item.getSlice());
        }

        const size_encoded: u64 = temp_buffer.items.len;
        try writeRawVarint(writer, size_encoded);
        try writer.writeAll(temp_buffer.items);
    }
}

/// Writes the full tag of the field, if there is any.
fn writeTag(writer: *std.Io.Writer, comptime field: FieldDescriptor) std.Io.Writer.Error!void {
    const tag: wire.Tag = comptime .{
        .wire_type = field.toWire(),
        .field = field.field_number.?,
    };
    _ = try tag.encode(writer);
}

/// Writes a submessage including its tag, either length-prefixed or delimited
/// (as a group terminated by an EGROUP tag) depending on the field features.
fn writeTaggedSubmessage(
    writer: *std.Io.Writer,
    memory: anytype,
    comptime field: FieldDescriptor,
    value: anytype,
) EncodeError(@TypeOf(memory))!void {
    try writeTag(writer, field);
    if (comptime field.isDelimited()) {
        try encodeWith(writer, memory, value);
        const end_tag: wire.Tag = comptime .{
            .wire_type = .egroup,
            .field = field.field_number.?,
        };
        _ = try end_tag.encode(writer);
    } else {
        try writeSubmessage(writer, memory, value);
    }
}

/// Write a value. Starts by writing the tag, then a comptime switch
/// routes the code to the correct type of data to write.
///
/// force_append is set to true if the field needs to be written regardless of having the default value.
///   it is used when an optional int/bool with value zero need to be encoded. usually value==0 are not written, but optionals
///   require its presence to differentiate 0 from "null"
fn writeValue(
    writer: *std.Io.Writer,
    memory: anytype,
    comptime field: FieldDescriptor,
    value_ptr: anytype,
    comptime force_append: bool,
) EncodeError(@TypeOf(memory))!void {
    // Scalars are copied; messages and unions are read through `value_ptr`.
    const Value = @TypeOf(value_ptr.*);
    const value = if (comptime isScalarValue(Value)) value_ptr.* else {};

    // TODO: review semantics of default-value in regards to wire protocol
    const is_default_scalar_value = switch (@typeInfo(Value)) {
        .optional => value_ptr.* == null,
        // The default of an enum is its first value, which is zero for open enums.
        .@"enum" => value == comptime enumDefault(Value),
        else => switch (Value) {
            bool => value == false,
            i32, u32, i64, u64 => value == 0,
            // Only positive zero is the default: negative zero is written.
            f32 => @as(u32, @bitCast(value)) == 0,
            f64 => @as(u64, @bitCast(value)) == 0,
            []const u8 => value.len == 0,
            else => false,
        },
    };

    switch (comptime field.ftype) {
        .scalar => |scalar| {
            if (comptime scalar.isFixed()) {
                if (!is_default_scalar_value or force_append) {
                    try writeTag(writer, field);
                    try writeFixed(writer, value);
                }
            } else if (comptime scalar.isSlice()) {
                if (!is_default_scalar_value or force_append) {
                    try writeTag(writer, field);
                    try writeRawVarint(writer, value.len);
                    try writer.writeAll(value);
                }
            } else {
                if (!is_default_scalar_value or force_append) {
                    try writeTag(writer, field);
                    try writeVarint(writer, value, scalar);
                }
            }
        },
        .@"enum" => {
            if (!is_default_scalar_value or force_append) {
                try writeTag(writer, field);
                try writeRawVarint(writer, @bitCast(@as(i64, @backingInt(value))));
            }
        },
        .submessage => {
            if (!is_default_scalar_value or force_append) {
                // A `?*M` field holds a pointer already.
                const message = if (comptime @typeInfo(Value) == .pointer) value_ptr.* else value_ptr;
                try writeTaggedSubmessage(writer, memory, field, message);
            }
        },
        .packed_repeated => |repeated| {
            switch (comptime repeated) {
                .scalar => |scalar| {
                    if (comptime scalar.isFixed()) {
                        try writePackedFixedList(writer, field, value_ptr.items);
                    } else if (comptime scalar.isSlice()) {
                        try writePackedStringList(writer, memory, field, value_ptr.*);
                    } else {
                        try writePackedVarintList(writer, field, repeated, value_ptr.items);
                    }
                },
                .@"enum" => {
                    try writePackedVarintList(writer, field, repeated, value_ptr.items);
                },
                .submessage => @compileError("submessages are not suitable for `packed_list`s."),
            }
        },
        .repeated => |repeated| {
            switch (comptime repeated) {
                .scalar => |scalar| {
                    if (comptime scalar.isFixed()) {
                        for (value_ptr.items) |item| {
                            try writeTag(writer, field);
                            try writeFixed(writer, item);
                        }
                    } else if (comptime scalar.isSlice()) {
                        for (value_ptr.items) |item| {
                            try writeTag(writer, field);
                            try writeRawVarint(writer, item.len);
                            try writer.writeAll(item);
                        }
                    } else {
                        for (value_ptr.items) |item| {
                            try writeTag(writer, field);
                            try writeVarint(writer, item, scalar);
                        }
                    }
                },
                .submessage => {
                    try writeSubmessageList(writer, memory, field, value_ptr.*);
                },
                .@"enum" => {
                    for (value_ptr.items) |item| {
                        try writeTag(writer, field);
                        try writeRawVarint(writer, @bitCast(@as(i64, @backingInt(item))));
                    }
                },
            }
        },
        .oneof => |union_type| {
            // iterate over union tags until one matches `active_union_tag` and then use the comptime information to append the value
            const active_union_tag = @tagName(value_ptr.*);
            const union_info = @typeInfo(@TypeOf(union_type._desc_table)).@"struct";
            inline for (union_info.field_names) |union_field_name| {
                if (std.mem.eql(u8, union_field_name, active_union_tag)) {
                    try writeValue(
                        writer,
                        memory,
                        @field(union_type._desc_table, union_field_name),
                        &@field(value_ptr.*, union_field_name),
                        force_append,
                    );
                }
            }
        },
    }
}

/// Whether `writeValue` copies a value of type `V`: anything but a message,
/// a union or a list, which are read through a pointer.
fn isScalarValue(comptime V: type) bool {
    return switch (@typeInfo(V)) {
        .@"struct", .@"union", .optional => false,
        else => true,
    };
}

/// Public encoding function, meant to be embedded in generated structs
pub fn encode(
    writer: *std.Io.Writer,
    allocator: std.mem.Allocator,
    data: anytype,
) (std.Io.Writer.Error || std.mem.Allocator.Error)!void {
    return encodeWith(writer, allocator, data);
}

/// Encodes `data`, a message or a pointer to one, without an allocator. The
/// encoded size of the message must have a limit (`maxEncodedSize`), or this
/// does not compile.
///
/// When the buffer of `writer` has room for that limit, the message and its
/// submessages are encoded in place in it. Otherwise the message is encoded in
/// a buffer of that limit on the stack, then written. A buffer of
/// `maxEncodedSize` bytes has room, and keeps large messages off the stack:
///
/// ```zig
/// var buffer: [protobuf.maxEncodedSize(Position).size]u8 = undefined;
/// var writer: std.Io.Writer = .fixed(&buffer);
/// try protobuf.encodeNoAlloc(&writer, position);
/// const bytes = writer.buffered();
/// ```
pub fn encodeNoAlloc(writer: *std.Io.Writer, data: anytype) std.Io.Writer.Error!void {
    const Data = switch (@typeInfo(@TypeOf(data))) {
        .pointer => |p| p.child,
        else => @TypeOf(data),
    };
    const size = switch (comptime maxEncodedSize(Data)) {
        .size => |size| size,
        .infinite => @compileError("encodeNoAlloc needs a message with a maxEncodedSize, and " ++
            @typeName(Data) ++ " can take any number of bytes"),
    };
    if (writer.unusedCapacityLen() >= size) {
        return encodeWith(writer, InBuffer{}, data);
    }
    var buffer: [size]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try encodeWith(&w, InBuffer{}, data);
    try writer.writeAll(w.buffered());
}

/// In place of an allocator, when encoding a message into a buffer of its
/// maxEncodedSize: the buffer has room for the rest of the message, whatever
/// its value, and a message with a limit allocates nothing.
const InBuffer = struct {};

/// The errors of encoding with `Memory`: with `InBuffer`, nothing is
/// allocated, so not `OutOfMemory`.
fn EncodeError(comptime Memory: type) type {
    return if (Memory == InBuffer) std.Io.Writer.Error else std.Io.Writer.Error || std.mem.Allocator.Error;
}

/// `encode` with `memory`: a `std.mem.Allocator`, or `InBuffer`.
fn encodeWith(
    writer: *std.Io.Writer,
    memory: anytype,
    data: anytype,
) EncodeError(@TypeOf(memory))!void {
    const Data = switch (comptime @typeInfo(@TypeOf(data))) {
        .pointer => |p| p.child,
        else => @TypeOf(data),
    };
    @setEvalBranchQuota(comptime evalBranchQuotaFor(Data));

    // The message is read through a pointer, so that it is never copied.
    const msg: *const Data = if (comptime @typeInfo(@TypeOf(data)) == .pointer) data else &data;
    const data_info = @typeInfo(Data).@"struct";
    inline for (data_info.field_names, data_info.field_types) |field_name, Field| {
        // Skip fields not present in _desc_table (e.g. _unknown_fields).
        if (comptime !@hasField(@TypeOf(Data._desc_table), field_name)) continue;
        if (comptime @typeInfo(Field) == .optional) {
            if (@field(msg, field_name)) |*value| {
                try writeValue(writer, memory, @field(Data._desc_table, field_name), value, true);
            }
        } else {
            const desc: FieldDescriptor = @field(Data._desc_table, field_name);
            // Required fields are always written, even when holding zero.
            try writeValue(writer, memory, desc, &@field(msg, field_name), desc.features.legacy_required);
        }
    }
    // Emit extensions as they were decoded or set.
    if (comptime @hasField(Data, "_extensions")) {
        const set: ExtensionSet = @field(data, "_extensions");
        if (comptime extension.isMessageSet(Data)) {
            try extension.writeMessageSet(writer, set);
        } else if (set.records.len > 0) {
            try writer.writeAll(set.records);
        }
    }
    // Re-emit unknown fields verbatim at the end.
    if (comptime @hasField(Data, "_unknown_fields")) {
        const uf = @field(data, "_unknown_fields");
        if (uf.len > 0) try writer.writeAll(uf);
    }
}

fn get_field_default_value(comptime for_type: anytype) for_type {
    return switch (@typeInfo(for_type)) {
        .optional => null,
        .@"enum" => enumDefault(for_type),
        else => switch (for_type) {
            bool => false,
            i32, i64, i8, i16, u8, u32, u64, f32, f64 => 0,
            []const u8 => &.{},
            else => undefined,
        },
    };
}

pub inline fn internal_init(comptime T: type, value: *T) void {
    if (comptime @typeInfo(T) != .@"struct") {
        @compileError(std.fmt.comptimePrint(
            "Invalid internal init type {s}",
            .{@typeName(T)},
        ));
    }
    @setEvalBranchQuota(comptime evalBranchQuotaFor(T));
    const struct_info = @typeInfo(T).@"struct";
    inline for (struct_info.field_names, struct_info.field_types, struct_info.field_attrs) |field_name, Field, field_attrs| {
        if (comptime !@hasField(@TypeOf(T._desc_table), field_name)) {
            if (field_attrs.defaultValue(Field)) |val| {
                @field(value, field_name) = val;
            }
            continue;
        }
        switch (comptime @field(T._desc_table, field_name).ftype) {
            .@"enum", .scalar => {
                if (field_attrs.defaultValue(Field)) |val| {
                    @field(value, field_name) = val;
                } else {
                    @field(value, field_name) =
                        get_field_default_value(Field);
                }
            },
            .submessage => {
                @field(value, field_name) = null;
            },
            .oneof => {
                @field(value, field_name) = null;
            },
            .repeated, .packed_repeated => {
                @field(value, field_name) = .empty;
            },
        }
    }
}

/// Generic init function. All required fields will be forcibly initialized by
/// their protobuf field type default values. Prefer standard struct
/// initialization `... = .{}` whenever possible.
pub fn init(comptime T: type, allocator: std.mem.Allocator) std.mem.Allocator.Error!T {
    @setEvalBranchQuota(comptime evalBranchQuotaFor(T));
    switch (comptime @typeInfo(@TypeOf(T))) {
        .pointer => |p| {
            const value = try allocator.create(p.child);
            internal_init(p.child, value);
            return value;
        },
        else => {
            var value: T = undefined;
            internal_init(T, &value);
            return value;
        },
    }
}

/// Generic function to deeply duplicate a message using a new allocator.
/// The original parameter is constant
pub fn dupe(comptime T: type, original: T, allocator: std.mem.Allocator) std.mem.Allocator.Error!T {
    @setEvalBranchQuota(comptime evalBranchQuotaFor(T));

    // Start from an empty message, so that the copies made so far can be
    // released with `deinit` when a later one fails.
    var result: T = undefined;
    internal_init(T, &result);
    errdefer deinit(allocator, &result);

    const struct_info = @typeInfo(T).@"struct";
    inline for (struct_info.field_names) |field_name| {
        if (comptime !@hasField(@TypeOf(T._desc_table), field_name)) continue;
        @field(result, field_name) = try dupeField(original, field_name, @field(T._desc_table, field_name).ftype, allocator);
    }
    if (comptime @hasField(T, "_unknown_fields")) {
        result._unknown_fields = try allocator.dupe(u8, original._unknown_fields);
    }
    if (comptime @hasField(T, "_extensions")) {
        result._extensions = try original._extensions.dupe(allocator);
    }

    return result;
}

/// Internal dupe function for a specific field
fn dupeField(
    original: anytype,
    comptime field_name: []const u8,
    comptime ftype: FieldType,
    allocator: std.mem.Allocator,
) std.mem.Allocator.Error!@TypeOf(@field(original, field_name)) {
    switch (ftype) {
        .@"enum" => return @field(original, field_name),
        .scalar => |scalar| switch (scalar) {
            .string, .bytes => {
                const Original = @TypeOf(original);
                const Field = comptime @FieldType(Original, field_name);
                const field_ti = comptime @typeInfo(Field);
                if (comptime Field == []const u8) {
                    if (comptime @typeInfo(Original) == .@"struct") {
                        const field_info = std.meta.fieldInfo(
                            Original,
                            @field(std.meta.FieldEnum(Original), field_name),
                        );
                        if (comptime field_info.attrs.defaultValue(Field)) |val| {
                            if (val.ptr == @field(original, field_name).ptr) {
                                return val;
                            }
                        }
                    }
                    return try allocator.dupe(u8, @field(original, field_name));
                } else switch (comptime field_ti) {
                    .optional => |o| {
                        if (@field(original, field_name)) |val| {
                            if (comptime o.child == []const u8) {
                                if (comptime @typeInfo(Original) == .@"struct") {
                                    const field_info = std.meta.fieldInfo(
                                        Original,
                                        @field(std.meta.FieldEnum(Original), field_name),
                                    );
                                    if (comptime field_info.attrs.defaultValue(Field)) |default_opt| {
                                        if (comptime default_opt) |default| {
                                            if (default.ptr == val.ptr) {
                                                return default;
                                            }
                                        }
                                    }
                                }
                                return try allocator.dupe(u8, val);
                            } else {
                                @compileError(std.fmt.comptimePrint(
                                    "invalid string/bytes type {s}",
                                    .{@typeName(Field)},
                                ));
                            }
                        } else {
                            return null;
                        }
                    },
                    else => @compileError(std.fmt.comptimePrint(
                        "invalid string/bytes type {s}",
                        .{@typeName(Field)},
                    )),
                }
            },
            else => return @field(original, field_name),
        },
        .repeated => |repeated| {
            const capacity = @field(original, field_name).items.len;
            var list = try @TypeOf(@field(original, field_name)).initCapacity(allocator, capacity);
            // The capacity is reserved, so only the copy of an element can fail.
            switch (repeated) {
                .submessage => {
                    errdefer {
                        for (list.items) |*item| item.deinit(allocator);
                        list.deinit(allocator);
                    }
                    for (@field(original, field_name).items) |item| {
                        list.appendAssumeCapacity(try item.dupe(allocator));
                    }
                },
                .scalar => |scalar| switch (scalar) {
                    .string, .bytes => {
                        errdefer {
                            for (list.items) |item| allocator.free(item);
                            list.deinit(allocator);
                        }
                        for (@field(original, field_name).items) |item| {
                            list.appendAssumeCapacity(try allocator.dupe(u8, item));
                        }
                    },
                    else => list.appendSliceAssumeCapacity(@field(original, field_name).items),
                },
                .@"enum" => list.appendSliceAssumeCapacity(@field(original, field_name).items),
            }
            return list;
        },
        .packed_repeated => {
            const capacity = @field(original, field_name).items.len;
            var list = try @TypeOf(@field(original, field_name)).initCapacity(allocator, capacity);

            for (@field(original, field_name).items) |item| {
                try list.append(allocator, item);
            }

            return list;
        },
        .submessage => {
            const Field = comptime @TypeOf(@field(original, field_name));
            const field_ti = comptime @typeInfo(Field);
            switch (comptime field_ti) {
                .optional => |o| {
                    if (@field(original, field_name)) |val| {
                        const Inner = o.child;
                        const inner_ti = comptime @typeInfo(Inner);
                        switch (comptime inner_ti) {
                            .@"struct" => {
                                return try val.dupe(allocator);
                            },
                            // Handle self-referential submessage
                            .pointer => |p| {
                                std.debug.assert(p.size == .one);
                                const result = try allocator.create(p.child);
                                errdefer allocator.destroy(result);
                                result.* = try val.dupe(allocator);
                                return result;
                            },
                            else => @compileError(std.fmt.comptimePrint(
                                "invalid submessage type {s}",
                                .{@typeName(Field)},
                            )),
                        }
                    } else {
                        return null;
                    }
                },
                // Handle self-referential submessage in "oneof"; non-optional
                // struct pointer in union.
                // Submessages in unions may be non-optional in proto3 and
                // editions, as submessages always have an explicit presence.
                // As such, an "empty" submessage cannot be sent, and the lack
                // of a sent submessage/other union field will be interpreted
                // as the union itself being null.
                .pointer => |p| {
                    comptime std.debug.assert(p.size == .one);
                    const result = try allocator.create(p.child);
                    errdefer allocator.destroy(result);
                    result.* = try @field(original, field_name).dupe(allocator);
                    return result;
                },
                // Handle submessage in "oneof"; non-optional struct in union.
                // Submessages in unions will be non-optional in proto3 and
                // editions, as submessages always have an explicit presence.
                // As such, an "empty" submessage cannot be sent, and the lack
                // of a sent submessage/other union field will be interpreted
                // as the union itself being null.
                .@"struct" => {
                    return try @field(original, field_name).dupe(allocator);
                },
                else => @compileError(std.fmt.comptimePrint(
                    "invalid submessage type {s}",
                    .{@typeName(Field)},
                )),
            }
        },
        .oneof => |one_of| {
            // if the value is set, inline-iterate over the possible oneofs
            if (@field(original, field_name)) |union_value| {
                const active = @tagName(union_value);
                const union_info = @typeInfo(@TypeOf(one_of._desc_table)).@"struct";
                inline for (union_info.field_names) |union_field_name| {
                    // and if one matches the actual tagName of the union
                    if (std.mem.eql(u8, union_field_name, active)) {
                        // deinit the current value
                        const value = try dupeField(union_value, union_field_name, @field(one_of._desc_table, union_field_name).ftype, allocator);

                        return @unionInit(one_of, union_field_name, value);
                    }
                }
            }
            return null;
        },
    }
}

/// Generic deinit function. Properly cleans any field required. Meant to be embedded in generated structs.
pub fn deinit(allocator: std.mem.Allocator, data: anytype) void {
    @setEvalBranchQuota(comptime evalBranchQuotaFor(@TypeOf(data)));

    const T = @typeInfo(@TypeOf(data)).pointer.child;

    const struct_info = @typeInfo(T).@"struct";
    inline for (struct_info.field_names) |field_name| {
        if (comptime !@hasField(@TypeOf(T._desc_table), field_name)) continue;
        deinitField(allocator, data, field_name);
    }
    if (comptime @hasField(T, "_unknown_fields")) {
        if (data._unknown_fields.len > 0) allocator.free(data._unknown_fields);
    }
    if (comptime @hasField(T, "_extensions")) {
        data._extensions.deinit(allocator);
    }
}

/// Deinitialize active `oneof` field, if exists. Sets field to null.
pub fn deinitOneof(
    ptr_opt_oneof_field: anytype,
    allocator: std.mem.Allocator,
) void {
    const ptr_opt_ti = @typeInfo(@TypeOf(ptr_opt_oneof_field));
    comptime std.debug.assert(ptr_opt_ti == .pointer);
    const opt_ti = @typeInfo(ptr_opt_ti.pointer.child);
    comptime std.debug.assert(opt_ti == .optional);
    const Oneof = opt_ti.optional.child;
    comptime std.debug.assert(@TypeOf(ptr_opt_oneof_field) == *?Oneof);
    comptime std.debug.assert(@typeInfo(Oneof) == .@"union");

    if (ptr_opt_oneof_field.* == null) return;
    defer ptr_opt_oneof_field.* = null;

    switch (ptr_opt_oneof_field.*.?) {
        inline else => |*active| {
            const Active = @TypeOf(active.*);
            if (comptime Active == []const u8) {
                allocator.free(active.*);
            }
            // Non-string pointer field must be self-referential submessage.
            else if (comptime @typeInfo(Active) == .pointer) {
                active.*.deinit(allocator);
                allocator.destroy(active.*);
            }
            // Submessage field.
            else if (comptime @typeInfo(Active) == .@"struct") {
                active.deinit(allocator);
            }
        },
    }
}

pub fn deinitField(
    allocator: std.mem.Allocator,
    root: anytype,
    comptime field_name: []const u8,
) void {
    const Root = if (comptime @typeInfo(@TypeOf(root)) == .pointer)
        @typeInfo(@TypeOf(root)).pointer.child
    else
        @TypeOf(root);
    const root_ti = @typeInfo(Root);
    const desc: FieldDescriptor = @field(Root._desc_table, field_name);
    const Field = @FieldType(Root, field_name);
    const ti = @typeInfo(Field);

    comptime std.debug.assert(root_ti == .@"struct" or root_ti == .@"union");

    switch (comptime ti) {
        .bool, .int, .@"enum", .float => {},
        .pointer => |p| {
            const child_ti = @typeInfo(p.child);
            switch (p.size) {
                .one => {
                    comptime std.debug.assert(child_ti == .@"struct");
                    comptime std.debug.assert(desc.ftype == .submessage);
                    @field(root, field_name).deinit(allocator);
                    allocator.destroy(@field(root, field_name));
                },
                .slice => {
                    comptime std.debug.assert(
                        // TODO: Use slices instead of `ArrayListUnmanaged`
                        // for (packed) lists.
                        // desc.ftype == .repeated or
                        // desc.ftype == .packed_repeated or
                        (desc.ftype == .scalar and
                            (desc.ftype.scalar == .string or desc.ftype.scalar == .bytes)),
                    );
                    const slc: []const p.child = @field(root, field_name);
                    if (slc.len == 0) return;

                    if (comptime root_ti == .@"struct") {
                        const field_info = comptime std.meta.fieldInfo(
                            Root,
                            @field(std.meta.FieldEnum(Root), field_name),
                        );

                        if (comptime field_info.attrs.defaultValue(Field)) |default| {
                            if (comptime default.len > 0) {
                                if (default.ptr == slc.ptr) return;
                            }
                        }
                    }

                    switch (comptime child_ti) {
                        .@"struct" => {
                            // Maps cannot be repeated; this is guaranteed
                            // to be a slice of submessages.
                            comptime std.debug.assert(desc.ftype == .repeated);
                            for (slc) |*item| {
                                item.deinit(allocator);
                            }
                        },
                        .pointer => |pi| {
                            // `repeated` cannot be directly nested; this
                            // is guaranteed to be `string` or `bytes`.
                            comptime std.debug.assert(pi.child == u8);
                            for (slc) |item| {
                                if (item.len > 0) allocator.free(item);
                            }
                        },
                        .bool, .int, .@"enum", .float => {},
                        else => unreachable,
                    }

                    allocator.free(slc);
                },
                .many, .c => unreachable,
            }
        },
        .optional => |o| {
            if (@field(root, field_name) == null) return;
            const child_ti = @typeInfo(o.child);
            switch (comptime child_ti) {
                .pointer => |p| {
                    if (comptime p.size == .one) {
                        comptime std.debug.assert(@typeInfo(p.child) == .@"struct");
                        comptime std.debug.assert(desc.ftype == .submessage);

                        @field(root, field_name).?.deinit(allocator);
                        allocator.destroy(@field(root, field_name).?);
                    } else if (comptime p.size == .slice) {
                        // Only strings/bytes may be optional slices. Lists
                        // and packed lists cannot be optional.
                        comptime std.debug.assert(p.child == u8);

                        if (comptime root_ti == .@"struct") {
                            const field_info = comptime std.meta.fieldInfo(
                                Root,
                                @field(std.meta.FieldEnum(Root), field_name),
                            );

                            if (comptime field_info.attrs.defaultValue(Field)) |default| {
                                if (comptime default != null and default.?.len > 0) {
                                    if (default.?.ptr == @field(root, field_name).?.ptr) return;
                                }
                            }
                        }

                        if (@field(root, field_name).?.len > 0)
                            allocator.free(@field(root, field_name).?);
                    } else unreachable;
                },
                .@"struct" => {
                    // If arraylist, also free items inside.
                    if (comptime desc.ftype == .repeated or desc.ftype == .packed_repeated) {
                        const ListItem = @typeInfo(@FieldType(o.child, "items")).pointer.child;
                        switch (comptime @typeInfo(ListItem)) {
                            .pointer => {
                                std.debug.assert(ListItem == []const u8);
                                for (@field(root, field_name).?.items) |item| {
                                    if (item.len > 0) allocator.free(item);
                                }
                            },
                            .@"struct" => {
                                for (@field(root, field_name).?.items) |*item| {
                                    item.deinit(allocator);
                                }
                            },
                            .bool, .@"enum", .float, .int => {},
                            else => unreachable,
                        }
                    }
                    @field(root, field_name).?.deinit(allocator);
                },
                .@"union" => {
                    switch (@field(root, field_name).?) {
                        inline else => |_, active| {
                            deinitField(allocator, &@field(root, field_name).?, @tagName(active));
                        },
                    }
                },
                .@"enum", .bool, .int, .float => {},
                else => unreachable,
            }
        },
        // Maps, `oneof` submessages, and `ArrayListUnmanaged`s
        .@"struct" => {
            // If arraylist, also free items inside.
            if (comptime desc.ftype == .repeated or desc.ftype == .packed_repeated) {
                const ListItem = @typeInfo(@FieldType(Field, "items")).pointer.child;
                switch (comptime @typeInfo(ListItem)) {
                    .pointer => {
                        std.debug.assert(ListItem == []const u8);
                        for (@field(root, field_name).items) |item| {
                            if (item.len > 0) allocator.free(item);
                        }
                    },
                    .@"struct" => {
                        for (@field(root, field_name).items) |*item| {
                            item.deinit(allocator);
                        }
                    },
                    .bool, .@"enum", .float, .int => {},
                    else => unreachable,
                }
            }
            @field(root, field_name).deinit(allocator);
        },
        else => unreachable,
    }
}

// decoding

/// Enum describing if described data is raw (<u64) data or a byte slice.
const ExtractedDataTag = enum {
    RawValue,
    Slice,
};

/// Union enclosing either a u64 raw value, or a byte slice.
const ExtractedData = union(ExtractedDataTag) { RawValue: u64, Slice: []const u8 };

/// Unit of extracted data from a stream
const Extracted = struct { tag: wire.Tag, field_number: u32, data: ExtractedData };

/// Decoded varint value generic type
fn DecodedVarint(comptime T: type) type {
    return struct {
        value: T,
        size: usize,
    };
}

/// Decodes a varint from a slice, to type T.
fn decode_varint(comptime T: type, input: []const u8) DecodingError!DecodedVarint(T) {
    var index: usize = 0;
    const len: usize = input.len;

    var shift: u32 = 0;
    var value: T = 0;
    while (true) {
        if (index >= len) return error.NotEnoughData;
        const b = input[index];
        if (shift >= @bitSizeOf(T)) {
            // We are casting more bits than the type can handle
            // It means the "@intCast(shift)" will throw a fatal error
            return error.InvalidInput;
        }
        value += (@as(T, input[index] & 0x7F)) << (@as(std.math.Log2Int(T), @intCast(shift)));
        index += 1;
        if (b >> 7 == 0) break;
        shift += 7;
    }

    return DecodedVarint(T){
        .value = value,
        .size = index,
    };
}

/// Decodes a fixed value to type T
fn decode_fixed(comptime T: type, slice: []const u8) T {
    const result_base: type = switch (@bitSizeOf(T)) {
        32 => u32,
        64 => u64,
        else => @compileError("can only manage 32 or 64 bit sizes"),
    };
    var result: result_base = 0;

    for (slice, 0..) |byte, index| {
        result += @as(result_base, @intCast(byte)) << (@as(std.math.Log2Int(result_base), @intCast(index * 8)));
    }

    return switch (T) {
        u32, u64 => result,
        else => @as(T, @bitCast(result)),
    };
}

/// public decoding function meant to be embedded in message structures
/// Iterates over the input and try to fill the resulting structure accordingly.
pub fn decode(
    comptime T: type,
    reader: *std.Io.Reader,
    allocator: std.mem.Allocator,
) (DecodingError || std.Io.Reader.Error || std.mem.Allocator.Error)!T {
    return decodeWithOptions(T, reader, allocator, .{});
}

/// Options of `decodeWithOptions` and `json.decodeWithOptions`.
pub const DecodeOptions = struct {
    /// Known extensions. Without them, extensions are kept as raw fields and
    /// only decoded by `Extension.get`. With them, known extensions are
    /// validated while decoding, and can be decoded from JSON.
    extensions: ?*const ExtensionRegistry = null,
    /// How deeply messages and groups may nest below the decoded message.
    /// Deeper input fails with `error.InvalidInput` (`error.SyntaxError` for
    /// JSON, where messages and `google.protobuf.Value`s are bounded
    /// separately), so hostile input cannot exhaust the stack.
    recursion_limit: u32 = wire.default_recursion_limit,
    /// Bytes read at a time when a length-delimited value is longer than
    /// what the reader holds. Memory for such a value grows with the bytes
    /// that arrive, at most this far ahead of them, so a length prefix
    /// larger than the input fails before anything near that size is
    /// allocated. Not used when decoding JSON.
    read_chunk: usize = wire.default_read_chunk,
};

/// Like `decode`, with options.
pub fn decodeWithOptions(
    comptime T: type,
    reader: *std.Io.Reader,
    allocator: std.mem.Allocator,
    options: DecodeOptions,
) (DecodingError || std.Io.Reader.Error || std.mem.Allocator.Error)!T {
    @setEvalBranchQuota(comptime evalBranchQuotaFor(T));

    var result: T = undefined;
    internal_init(T, &result);
    errdefer deinit(allocator, &result);

    _ = try wire.decodeMessage(&result, allocator, reader, .{
        .extensions = options.extensions,
        .recursion_limit = options.recursion_limit,
        .read_chunk = options.read_chunk,
    });

    return result;
}

test "get varint" {
    var w: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer w.deinit();

    try writeVarint(&w.writer, @as(i32, 0x12c), .int32);
    try writeVarint(&w.writer, @as(i32, 0x0), .int32);
    try writeVarint(&w.writer, @as(i32, 0x1), .int32);
    try writeVarint(&w.writer, @as(i32, 0xA1), .int32);
    try writeVarint(&w.writer, @as(i32, 0xFF), .int32);

    try std.testing.expectEqualSlices(
        u8,
        &[_]u8{ 0b10101100, 0b00000010, 0x0, 0x1, 0xA1, 0x1, 0xFF, 0x01 },
        w.written(),
    );
}

test writeRawVarint {
    var w: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer w.deinit();

    try writeRawVarint(&w.writer, 3);

    try std.testing.expectEqualSlices(u8, &[_]u8{0x03}, w.written());
    try writeRawVarint(&w.writer, 1);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x3, 0x1 }, w.written());
    try writeRawVarint(&w.writer, 0);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x3, 0x1, 0x0 }, w.written());
    try writeRawVarint(&w.writer, 0x80);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x3, 0x1, 0x0, 0x80, 0x1 }, w.written());
    try writeRawVarint(&w.writer, 0xffffffff);
    try std.testing.expectEqualSlices(u8, &[_]u8{
        0x3,
        0x1,
        0x0,
        0x80,
        0x1,
        0xFF,
        0xFF,
        0xFF,
        0xFF,
        0x0F,
    }, w.written());
}

/// A writer without a buffer, like an unbuffered file, or with the buffer
/// given to `buffered`: it records the bytes it is given, and how many times it
/// is drained.
const Recording = struct {
    writer: std.Io.Writer = .{ .buffer = &.{}, .vtable = &.{ .drain = drain } },
    bytes: std.ArrayList(u8) = .empty,
    drains: usize = 0,

    fn buffered(buffer: []u8) Recording {
        return .{ .writer = .{ .buffer = buffer, .vtable = &.{ .drain = drain } } };
    }

    fn deinit(self: *Recording) void {
        self.bytes.deinit(std.testing.allocator);
    }

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *Recording = @fieldParentPtr("writer", w);
        self.drains += 1;
        self.bytes.appendSlice(std.testing.allocator, w.buffered()) catch return error.WriteFailed;
        w.end = 0;
        var n: usize = 0;
        for (data[0 .. data.len - 1]) |bytes| {
            self.bytes.appendSlice(std.testing.allocator, bytes) catch return error.WriteFailed;
            n += bytes.len;
        }
        const last = data[data.len - 1];
        for (0..splat) |_| {
            self.bytes.appendSlice(std.testing.allocator, last) catch return error.WriteFailed;
        }
        return n + last.len * splat;
    }
};

test "writeRawVarint: a fixed buffer with fewer than 10 bytes left" {
    var buffer: [3]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try writeRawVarint(&w, 0x80);
    try writeRawVarint(&w, 0x01);
    try std.testing.expectEqualSlices(u8, &.{ 0x80, 0x01, 0x01 }, w.buffered());
    try std.testing.expectError(error.WriteFailed, writeRawVarint(&w, 0x80));
}

test "writeRawVarint: an unbuffered writer" {
    var recording: Recording = .{};
    defer recording.deinit();
    try writeRawVarint(&recording.writer, 0xffffffff);
    try std.testing.expectEqualSlices(u8, &.{ 0xFF, 0xFF, 0xFF, 0xFF, 0x0F }, recording.bytes.items);
}

test "writeFixed: an unbuffered writer" {
    var recording: Recording = .{};
    defer recording.deinit();
    try writeFixed(&recording.writer, @as(f64, 1.5));
    try writeFixed(&recording.writer, @as(u32, 0x01020304));
    var expected: [12]u8 = undefined;
    std.mem.writeInt(u64, expected[0..8], @bitCast(@as(f64, 1.5)), .little);
    expected[8..12].* = .{ 4, 3, 2, 1 };
    try std.testing.expectEqualSlices(u8, &expected, recording.bytes.items);
}

test "writeFixed: a fixed buffer one byte too small" {
    var buffer: [3]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try std.testing.expectError(error.WriteFailed, writeFixed(&w, @as(u32, 1)));
}

test "encode and decode multiple varints" {
    var w: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer w.deinit();

    const list = &[_]u64{ 0, 1, 2, 3, 199, 0xff, 0xfa, 1231313, 999288361, 0, 0xfffffff, 0x80808080, 0xffffffff };

    for (list) |num|
        try writeVarint(&w.writer, num, .uint64);

    var reader: std.Io.Reader = .fixed(w.written());
    for (list) |num| {
        const decoded, _ = try wire.decodeScalar(.uint64, &reader);
        try std.testing.expectEqual(num, decoded);
    }
}

test "decode fixed" {
    const u_32 = [_]u8{ 2, 0, 0, 0 };
    const u_32_result: u32 = 2;
    try std.testing.expectEqual(u_32_result, decode_fixed(u32, &u_32));

    const u_64 = [_]u8{ 1, 0, 0, 0, 0, 0, 0, 0 };
    const u_64_result: u64 = 1;
    try std.testing.expectEqual(u_64_result, decode_fixed(u64, &u_64));

    const i_32 = [_]u8{ 0xFF, 0xFF, 0xFF, 0xFF };
    const i_32_result: i32 = -1;
    try std.testing.expectEqual(i_32_result, decode_fixed(i32, &i_32));

    const i_64 = [_]u8{ 0xFE, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };
    const i_64_result: i64 = -2;
    try std.testing.expectEqual(i_64_result, decode_fixed(i64, &i_64));

    const f_32 = [_]u8{ 0x00, 0x00, 0xa0, 0x40 };
    const f_32_result: f32 = 5.0;
    try std.testing.expectEqual(f_32_result, decode_fixed(f32, &f_32));

    const f_64 = [_]u8{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x14, 0x40 };
    const f_64_result: f64 = 5.0;
    try std.testing.expectEqual(f_64_result, decode_fixed(f64, &f_64));
}

test "zigzag i32 - encode" {
    var w: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer w.deinit();

    const input = "\xE7\x07";

    // -500 (.ZigZag)  encodes to {0xE7,0x07} which equals to 999 (.Simple)

    try writeAsVarint(&w.writer, @as(i32, -500), .sint32);
    try std.testing.expectEqualSlices(u8, input, w.written());
}

test "zigzag i64 - encode" {
    var w: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer w.deinit();

    const input = "\xE7\x07";

    // -500 (.ZigZag)  encodes to {0xE7,0x07} which equals to 999 (.Simple)

    try writeAsVarint(&w.writer, @as(i64, -500), .sint64);
    try std.testing.expectEqualSlices(u8, input, w.written());
}

test "incorrect data - decode" {
    const input = "\xFF\xFF\xFF\xFF\xFF\x01";
    const value = decode_varint(u32, input);

    try std.testing.expectError(error.InvalidInput, value);
}

/// A message holding a `Sub` at field 1.
fn Holding(comptime Sub: type) type {
    return struct {
        sub: ?Sub = null,
        pub const _desc_table = .{ .sub = fd(1, .submessage) };

        /// For `decode`, which frees the submessages it fails to decode.
        pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            deinitMessage(allocator, self);
        }
    };
}

const deinitMessage = deinit;

/// A message of one packed list, field 1.
fn PackedList(comptime T: type, comptime repeated: FieldType.Repeated) type {
    return struct {
        list: std.ArrayList(T) = .empty,
        pub const _desc_table = .{ .list = fd(1, .{ .packed_repeated = repeated }) };
    };
}

/// Encodes `items` as a packed list of field 1, with an allocator that fails
/// every allocation, and expects `expected`.
fn expectPackedList(
    comptime T: type,
    comptime repeated: FieldType.Repeated,
    items: []T,
    expected: []const u8,
) !void {
    const message: PackedList(T, repeated) = .{ .list = .fromOwnedSlice(items) };
    var buffer: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try encode(&w, std.testing.failing_allocator, message);
    try std.testing.expectEqualSlices(u8, expected, w.buffered());
}

test "encode: at compile time, into a buffer of the exact size" {
    const Message = struct {
        id: u32 = 1,
        count: u32 = 7,
        pub const _desc_table = .{
            .id = fd(1, .{ .scalar = .fixed32 }),
            .count = fd(2, .{ .scalar = .uint32 }),
        };
    };
    // The last varint is written with less than 10 bytes left.
    const encoded = comptime encoded: {
        var buffer: [7]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buffer);
        encode(&w, std.testing.failing_allocator, Message{}) catch unreachable;
        break :encoded buffer;
    };
    try std.testing.expectEqualSlices(u8, "\x0d\x01\x00\x00\x00\x10\x07", &encoded);

    // A fixed value without room fails, as at run time.
    const failed = comptime failed: {
        var buffer: [3]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buffer);
        break :failed writeFixed(&w, @as(u32, 1)) == error.WriteFailed;
    };
    try std.testing.expect(failed);
}

test "varintSize: every boundary" {
    const cases = [_]struct { u64, usize }{
        .{ 0, 1 },        .{ 127, 1 },                   .{ 128, 2 },
        .{ 16383, 2 },    .{ 16384, 3 },                 .{ std.math.maxInt(u32), 5 },
        .{ 1 << 63, 10 }, .{ std.math.maxInt(u64), 10 },
    };
    for (cases) |case| try std.testing.expectEqual(case[1], varintSize(case[0]));
}

test "packed varint list: negative int32 and enum values" {
    const expected = "\x0a\x0b\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01\x01";
    var ints = [_]i32{ -1, 1 };
    try expectPackedList(i32, .{ .scalar = .int32 }, &ints, expected);
    const Signed = enum(i32) { minus_one = -1, one = 1, _ };
    var enums = [_]Signed{ .minus_one, .one };
    try expectPackedList(Signed, .@"enum", &enums, expected);
}

test "packed varint list: sint32 and sint64" {
    // Zigzag: 1, 2, 127, 128.
    const expected = "\x0a\x05\x01\x02\x7f\x80\x01";
    var small = [_]i32{ -1, 1, -64, 64 };
    try expectPackedList(i32, .{ .scalar = .sint32 }, &small, expected);
    var large = [_]i64{ -1, 1, -64, 64 };
    try expectPackedList(i64, .{ .scalar = .sint64 }, &large, expected);
}

test "packed fixed list: doubles" {
    var doubles = [_]f64{ 1.5, -0.0 };
    var expected: [18]u8 = undefined;
    expected[0..2].* = .{ 0x0a, 16 };
    std.mem.writeInt(u64, expected[2..10], @bitCast(@as(f64, 1.5)), .little);
    std.mem.writeInt(u64, expected[10..18], @bitCast(@as(f64, -0.0)), .little);
    try expectPackedList(f64, .{ .scalar = .double }, &doubles, &expected);
}

test "packed varint list: an unbuffered writer drains once per 256 bytes" {
    var items: [1000]i32 = @splat(300);
    const message: PackedList(i32, .{ .scalar = .int32 }) = .{ .list = .fromOwnedSlice(&items) };
    var recording: Recording = .{};
    defer recording.deinit();
    try encode(&recording.writer, std.testing.failing_allocator, message);

    // The tag, 2000 as a varint, then 300 as a varint a thousand times.
    try std.testing.expectEqualSlices(u8, "\x0a\xd0\x0f", recording.bytes.items[0..3]);
    for (0..1000) |i| {
        try std.testing.expectEqualSlices(u8, "\xac\x02", recording.bytes.items[3 + 2 * i ..][0..2]);
    }
    try std.testing.expectEqual(2003, recording.bytes.items.len);
    // One drain for the tag, one per byte of the length, then one per chunk:
    // the buffer of 256 bytes is written once it has less than 10 bytes left,
    // here every 248 bytes (124 varints of 2 bytes).
    try std.testing.expectEqual(1 + 2 + 9, recording.drains);
}

test "packed varint list: a fixed buffer of the exact size" {
    // -1 sign-extended to 10 bytes comes last: exactly 10 bytes are left for
    // it, and 9 in a buffer one byte shorter.
    const expected = "\x0a\x0d\x01\xac\x02\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01";
    var items = [_]i32{ 1, 300, -1 };
    const message: PackedList(i32, .{ .scalar = .int32 }) = .{ .list = .fromOwnedSlice(&items) };

    var buffer: [expected.len]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try encode(&w, std.testing.failing_allocator, message);
    try std.testing.expectEqualSlices(u8, expected, w.buffered());

    w = .fixed(buffer[0 .. expected.len - 1]);
    try std.testing.expectError(error.WriteFailed, encode(&w, std.testing.failing_allocator, message));
}

test "packed varint list: writers with a buffer of 10 to 16 bytes" {
    // Varints of 1 to 3 bytes, so that the buffer fills at every offset.
    var items: [1000]u32 = undefined;
    for (&items, 0..) |*item, i| item.* = @intCast(i * i);
    const message: PackedList(u32, .{ .scalar = .uint32 }) = .{ .list = .fromOwnedSlice(&items) };

    var expected: std.Io.Writer.Allocating = try .initCapacity(std.testing.allocator, 4096);
    defer expected.deinit();
    try encode(&expected.writer, std.testing.failing_allocator, message);

    for (10..17) |size| {
        var buffer: [16]u8 = undefined;
        var recording: Recording = .buffered(buffer[0..size]);
        defer recording.deinit();
        try encode(&recording.writer, std.testing.failing_allocator, message);
        try recording.writer.flush();
        try std.testing.expectEqualSlices(u8, expected.written(), recording.bytes.items);
    }
}

test "packed enum list: open enum values outside the declared ones" {
    const Open = enum(i32) { zero = 0, one = 1, _ };
    var items = [_]Open{ @fromBackingInt(@intCast(-7)), @fromBackingInt(@intCast(1000)) };
    // -7 sign-extended to 10 bytes, then 1000 in 2 bytes.
    try expectPackedList(Open, .@"enum", &items, "\x0a\x0c\xf9\xff\xff\xff\xff\xff\xff\xff\xff\x01\xe8\x07");
}

test "encode: a submessage with a limit needs no allocator" {
    var ts: wkt.Timestamp = .{ .seconds = 1, .nanos = 2 };
    var buffer: [16]u8 = undefined;

    var w: std.Io.Writer = .fixed(&buffer);
    try encode(&w, std.testing.failing_allocator, Holding(wkt.Timestamp){ .sub = ts });
    try std.testing.expectEqualSlices(u8, "\x0a\x04\x08\x01\x10\x02", w.buffered());

    // Through a pointer.
    w = .fixed(&buffer);
    try encode(&w, std.testing.failing_allocator, Holding(*wkt.Timestamp){ .sub = &ts });
    try std.testing.expectEqualSlices(u8, "\x0a\x04\x08\x01\x10\x02", w.buffered());

    // Nested.
    w = .fixed(&buffer);
    const Inner = Holding(wkt.Timestamp);
    try encode(&w, std.testing.failing_allocator, Holding(Inner){ .sub = .{ .sub = ts } });
    try std.testing.expectEqualSlices(u8, "\x0a\x06\x0a\x04\x08\x01\x10\x02", w.buffered());
}

/// A message of 29 fixed64 fields, all written: 275 bytes, its limit.
const Big = struct {
    a: u64 = 1,
    b: u64 = 1,
    c: u64 = 1,
    d: u64 = 1,
    e: u64 = 1,
    f: u64 = 1,
    g: u64 = 1,
    h: u64 = 1,
    i: u64 = 1,
    j: u64 = 1,
    k: u64 = 1,
    l: u64 = 1,
    m: u64 = 1,
    n: u64 = 1,
    o: u64 = 1,
    p: u64 = 1,
    q: u64 = 1,
    r: u64 = 1,
    s: u64 = 1,
    t: u64 = 1,
    u: u64 = 1,
    v: u64 = 1,
    w: u64 = 1,
    x: u64 = 1,
    y: u64 = 1,
    z: u64 = 1,
    aa: u64 = 1,
    ab: u64 = 1,
    ac: u64 = 1,
    pub const _desc_table = .{
        .a = fd(1, .{ .scalar = .fixed64 }),
        .b = fd(2, .{ .scalar = .fixed64 }),
        .c = fd(3, .{ .scalar = .fixed64 }),
        .d = fd(4, .{ .scalar = .fixed64 }),
        .e = fd(5, .{ .scalar = .fixed64 }),
        .f = fd(6, .{ .scalar = .fixed64 }),
        .g = fd(7, .{ .scalar = .fixed64 }),
        .h = fd(8, .{ .scalar = .fixed64 }),
        .i = fd(9, .{ .scalar = .fixed64 }),
        .j = fd(10, .{ .scalar = .fixed64 }),
        .k = fd(11, .{ .scalar = .fixed64 }),
        .l = fd(12, .{ .scalar = .fixed64 }),
        .m = fd(13, .{ .scalar = .fixed64 }),
        .n = fd(14, .{ .scalar = .fixed64 }),
        .o = fd(15, .{ .scalar = .fixed64 }),
        .p = fd(16, .{ .scalar = .fixed64 }),
        .q = fd(17, .{ .scalar = .fixed64 }),
        .r = fd(18, .{ .scalar = .fixed64 }),
        .s = fd(19, .{ .scalar = .fixed64 }),
        .t = fd(20, .{ .scalar = .fixed64 }),
        .u = fd(21, .{ .scalar = .fixed64 }),
        .v = fd(22, .{ .scalar = .fixed64 }),
        .w = fd(23, .{ .scalar = .fixed64 }),
        .x = fd(24, .{ .scalar = .fixed64 }),
        .y = fd(25, .{ .scalar = .fixed64 }),
        .z = fd(26, .{ .scalar = .fixed64 }),
        .aa = fd(27, .{ .scalar = .fixed64 }),
        .ab = fd(28, .{ .scalar = .fixed64 }),
        .ac = fd(29, .{ .scalar = .fixed64 }),
    };
};

test "encode: a writer with room for a submessage holds its encoding" {
    // 15 fields with a tag of one byte, 14 of two.
    try std.testing.expectEqual(MaxEncodedSize{ .size = 15 * 9 + 14 * 10 }, maxEncodedSize(Big));
    const Nested = Holding(Holding(Holding(Big)));
    const nested: Nested = .{ .sub = .{ .sub = .{ .sub = .{} } } };
    const ts: Holding(wkt.Timestamp) = .{ .sub = .{ .seconds = 1, .nanos = 2 } };

    var expected: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected.deinit();
    inline for (.{ Holding(Big){ .sub = .{} }, nested, ts }) |msg| {
        expected.clearRetainingCapacity();
        try encode(&expected.writer, std.testing.allocator, msg);
        // A buffer of the limit of the message, with no allocator: every
        // submessage is encoded at the end of the buffer, then moved.
        var buffer: [maxEncodedSize(@TypeOf(msg)).size]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buffer);
        try encode(&w, std.testing.failing_allocator, msg);
        try std.testing.expectEqualSlices(u8, expected.written(), w.buffered());
    }
}

test "encode: a writer one byte too small for a submessage and its length" {
    // After the tag, room for the 275 bytes of `Big` but not for its length
    // too: it is encoded in allocated memory, and the writer is then full.
    var buffer: [maxEncodedSize(Holding(Big)).size - 1]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try std.testing.expectError(error.WriteFailed, encode(&w, std.testing.allocator, Holding(Big){ .sub = .{} }));
}

test "encode: a writer without room for a submessage above 256 bytes allocates its limit once" {
    // `Holding(Big)` (278 bytes) holds `Big` (275 bytes): both above 256.
    const msg: Holding(Holding(Big)) = .{ .sub = .{ .sub = .{} } };
    var expected: [maxEncodedSize(Holding(Holding(Big))).size]u8 = undefined;
    var fixed: std.Io.Writer = .fixed(&expected);
    try encode(&fixed, std.testing.failing_allocator, msg);

    // The output grows from nothing: no room for the submessage in it.
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var counting: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    try encode(&out.writer, counting.allocator(), msg);
    try std.testing.expectEqualSlices(u8, fixed.buffered(), out.written());
    try std.testing.expectEqual(1, counting.allocations);
    try std.testing.expectEqual(maxEncodedSize(Holding(Big)).size, counting.allocated_bytes);

    // Running out of memory is reported as such.
    var buffer: [16]u8 = undefined;
    var w: std.Io.Writer.Discarding = .init(&buffer);
    try std.testing.expectError(error.OutOfMemory, encode(&w.writer, std.testing.failing_allocator, msg));
}

/// A message whose submessages all have a limit, one of them nested and one
/// through a pointer.
const Event = struct {
    id: u64 = 0,
    start: ?wkt.Timestamp = null,
    took: ?*wkt.Duration = null,
    place: ?Holding(wkt.Timestamp) = null,
    pub const _desc_table = .{
        .id = fd(1, .{ .scalar = .uint64 }),
        .start = fd(2, .submessage),
        .took = fd(3, .submessage),
        .place = fd(4, .submessage),
    };
};

test "encode: a message whose submessages have a limit allocates nothing" {
    var took: wkt.Duration = .{ .seconds = 100, .nanos = 2 };
    const event: Event = .{
        .id = 12345,
        .start = .{ .seconds = 1_700_000_000, .nanos = 5 },
        .took = &took,
        .place = .{ .sub = .{ .seconds = -1, .nanos = 7 } },
    };
    var counting: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    // `Event` itself has no limit, as it holds a pointer.
    var buffer: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try encode(&w, counting.allocator(), event);
    try std.testing.expectEqual(0, counting.allocations);
    try std.testing.expectEqual(0, counting.allocated_bytes);

    var reader: std.Io.Reader = .fixed(w.buffered());
    var decoded = try decode(Event, &reader, std.testing.allocator);
    defer deinit(std.testing.allocator, &decoded);
    try std.testing.expectEqual(event.id, decoded.id);
    try std.testing.expectEqual(event.start, decoded.start);
    try std.testing.expectEqual(took, decoded.took.?.*);
    try std.testing.expectEqual(event.place.?.sub, decoded.place.?.sub);
}

test "encode: a list of submessages with a limit allocates only what is written" {
    const gpa = std.testing.allocator;
    const Timestamps = struct {
        list: std.ArrayList(wkt.Timestamp) = .empty,
        pub const _desc_table = .{ .list = fd(1, .{ .repeated = .submessage }) };
    };
    var msg: Timestamps = .{};
    defer msg.list.deinit(gpa);
    for (0..1000) |i| try msg.list.append(gpa, .{ .seconds = @intCast(i), .nanos = 1 });

    // The length of the encoding, from a first run.
    var first: std.Io.Writer.Allocating = .init(gpa);
    defer first.deinit();
    try encode(&first.writer, gpa, msg);
    const len = first.written().len;

    // The output, made exactly that large, is the only allocation.
    var counting: std.testing.FailingAllocator = .init(gpa, .{});
    var out: std.Io.Writer.Allocating = try .initCapacity(counting.allocator(), len);
    defer out.deinit();
    try encode(&out.writer, counting.allocator(), msg);
    try std.testing.expectEqual(len, out.written().len);
    try std.testing.expectEqual(1, counting.allocations);
    try std.testing.expectEqual(len, counting.allocated_bytes);
}

test "encodeNoAlloc: into a buffer of the limit of the message" {
    const nested: Holding(Holding(Holding(Big))) = .{ .sub = .{ .sub = .{ .sub = .{} } } };
    const ts: Holding(wkt.Timestamp) = .{ .sub = .{ .seconds = 1, .nanos = 2 } };
    var expected: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected.deinit();
    inline for (.{ Holding(Big){ .sub = .{} }, nested, ts }) |msg| {
        expected.clearRetainingCapacity();
        try encode(&expected.writer, std.testing.allocator, msg);
        var buffer: [maxEncodedSize(@TypeOf(msg)).size]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buffer);
        try encodeNoAlloc(&w, msg);
        try std.testing.expectEqualSlices(u8, expected.written(), w.buffered());
        // Through a pointer.
        w = .fixed(&buffer);
        try encodeNoAlloc(&w, &msg);
        try std.testing.expectEqualSlices(u8, expected.written(), w.buffered());
    }
}

test "encodeNoAlloc: into a writer without room for the limit of the message" {
    const msg: Holding(Big) = .{ .sub = .{} };
    var expected: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected.deinit();
    try encode(&expected.writer, std.testing.allocator, msg);

    // An empty allocating writer: its allocator is its own.
    var growing: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer growing.deinit();
    try encodeNoAlloc(&growing.writer, msg);
    try std.testing.expectEqualSlices(u8, expected.written(), growing.written());

    // A buffer of the size of the message, below its limit.
    const ts: Holding(wkt.Timestamp) = .{ .sub = .{ .seconds = 1, .nanos = 2 } };
    var exact: [6]u8 = undefined;
    var w: std.Io.Writer = .fixed(&exact);
    try encodeNoAlloc(&w, ts);
    try std.testing.expectEqualSlices(u8, "\x0a\x04\x08\x01\x10\x02", w.buffered());

    // A buffer too small for the message.
    var short: [5]u8 = undefined;
    w = .fixed(&short);
    try std.testing.expectError(error.WriteFailed, encodeNoAlloc(&w, ts));
}

test encodeNoAlloc {
    // The example of the documentation.
    const Position = wkt.Timestamp;
    const position: Position = .{ .seconds = 1, .nanos = 2 };
    var buffer: [maxEncodedSize(Position).size]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try encodeNoAlloc(&writer, position);
    const bytes = writer.buffered();
    try std.testing.expectEqualSlices(u8, "\x08\x01\x10\x02", bytes);
}

test "encodeNoAlloc: after bytes already in the buffer" {
    const msg: Holding(Big) = .{ .sub = .{} };
    var expected: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected.deinit();
    try expected.writer.writeAll("head");
    try encode(&expected.writer, std.testing.allocator, msg);

    var buffer: [4 + maxEncodedSize(Holding(Big)).size]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try w.writeAll("head");
    try encodeNoAlloc(&w, msg);
    try std.testing.expectEqualSlices(u8, expected.written(), w.buffered());
}

test {
    _ = wire;
    _ = json;
    _ = stream;
    _ = wkt;
    _ = extension;
    _ = cycles;
    _ = max_size;
}
