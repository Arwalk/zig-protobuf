//! Encoding and decoding benchmarks over the schema and fixtures of
//! https://github.com/Arwalk/proto-benchmarks (`proto/bench.proto`,
//! `fixtures/*.bin`): a small flat message, a medium "business document" and
//! a large "telemetry batch". Two datasets are not theirs, both built in code
//! from `proto/nested.proto`: `nested`, a frame of submessages nested four deep
//! whose encoded size has a limit, and `envelope`, the same frame as a
//! submessage, above 256 bytes.
//!
//! The measurement is that of the proto-benchmarks harnesses (its
//! `docs/HARNESS.md`): runs are timed in batches of at least 10 ms, after a
//! warm-up that lasts until the speed is steady, over several rounds whose
//! median and spread are reported.
//!
//! Usage: `benchmark <fixtures directory> [options]`; `zig build benchmark`
//! passes the directory, and `zig build benchmark -- --help` the options.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const protobuf = @import("protobuf");
const bench = @import("./generated/bench.pb.zig");
const nested = @import("./generated/nested.pb.zig");
const stats = @import("stats.zig");

/// The allocator of the harness, and of the `gpa` strategy.
const gpa: Allocator = std.heap.smp_allocator;

/// Black hole: each run folds one number of its result into it, so that the
/// work is not optimized away.
var sink: u64 = 0;

/// How each run gets its memory.
const Strategy = enum {
    /// The general purpose allocator; each run frees everything it allocated,
    /// as most callers do.
    gpa,
    /// An arena, reset with `.retain_capacity` after each run: after the
    /// warm-up, runs reuse its memory and nothing is freed one by one.
    arena,
    /// A fixed buffer allocator over a preallocated slab, reset after each run.
    fixed,
};

/// The size of the slab of the `fixed` strategy. Its pages are only touched as
/// they are used.
const fixed_capacity: usize = 128 << 20;

const Operation = enum {
    /// Into a new allocated buffer.
    encode,
    /// Into a buffer of the encoded length, allocated once.
    encode_buffer,
    decode,
};

const datasets = .{
    .{ "small", bench.SmallMessage },
    .{ "medium", bench.MediumMessage },
    .{ "large", bench.LargeMessage },
    .{ "nested", nested.Frame },
    .{ "envelope", nested.Envelope },
};

/// A calibrated batch takes at least this long, so that reading the clock
/// costs little against it.
const calibration_ns: u64 = 10_000_000;
/// The warm-up is cut into probes of this length; it ends once the last
/// `steady_window` probes agree within `steady_tolerance`.
const probe_ns: u64 = 500_000_000;
const steady_window: usize = 3;
const steady_tolerance: f64 = 0.05;

const Args = struct {
    fixtures: []const u8,
    warmup_ns: u64 = 3 * std.time.ns_per_s,
    warmup_max_ns: u64 = 15 * std.time.ns_per_s,
    round_ns: u64 = std.time.ns_per_s,
    rounds: u32 = 10,
    /// Run each benchmark this many times, untimed (see `--runs`).
    runs: ?u64 = null,
    datasets: std.EnumSet(Dataset) = .full,
    operations: std.EnumSet(Operation) = .full,
    strategies: std.EnumSet(Strategy) = .full,
};

const Dataset = enum { small, medium, large, nested, envelope };

const usage =
    \\usage: benchmark <fixtures directory> [options]
    \\
    \\  --datasets a,b           of small,medium,large,nested,envelope (default: all)
    \\  --operations a,b         of encode,encode_buffer,decode (default: all)
    \\  --strategies a,b         of gpa,arena,fixed (default: all)
    \\  --warmup-seconds F       the least warm-up of each benchmark (default 3)
    \\  --warmup-max-seconds F   the most warm-up, when the speed is not steady (default 15)
    \\  --round-seconds F        the length of a timed round (default 1)
    \\  --rounds N               the number of timed rounds (default 10)
    \\  --quick                  0.2 s of warm-up and 2 rounds of 0.2 s, for a check
    \\  --runs N                 run each benchmark N times, untimed, and print nothing:
    \\                           for counting instructions (see instructions.sh)
    \\
