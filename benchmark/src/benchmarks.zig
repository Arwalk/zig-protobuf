//! Encoding and decoding benchmarks over the schema and fixtures of
//! https://github.com/Arwalk/proto-benchmarks (`proto/bench.proto`,
//! `fixtures/*.bin`): a small flat message, a medium "business document" and
//! a large "telemetry batch".
//!
//! Usage: `benchmark <fixtures directory>`; `zig build benchmark` passes it.
const std = @import("std");
const builtin = @import("builtin");
const protobuf = @import("protobuf");
const zbench = @import("zbench");
const bench = @import("./generated/bench.pb.zig");

/// The allocator of the benchmarks, and of what they keep between runs.
const gpa = std.heap.smp_allocator;

/// Black hole: each run folds one number of its result into it, so that the
/// work is not optimized away.
var sink: usize = 0;

/// Encodes `msg` into an allocated buffer, with the allocator of the benchmark
/// or with an arena over it.
fn Encode(comptime T: type, comptime arena: bool) type {
    return struct {
        msg: T,

        pub fn run(self: *@This(), allocator: std.mem.Allocator) void {
            var arena_state: std.heap.ArenaAllocator = .init(allocator);
            defer arena_state.deinit();
            const a = if (arena) arena_state.allocator() else allocator;
            var w: std.Io.Writer.Allocating = .init(a);
            defer if (!arena) w.deinit();
            self.msg.encode(&w.writer, a) catch @panic("encode failed");
            sink +%= w.written().len;
        }
    };
}

/// Decodes `bytes`, with the allocator of the benchmark or with an arena over it.
fn Decode(comptime T: type, comptime arena: bool) type {
    return struct {
        bytes: []const u8,

        pub fn run(self: *@This(), allocator: std.mem.Allocator) void {
            var arena_state: std.heap.ArenaAllocator = .init(allocator);
            defer arena_state.deinit();
            const a = if (arena) arena_state.allocator() else allocator;
            var reader: std.Io.Reader = .fixed(self.bytes);
            var msg = T.decode(&reader, a) catch @panic("decode failed");
            if (!arena) msg.deinit(a);
            sink +%= @intFromPtr(&msg) & 1;
        }
    };
}

/// One fixture: its bytes, and the message they decode to.
fn Fixture(comptime T: type) type {
    return struct {
        name: []const u8,
        bytes: []const u8,
        msg: T,

        const Self = @This();

        /// Reads `<dir>/<name>.bin` at run time, so that the compiler cannot
        /// fold the data into the benchmarks.
        fn load(io: std.Io, dir: []const u8, name: []const u8) !Self {
            const path = try std.fmt.allocPrint(gpa, "{s}/{s}.bin", .{ dir, name });
            defer gpa.free(path);
            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
            var reader: std.Io.Reader = .fixed(bytes);
            const msg = try T.decode(&reader, gpa);
            // The message encodes back to as many bytes.
            var w: std.Io.Writer.Allocating = .init(gpa);
            defer w.deinit();
            try msg.encode(&w.writer, gpa);
            if (w.written().len != bytes.len) {
                std.debug.print("{s}: {d} bytes, encoded back to {d}\n", .{ path, bytes.len, w.written().len });
                return error.FixtureMismatch;
            }
            return .{ .name = name, .bytes = bytes, .msg = msg };
        }

        fn add(self: *const Self, b: *zbench.Benchmark, storage: *Storage(T)) !void {
            storage.* = .{
                .encode = .{ .msg = self.msg },
                .encode_arena = .{ .msg = self.msg },
                .decode = .{ .bytes = self.bytes },
                .decode_arena = .{ .bytes = self.bytes },
            };
            const s: *const Storage(T) = storage;
            try b.addParam(try names(self.name, "encode"), &s.encode, .{ .bytes_per_run = self.bytes.len });
            try b.addParam(try names(self.name, "encode (arena)"), &s.encode_arena, .{ .bytes_per_run = self.bytes.len });
            try b.addParam(try names(self.name, "decode"), &s.decode, .{ .bytes_per_run = self.bytes.len });
            try b.addParam(try names(self.name, "decode (arena)"), &s.decode_arena, .{ .bytes_per_run = self.bytes.len });
        }

        /// The allocations of one run of each operation, counted exactly.
        fn printAllocations(self: *const Self, storage: *Storage(T)) void {
            const ops = .{
                .{ "encode", &storage.encode },
                .{ "encode (arena)", &storage.encode_arena },
                .{ "decode", &storage.decode },
                .{ "decode (arena)", &storage.decode_arena },
            };
            inline for (ops) |op| {
                var counting: std.testing.FailingAllocator = .init(gpa, .{});
                op[1].run(counting.allocator());
                std.debug.print("{s} {s:<15} {d:>8} allocations {d:>10} bytes\n", .{
                    self.name, op[0], counting.allocations, counting.allocated_bytes,
                });
            }
        }
    };
}

fn Storage(comptime T: type) type {
    return struct {
        encode: Encode(T, false),
        encode_arena: Encode(T, true),
        decode: Decode(T, false),
        decode_arena: Decode(T, true),
    };
}

fn names(dataset: []const u8, op: []const u8) ![]const u8 {
    return std.fmt.allocPrint(gpa, "{s} {s}", .{ dataset, op });
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    // `iterate` does not compile on Windows and WASI.
    var args = try init.minimal.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.skip();
    const dir = args.next() orelse {
        std.debug.print("usage: benchmark <fixtures directory>\n", .{});
        std.process.exit(2);
    };
    if (builtin.mode == .debug) {
        std.debug.print("warning: a Debug build; use -Doptimize=fast for numbers that mean something\n", .{});
    }

    const small: Fixture(bench.SmallMessage) = try .load(io, dir, "small");
    const medium: Fixture(bench.MediumMessage) = try .load(io, dir, "medium");
    const large: Fixture(bench.LargeMessage) = try .load(io, dir, "large");

    var b = zbench.Benchmark.init(gpa, .{});
    defer b.deinit();
    var small_storage: Storage(bench.SmallMessage) = undefined;
    var medium_storage: Storage(bench.MediumMessage) = undefined;
    var large_storage: Storage(bench.LargeMessage) = undefined;
    try small.add(&b, &small_storage);
    try medium.add(&b, &medium_storage);
    try large.add(&b, &large_storage);

    try b.run(io, std.Io.File.stderr());

    std.debug.print("\n", .{});
    small.printAllocations(&small_storage);
    medium.printAllocations(&medium_storage);
    large.printAllocations(&large_storage);
    std.mem.doNotOptimizeAway(sink);
}
