//! The samples of the page "Services" of the documentation.

// tag::imports[]
const std = @import("std");
const testing = std.testing;
const pb = @import("generated/services.pb.zig");
// end::imports[]

// tag::context[]
/// The data that the implementation gets with each call: here the `Io` that the queues need, and
/// the allocator of the responses.
const Context = struct {
    io: std.Io,
    arena: std.mem.Allocator,
};

/// The errors of the implementation: the queues fail with `Closed` and `Canceled`, and the
/// allocations with `OutOfMemory`.
const Error = error{ OutOfMemory, Closed, Canceled };
// end::context[]

// tag::generated[]
const Service = pb.Search(Context, Error);
// end::generated[]

test "the generated service type" {
    // tag::generated-type[]
    try testing.expectEqualStrings("Search", Service.service_name);
    try testing.expectEqualStrings("services", Service.package);
    try testing.expectEqual(
        *const fn (*Context, pb.Request) Error!pb.Response,
        @FieldType(Service, "Find"),
    );
    try testing.expectEqual(
        *const fn (*Context, pb.Request, *std.Io.Queue(pb.Response)) Error!void,
        @FieldType(Service, "List"),
    );
    try testing.expectEqual(
        *const fn (*Context, *std.Io.Queue(pb.Request)) Error!pb.Response,
        @FieldType(Service, "Count"),
    );
    try testing.expectEqual(
        *const fn (*Context, *std.Io.Queue(pb.Request), *std.Io.Queue(pb.Response)) Error!void,
        @FieldType(Service, "Echo"),
    );
    // end::generated-type[]
}

// tag::implementation[]
fn find(context: *Context, request: pb.Request) Error!pb.Response {
    return .{ .result = try std.fmt.allocPrint(context.arena, "found: {s}", .{request.query}) };
}

fn list(context: *Context, request: pb.Request, responses: *std.Io.Queue(pb.Response)) Error!void {
    // In these samples, an implementation closes its queue of responses when it returns, also on
    // error: otherwise a consumer waits forever.
    defer responses.close(context.io);

    for (1..3) |i| {
        const result = try std.fmt.allocPrint(context.arena, "{s} {d}", .{ request.query, i });
        try responses.putOne(context.io, .{ .result = result });
    }
}

fn count(context: *Context, requests: *std.Io.Queue(pb.Request)) Error!pb.Response {
    var n: usize = 0;
    while (requests.getOne(context.io)) |_| {
        n += 1;
    } else |err| switch (err) {
        // The caller closes its queue of requests when it has sent them all.
        error.Closed => {},
        else => |e| return e,
    }
    return .{ .result = try std.fmt.allocPrint(context.arena, "{d}", .{n}) };
}

fn echo(context: *Context, requests: *std.Io.Queue(pb.Request), responses: *std.Io.Queue(pb.Response)) Error!void {
    defer responses.close(context.io);

    while (requests.getOne(context.io)) |request| {
        const result = try std.fmt.allocPrint(context.arena, "echo: {s}", .{request.query});
        try responses.putOne(context.io, .{ .result = result });
    } else |err| switch (err) {
        error.Closed => {},
        else => |e| return e,
    }
}

const search: Service = .{ .Find = find, .List = list, .Count = count, .Echo = echo };
// end::implementation[]

test "a unary call" {
    // tag::unary[]
    // The responses are allocated in an arena, freed all at once after the calls.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    var context: Context = .{ .io = testing.io, .arena = arena.allocator() };

    const response = try search.Find(&context, .{ .query = "zig" });
    try testing.expectEqualStrings("found: zig", response.result);
    // end::unary[]
}

test "a server streaming call" {
    // tag::server-stream[]
    // The responses are allocated in an arena, freed all at once after the calls.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    var context: Context = .{ .io = testing.io, .arena = arena.allocator() };

    var buffer: [4]pb.Response = undefined;
    var responses: std.Io.Queue(pb.Response) = .init(&buffer);
    try search.List(&context, .{ .query = "zig" }, &responses);

    try testing.expectEqualStrings("zig 1", (try responses.getOne(context.io)).result);
    try testing.expectEqualStrings("zig 2", (try responses.getOne(context.io)).result);
    try testing.expectError(error.Closed, responses.getOne(context.io));
    // end::server-stream[]
}