;

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("error: " ++ fmt ++ "\n\n" ++ usage, args);
    std.process.exit(2);
}

fn parseArgs(init: std.process.Init) !Args {
    // `iterate` does not compile on Windows and WASI.
    var it = try init.minimal.args.iterateAllocator(gpa);
    defer it.deinit();
    _ = it.skip();
    var args: Args = .{ .fixtures = try gpa.dupe(u8, it.next() orelse fail("missing the fixtures directory", .{})) };
    while (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--help")) {
            std.debug.print("{s}", .{usage});
            std.process.exit(0);
        } else if (std.mem.eql(u8, arg, "--quick")) {
            args.warmup_ns = 200_000_000;
            args.warmup_max_ns = 200_000_000;
            args.round_ns = 200_000_000;
            args.rounds = 2;
            continue;
        }
        const value = it.next() orelse fail("missing the value of {s}", .{arg});
        if (std.mem.eql(u8, arg, "--datasets")) {
            args.datasets = parseSet(Dataset, value);
        } else if (std.mem.eql(u8, arg, "--operations")) {
            args.operations = parseSet(Operation, value);
        } else if (std.mem.eql(u8, arg, "--strategies")) {
            args.strategies = parseSet(Strategy, value);
        } else if (std.mem.eql(u8, arg, "--warmup-seconds")) {
            args.warmup_ns = parseSeconds(arg, value);
        } else if (std.mem.eql(u8, arg, "--warmup-max-seconds")) {
            args.warmup_max_ns = parseSeconds(arg, value);
        } else if (std.mem.eql(u8, arg, "--round-seconds")) {
            args.round_ns = parseSeconds(arg, value);
        } else if (std.mem.eql(u8, arg, "--runs")) {
            args.runs = std.fmt.parseInt(u64, value, 10) catch fail("bad --runs {s}", .{value});
        } else if (std.mem.eql(u8, arg, "--rounds")) {
            args.rounds = std.fmt.parseInt(u32, value, 10) catch fail("bad --rounds {s}", .{value});
            if (args.rounds == 0) fail("--rounds must be at least 1", .{});
        } else {
            fail("unknown argument {s}", .{arg});
        }
    }
    return args;
}

/// A comma separated list of the values of `E`.
fn parseSet(comptime E: type, list: []const u8) std.EnumSet(E) {
    var set: std.EnumSet(E) = .empty;
    var it = std.mem.splitScalar(u8, list, ',');
    while (it.next()) |item| {
        if (item.len == 0) continue;
        set.insert(std.meta.stringToEnum(E, item) orelse fail("unknown value {s}", .{item}));
    }
    return set;
}

fn parseSeconds(flag: []const u8, value: []const u8) u64 {
    const seconds = std.fmt.parseFloat(f64, value) catch fail("bad {s} {s}", .{ flag, value });
    // `@intFromFloat` of a negative or infinite value is illegal behavior.
    if (!std.math.isFinite(seconds) or seconds < 0 or seconds > 1e6) fail("{s} must be between 0 and 1e6 seconds, found {s}", .{ flag, value });
    return @intFromFloat(seconds * std.time.ns_per_s);
}

fn nowNs(io: Io) u64 {
    return @intCast(Io.Clock.awake.now(io).nanoseconds);
}

/// The memory of the runs of one benchmark (see `Strategy`).
fn Scratch(comptime strategy: Strategy) type {
    return struct {
        state: switch (strategy) {
            .gpa => void,
            .arena => std.heap.ArenaAllocator,
            .fixed => std.heap.FixedBufferAllocator,
        },
        /// The most bytes of the slab used by one run (`fixed` only).
        peak: usize = 0,

        const Self = @This();

        fn init() Self {
            return .{ .state = switch (strategy) {
                .gpa => {},
                .arena => .init(std.heap.page_allocator),
                .fixed => .init(std.heap.page_allocator.alloc(u8, fixed_capacity) catch @panic("out of memory")),
            } };
        }

        fn deinit(self: *Self) void {
            switch (strategy) {
                .gpa => {},
                .arena => self.state.deinit(),
                .fixed => std.heap.page_allocator.free(self.state.buffer),
            }
        }

        fn allocator(self: *Self) Allocator {
            return switch (strategy) {
                .gpa => gpa,
                .arena, .fixed => self.state.allocator(),
            };
        }

        /// The end of a run: the arena and the fixed buffer take their memory
        /// back at once (the `gpa` runs freed theirs one by one).
        fn release(self: *Self) void {
            switch (strategy) {
                .gpa => {},
                .arena => _ = self.state.reset(.retain_capacity),
                .fixed => {
                    self.peak = @max(self.peak, self.state.end_index);
                    self.state.reset();
                },
            }
        }
    };
}

