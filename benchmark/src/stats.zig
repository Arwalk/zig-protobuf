//! Statistics over the timed rounds of one benchmark.
const std = @import("std");

/// One timed round: `iterations` runs of the operation in `elapsed_ns`.
pub const Round = struct { iterations: u64, elapsed_ns: u64 };

/// The time of one run of the operation over the rounds, in nanoseconds.
pub const Summary = struct {
    median_ns: f64,
    min_ns: f64,
    max_ns: f64,
    /// Coefficient of variation: standard deviation over mean, 0.05 for 5 %.
    cv: f64,
};

/// Summarizes `rounds`. `scratch` holds at least `rounds.len` values.
pub fn summarize(rounds: []const Round, scratch: []f64) Summary {
    const times = scratch[0..rounds.len];
    var sum: f64 = 0;
    for (rounds, times) |r, *t| {
        t.* = @as(f64, @floatFromInt(r.elapsed_ns)) / @as(f64, @floatFromInt(r.iterations));
        sum += t.*;
    }
    std.mem.sort(f64, times, {}, std.sort.asc(f64));
    const mean = sum / @as(f64, @floatFromInt(times.len));
    var squares: f64 = 0;
    for (times) |t| squares += (t - mean) * (t - mean);
    const middle = times.len / 2;
    return .{
        .median_ns = if (times.len % 2 == 1) times[middle] else (times[middle - 1] + times[middle]) / 2,
        .min_ns = times[0],
        .max_ns = times[times.len - 1],
        .cv = @sqrt(squares / @as(f64, @floatFromInt(times.len))) / mean,
    };
}

test "summarize: one round" {
    var scratch: [1]f64 = undefined;
    const s = summarize(&.{.{ .iterations = 1000, .elapsed_ns = 2_000_000 }}, &scratch);
    try std.testing.expectEqual(2000, s.median_ns);
    try std.testing.expectEqual(2000, s.min_ns);
    try std.testing.expectEqual(2000, s.max_ns);
    try std.testing.expectEqual(0, s.cv);
}

test "summarize: the median of an odd number of rounds, whatever their order" {
    var scratch: [3]f64 = undefined;
    const s = summarize(&.{
        .{ .iterations = 100, .elapsed_ns = 3000 }, // 30 ns
        .{ .iterations = 100, .elapsed_ns = 1000 }, // 10 ns
        .{ .iterations = 100, .elapsed_ns = 2000 }, // 20 ns
    }, &scratch);
    try std.testing.expectEqual(20, s.median_ns);
    try std.testing.expectEqual(10, s.min_ns);
    try std.testing.expectEqual(30, s.max_ns);
    // Mean 20, population standard deviation sqrt(200 / 3).
    try std.testing.expectApproxEqRel(@sqrt(200.0 / 3.0) / 20.0, s.cv, 1e-12);
}

test "summarize: the median of an even number of rounds" {
    var scratch: [4]f64 = undefined;
    const s = summarize(&.{
        .{ .iterations = 10, .elapsed_ns = 400 }, // 40 ns
        .{ .iterations = 10, .elapsed_ns = 100 }, // 10 ns
        .{ .iterations = 10, .elapsed_ns = 300 }, // 30 ns
        .{ .iterations = 10, .elapsed_ns = 200 }, // 20 ns
    }, &scratch);
    try std.testing.expectEqual(25, s.median_ns);
}

test "summarize: rounds of different lengths are weighed per run" {
    var scratch: [2]f64 = undefined;
    const s = summarize(&.{
        .{ .iterations = 1, .elapsed_ns = 10 },
        .{ .iterations = 1000, .elapsed_ns = 10_000 },
    }, &scratch);
    try std.testing.expectEqual(10, s.median_ns);
    try std.testing.expectEqual(0, s.cv);
}