test "a client streaming call" {
    // tag::client-stream[]
    // The responses are allocated in an arena, freed all at once after the calls.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    var context: Context = .{ .io = testing.io, .arena = arena.allocator() };

    var buffer: [4]pb.Request = undefined;
    var requests: std.Io.Queue(pb.Request) = .init(&buffer);
    for ([_][]const u8{ "a", "b", "c" }) |query| try requests.putOne(context.io, .{ .query = query });
    requests.close(context.io);

    const response = try search.Count(&context, &requests);
    try testing.expectEqualStrings("3", response.result);
    // end::client-stream[]
}

test "a bidirectional streaming call" {
    // tag::bidi[]
    // The responses are allocated in an arena, freed all at once after the calls.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    var context: Context = .{ .io = testing.io, .arena = arena.allocator() };

    var request_buffer: [4]pb.Request = undefined;
    var requests: std.Io.Queue(pb.Request) = .init(&request_buffer);
    try requests.putOne(context.io, .{ .query = "a" });
    try requests.putOne(context.io, .{ .query = "b" });
    requests.close(context.io);

    var response_buffer: [4]pb.Response = undefined;
    var responses: std.Io.Queue(pb.Response) = .init(&response_buffer);
    try search.Echo(&context, &requests, &responses);

    try testing.expectEqualStrings("echo: a", (try responses.getOne(context.io)).result);
    try testing.expectEqualStrings("echo: b", (try responses.getOne(context.io)).result);
    try testing.expectError(error.Closed, responses.getOne(context.io));
    // end::bidi[]
}

// tag::stub[]
fn findStub(_: *Context, _: pb.Request) Error!pb.Response {
    return .{ .result = "stub" };
}

/// Another implementation of the same service, for tests of the code that calls it.
const search_stub: Service = .{ .Find = findStub, .List = list, .Count = count, .Echo = echo };
// end::stub[]

test "a service type per user data type and error set" {
    // tag::types[]
    try testing.expect(pb.Search(Context, Error) == Service);
    try testing.expect(pb.Search(u8, Error) != Service);
    try testing.expect(pb.Search(Context, error{OutOfMemory}) != Service);
    // end::types[]
}

test "two implementations of a service" {
    // tag::two-implementations[]
    // The responses are allocated in an arena, freed all at once after the calls.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    var context: Context = .{ .io = testing.io, .arena = arena.allocator() };

    for ([_]Service{ search, search_stub }, [_][]const u8{ "found: zig", "stub" }) |service, expected| {
        const response = try service.Find(&context, .{ .query = "zig" });
        try testing.expectEqualStrings(expected, response.result);
    }
    // end::two-implementations[]
}

test "an implementation closes its queue of responses, also on error" {
    // tag::error-close[]
    // The responses are allocated in an arena, freed all at once after the calls.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    // The second allocation fails: List puts one response, then returns error.OutOfMemory.
    var failing: std.testing.FailingAllocator = .init(arena.allocator(), .{ .fail_index = 1 });
    var context: Context = .{ .io = testing.io, .arena = failing.allocator() };

    var buffer: [4]pb.Response = undefined;
    var responses: std.Io.Queue(pb.Response) = .init(&buffer);
    try testing.expectError(error.OutOfMemory, search.List(&context, .{ .query = "zig" }, &responses));

    // The queue is closed: no more puts, and a consumer gets the response that was put, then
    // error.Closed instead of waiting forever.
    try testing.expectError(error.Closed, responses.putOne(context.io, .{ .result = "late" }));
    try testing.expectEqualStrings("zig 1", (try responses.getOne(context.io)).result);
    // end::error-close[]
}