/// One run of `operation` on a fixture of type `T`, with the memory of `strategy`.
fn Run(comptime T: type, comptime operation: Operation, comptime strategy: Strategy) type {
    return struct {
        fixture: *const Fixture(T),
        scratch: Scratch(strategy),

        fn run(self: *@This()) void {
            const a = self.scratch.allocator();
            defer self.scratch.release();
            switch (operation) {
                .encode => {
                    var w: Io.Writer.Allocating = .init(a);
                    defer if (strategy == .gpa) w.deinit();
                    self.fixture.msg.encode(&w.writer, a) catch @panic("encode failed");
                    sink +%= w.written().len;
                },
                .encode_buffer => {
                    var w: Io.Writer = .fixed(self.fixture.buffer);
                    self.fixture.msg.encode(&w, a) catch @panic("encode failed");
                    sink +%= w.end;
                },
                .decode => {
                    var reader: Io.Reader = .fixed(self.fixture.bytes);
                    var msg = T.decode(&reader, a) catch @panic("decode failed");
                    defer if (strategy == .gpa) msg.deinit(a);
                    sink +%= scalar(&msg);
                },
            }
        }
    };
}

/// One number of a decoded message, for the black hole.
fn scalar(msg: anytype) u64 {
    return switch (@TypeOf(msg.*)) {
        bench.SmallMessage => @bitCast(@as(i64, msg.id)),
        bench.MediumMessage => @bitCast(msg.created_at),
        bench.LargeMessage => msg.source.len,
        nested.Frame => msg.id,
        nested.Envelope => msg.sequence,
        else => @compileError("unknown message"),
    };
}

const Measured = struct {
    batch: u64,
    rounds: []stats.Round,
    warmup_ns: u64,
    steady: bool,
};

/// Calibration, warm-up and timed rounds, as in the proto-benchmarks harnesses.
fn measure(io: Io, args: Args, runner: anytype) !Measured {
    var batch: u64 = 1;
    while (true) : (batch *= 2) {
        const t0 = nowNs(io);
        for (0..batch) |_| runner.run();
        if (nowNs(io) - t0 >= calibration_ns) break;
    }

    const max_ns = @max(args.warmup_max_ns, args.warmup_ns);
    var rates: [steady_window]f64 = undefined;
    var probes: usize = 0;
    var steady = false;
    const w0 = nowNs(io);
    while (true) {
        const elapsed = nowNs(io) - w0;
        if (elapsed >= max_ns) break;
        const this_probe_ns = @min(probe_ns, max_ns - elapsed);
        const p0 = nowNs(io);
        var iterations: u64 = 0;
        while (nowNs(io) - p0 < this_probe_ns) : (iterations += batch) {
            for (0..batch) |_| runner.run();
        }
        rates[probes % steady_window] = @as(f64, @floatFromInt(iterations)) / @as(f64, @floatFromInt(nowNs(io) - p0));
        probes += 1;
        if (nowNs(io) - w0 >= args.warmup_ns and probes >= steady_window) {
            const lo = std.mem.min(f64, &rates);
            const hi = std.mem.max(f64, &rates);
            if (hi <= lo * (1 + steady_tolerance)) {
                steady = true;
                break;
            }
        }
    }
    const warmup_ns = nowNs(io) - w0;

    const rounds = try gpa.alloc(stats.Round, args.rounds);
    for (rounds) |*round| {
        var iterations: u64 = 0;
        const start = nowNs(io);
        while (nowNs(io) - start < args.round_ns) : (iterations += batch) {
            for (0..batch) |_| runner.run();
        }
        round.* = .{ .iterations = iterations, .elapsed_ns = nowNs(io) - start };
    }
    return .{ .batch = batch, .rounds = rounds, .warmup_ns = warmup_ns, .steady = steady };
}

/// The bytes of a fixture, the message they decode to, and a buffer of their
/// length for `encode_buffer`.
fn Fixture(comptime T: type) type {
    return struct {
        bytes: []const u8,
        msg: T,
        buffer: []u8,

        /// Reads `<dir>/<name>.bin` at run time, so that the compiler cannot
        /// fold the data into the benchmarks, and checks that the message
        /// encodes back to as many bytes.
        fn load(io: Io, dir: []const u8, name: []const u8) !@This() {
            const path = try std.fmt.allocPrint(gpa, "{s}/{s}.bin", .{ dir, name });
            defer gpa.free(path);
            const bytes = try Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
            var reader: Io.Reader = .fixed(bytes);
            const msg = try T.decode(&reader, gpa);
            var w: Io.Writer.Allocating = .init(gpa);
            defer w.deinit();
            try msg.encode(&w.writer, gpa);
            if (w.written().len != bytes.len) {
                std.debug.print("{s}: {d} bytes, encoded back to {d}\n", .{ path, bytes.len, w.written().len });
                return error.FixtureMismatch;
            }
            return .{ .bytes = bytes, .msg = msg, .buffer = try gpa.alloc(u8, bytes.len) };
        }

        /// The fixture of `msg`, encoded.
        fn fromMessage(msg: T) !@This() {
            var w: Io.Writer.Allocating = .init(gpa);
            try msg.encode(&w.writer, gpa);
            const bytes = try w.toOwnedSlice();
            return .{ .bytes = bytes, .msg = msg, .buffer = try gpa.alloc(u8, bytes.len) };
        }
    };
}

/// The fixture of the dataset `name`: built in code for `nested` and
/// `envelope`, read from `<dir>/<name>.bin` for the others.
fn fixtureOf(comptime T: type, io: Io, dir: []const u8, name: []const u8) !Fixture(T) {
    return switch (T) {
        nested.Frame => .fromMessage(nestedFrame()),
        nested.Envelope => .fromMessage(.{ .sequence = nestedFrame().id + 1, .frame = nestedFrame() }),
        else => .load(io, dir, name),
    };
}

/// The `nested` dataset: every field set, so that it encodes to its maximum
/// size. Its values come from a variable that the compiler cannot see through,
/// so that it cannot fold them into the benchmarks.
fn nestedFrame() nested.Frame {
    var seed: f32 = 1.25;
    std.mem.doNotOptimizeAway(&seed);
    const v: nested.Vec3 = .{ .x = seed, .y = seed * 2, .z = seed * 3 };
    const q: nested.Quat = .{ .w = seed, .x = -seed, .y = seed / 2, .z = seed * 4 };
    const state: nested.State = .{
        .timestamp = @as(u64, @intFromFloat(seed * 1e12)),
        .pose = .{ .position = v, .orientation = q },
        .twist = .{ .linear = v, .angular = .{ .x = -seed, .y = seed, .z = -seed } },
    };
    return .{ .id = @intFromFloat(seed * 100), .current = state, .previous = state, .predicted = state };
}

/// The allocations of one `gpa` run of each operation, counted exactly.
fn countAllocations(comptime T: type, fixture: *const Fixture(T), operation: Operation) struct { usize, usize } {
    var counting: std.testing.FailingAllocator = .init(gpa, .{});
    const a = counting.allocator();
    switch (operation) {
        .encode => {
            var w: Io.Writer.Allocating = .init(a);
            defer w.deinit();
            fixture.msg.encode(&w.writer, a) catch @panic("encode failed");
        },
        .encode_buffer => {
            var w: Io.Writer = .fixed(fixture.buffer);
            fixture.msg.encode(&w, a) catch @panic("encode failed");
        },
        .decode => {
            var reader: Io.Reader = .fixed(fixture.bytes);
            var msg = T.decode(&reader, a) catch @panic("decode failed");
            msg.deinit(a);
        },
    }
    return .{ counting.allocations, counting.allocated_bytes };
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try parseArgs(init);
    if (args.runs) |runs| return runUntimed(io, args, runs);
    if (builtin.mode == .debug) {
        std.debug.print("warning: a Debug build; use -Doptimize=fast for numbers that mean something\n\n", .{});
    }

    var out_buffer: [4096]u8 = undefined;
    var out_file = Io.File.stdout().writer(io, &out_buffer);
    const out = &out_file.interface;
    try out.print("{s:<8} {s:<13} {s:<6} {s:>13} {s:>13} {s:>13} {s:>6} {s:>9} {s:>8}  {s}\n", .{
        "dataset", "op", "memory", "median ns/op", "min ns/op", "max ns/op", "cv", "MB/s", "batch", "warm-up",
    });
    try out.flush();

    var allocation_lines: std.ArrayList(u8) = .empty;
    defer allocation_lines.deinit(gpa);
    inline for (datasets) |dataset| {
        const name, const T = dataset;
        if (args.datasets.contains(@field(Dataset, name))) {
            const fixture = try fixtureOf(T, io, args.fixtures, name);
            inline for (comptime std.enums.values(Operation)) |operation| {
                if (args.operations.contains(operation)) {
                    inline for (comptime std.enums.values(Strategy)) |strategy| {
                        if (args.strategies.contains(strategy)) {
                            var runner: Run(T, operation, strategy) = .{ .fixture = &fixture, .scratch = .init() };
                            defer runner.scratch.deinit();
                            const m = try measure(io, args, &runner);
                            defer gpa.free(m.rounds);
                            const times = try gpa.alloc(f64, m.rounds.len);
                            defer gpa.free(times);
                            const s = stats.summarize(m.rounds, times);
                            const mb_per_s = @as(f64, @floatFromInt(fixture.bytes.len)) / s.median_ns * 1e3;
                            try out.print("{s:<8} {s:<13} {s:<6} {d:>13.1} {d:>13.1} {d:>13.1} {d:>5.1}% {d:>9.1} {d:>8}  {d:.1} s{s}\n", .{
                                name,
                                @tagName(operation),
                                @tagName(strategy),
                                s.median_ns,
                                s.min_ns,
                                s.max_ns,
                                s.cv * 100,
                                mb_per_s,
                                m.batch,
                                @as(f64, @floatFromInt(m.warmup_ns)) / std.time.ns_per_s,
                                if (m.steady) "" else ", not steady",
                            });
                            if (strategy == .fixed) {
                                try out.print("{s:<8} {s:<13} {s:<6} peak {d} bytes of the slab\n", .{ name, @tagName(operation), @tagName(strategy), runner.scratch.peak });
                            }
                            try out.flush();
                        }
                    }
                    const count, const bytes = countAllocations(T, &fixture, operation);
                    try allocation_lines.print(gpa, "{s:<8} {s:<13} {d:>8} allocations {d:>10} bytes\n", .{ name, @tagName(operation), count, bytes });
                }
            }
        }
    }

    try out.print("\nAllocations of one run with the general purpose allocator:\n{s}", .{allocation_lines.items});
    try out.flush();
    std.mem.doNotOptimizeAway(sink);
}

/// `--runs`: each selected benchmark `runs` times, with no clock, warm-up or
/// output, so that two counts of instructions differ only by the runs.
fn runUntimed(io: Io, args: Args, runs: u64) !void {
    inline for (datasets) |dataset| {
        const name, const T = dataset;
        if (args.datasets.contains(@field(Dataset, name))) {
            const fixture = try fixtureOf(T, io, args.fixtures, name);
            inline for (comptime std.enums.values(Operation)) |operation| {
                if (args.operations.contains(operation)) {
                    inline for (comptime std.enums.values(Strategy)) |strategy| {
                        if (args.strategies.contains(strategy)) {
                            var runner: Run(T, operation, strategy) = .{ .fixture = &fixture, .scratch = .init() };
                            defer runner.scratch.deinit();
                            for (0..runs) |_| runner.run();
                        }
                    }
                }
            }
        }
    }
    std.mem.doNotOptimizeAway(sink);
}

test {
    _ = stats;
}
