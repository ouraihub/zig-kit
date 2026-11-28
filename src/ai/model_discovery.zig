//! Read-only model discovery. No UI or product storage dependency.
const std = @import("std");
const http = @import("zig_kit_http");
const providers = @import("zig_kit_provider_presets");
const config = providers.config;
const Allocator = std.mem.Allocator;

const max_models = 10_000;
const max_body = 2 * 1024 * 1024;

pub const Result = union(enum) {
    models: []const []const u8,
    status: u16,
    failed: Failure,
};

pub const Failure = enum {
    secret_unavailable,
    invalid_catalog_input,
    transport_failed,
    response_invalid,
    response_limit,
    request_timeout,
    request_cancelled,
};

pub fn url(a: Allocator, base_url: []const u8, protocol: providers.Protocol) (Allocator.Error || error{InvalidUrl})![:0]const u8 {
    const base, const suffix = config.modelListParts(base_url, protocol) orelse
        return error.InvalidUrl;
    // Plain HTTP always connects to a literal loopback address, never the resolver or a proxy.
    if (std.mem.startsWith(u8, base, "http://")) {
        const uri = std.Uri.parse(base) catch return error.InvalidUrl;
        const host = uri.host orelse return error.InvalidUrl;
        const authority_end = "http://".len + host.percent_encoded.len;
        const literal = if (host.percent_encoded[0] == '[') "[::1]" else "127.0.0.1";
        return std.fmt.allocPrintSentinel(a, "http://{s}{s}{s}", .{
            literal, base[authority_end..], suffix,
        }, 0);
    }
    return std.fmt.allocPrintSentinel(a, "{s}{s}", .{ base, suffix }, 0);
}

/// `keys.open(index)` returns an owned credential with `borrow` and `deinit`.
/// `keys.count` is the number of enabled keys in this route's preferred order.
/// Zero keys sends an anonymous request; reject this in the host if disallowed.
pub fn run(
    a: Allocator,
    io: std.Io,
    cancel: *const std.atomic.Value(bool),
    endpoint: [:0]const u8,
    protocol: providers.Protocol,
    keys: anytype,
) Result {
    const deadline = after(io, 45_000);
    if (keys.count == 0) return attempt(a, io, cancel, deadline, endpoint, protocol, null);
    var status: u16 = 401;
    for (0..keys.count) |index| {
        if (cancel.load(.acquire)) return .{ .failed = .request_cancelled };
        const secret = keys.open(index) catch return .{ .failed = .secret_unavailable };
        defer secret.deinit();
        const result = attempt(a, io, cancel, deadline, endpoint, protocol, secret.borrow());
        if (result != .status or (result.status != 401 and result.status != 403 and
            result.status != 429)) return result;
        status = result.status;
    }
    return .{ .status = status };
}

fn after(io: std.Io, ms: i64) std.Io.Clock.Timestamp {
    return std.Io.Clock.Timestamp.now(io, .awake).addDuration(.{
        .raw = .fromMilliseconds(ms),
        .clock = .awake,
    });
}

fn attempt(
    a: Allocator,
    io: std.Io,
    cancel: *const std.atomic.Value(bool),
    deadline: std.Io.Clock.Timestamp,
    endpoint: [:0]const u8,
    protocol: providers.Protocol,
    key: ?[]const u8,
) Result {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const owned = arena.allocator();
    var ids: std.StringHashMapUnmanaged(void) = .empty;
    var cursors: std.StringHashMapUnmanaged(void) = .empty;
    var next: ?[]const u8 = null;
    var body: Body = .{ .allocator = a };
    defer body.bytes.deinit(a);
    const auth: http.Auth = if (protocol == .anthropic_messages)
        .{ .anthropic = key }
    else if (key) |token|
        .{ .bearer = token }
    else
        .none;

    for (0..max_models) |_| {
        const page_url = if (next) |cursor| pagedUrl(a, endpoint, cursor) catch
            return .{ .failed = .transport_failed } else endpoint;
        defer if (next != null) a.free(page_url);
        body.bytes.clearRetainingCapacity();
        body.status = null;
        const page_deadline = after(io, 20_000);
        _ = http.execute(io, .{
            .url = page_url,
            .deadline = if (deadline.raw.nanoseconds < page_deadline.raw.nanoseconds)
                deadline
            else
                page_deadline,
            .connect_ms = 8000,
            .max_bytes = max_body,
            .auth = auth,
        }, cancel, .{ .context = &body, .head = Body.head, .chunk = Body.chunk }) catch |err| {
            if (err == error.ConsumerRejected) if (body.status) |status|
                return .{ .status = status };
            return .{ .failed = switch (err) {
                error.Cancelled => .request_cancelled,
                error.TimedOut => .request_timeout,
                error.InvalidRequest => .invalid_catalog_input,
                error.ResponseTooLarge => .response_limit,
                error.InvalidResponse, error.RedirectRejected => .response_invalid,
                else => .transport_failed,
            } };
        };
        next = consumePage(a, owned, &ids, body.bytes.items, protocol) catch |err| return .{
            .failed = switch (err) {
                error.ResponseLimit => .response_limit,
                error.OutOfMemory => .transport_failed,
                error.InvalidResponse => .response_invalid,
            },
        };
        const cursor = next orelse {
            const count = ids.count();
            const models = a.alloc([]const u8, count) catch return .{ .failed = .transport_failed };
            var i: usize = 0;
            var keys = ids.keyIterator();
            while (keys.next()) |id| {
                models[i] = a.dupe(u8, id.*) catch return .{ .failed = .transport_failed };
                i += 1;
            }
            return .{ .models = models };
        };
        const entry = cursors.getOrPut(owned, cursor) catch return .{ .failed = .transport_failed };
        if (entry.found_existing) return .{ .failed = .response_invalid };
    }
    return .{ .failed = .response_limit };
}

const Body = struct {
    allocator: Allocator,
    status: ?u16 = null,
    bytes: std.ArrayList(u8) = .empty,

    fn head(ctx: *anyopaque, response: http.Response) bool {
        const b: *Body = @ptrCast(@alignCast(ctx));
        if (response.status >= 200 and response.status < 300) return true;
        b.status = response.status;
        return false; // The HTTP status is authoritative; never read an error page.
    }

    fn chunk(ctx: *anyopaque, bytes: []const u8) bool {
        const b: *Body = @ptrCast(@alignCast(ctx));
        b.bytes.appendSlice(b.allocator, bytes) catch return false;
        return true;
    }
};

fn consumePage(
    a: Allocator,
    owned: Allocator,
    ids: *std.StringHashMapUnmanaged(void),
    bytes: []const u8,
    protocol: providers.Protocol,
) (Allocator.Error || error{ InvalidResponse, ResponseLimit })!?[]const u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidResponse,
    };
    defer parsed.deinit();
    if (parsed.value != .object or parsed.value.object.contains("error"))
        return error.InvalidResponse;
    const obj = parsed.value.object;
    const data = obj.get("data") orelse return error.InvalidResponse;
    if (data != .array) return error.InvalidResponse;
    if (data.array.items.len > max_models) return error.ResponseLimit;
    for (data.array.items) |row| {
        if (row != .object) return error.InvalidResponse;
        const id = try modelId(row.object.get("id"));
        const entry = try ids.getOrPut(owned, id);
        if (!entry.found_existing) {
            if (ids.count() > max_models) return error.ResponseLimit;
            entry.key_ptr.* = try owned.dupe(u8, id);
        }
    }
    const more = obj.get("has_more") orelse return null;
    if (more != .bool) return error.InvalidResponse;
    if (!more.bool) return null;
    if (protocol != .anthropic_messages or data.array.items.len == 0) return error.InvalidResponse;
    return try owned.dupe(u8, try modelId(obj.get("last_id")));
}

fn modelId(value: ?std.json.Value) error{InvalidResponse}![]const u8 {
    const id = value orelse return error.InvalidResponse;
    if (id != .string or !config.validId(id.string, config.max_id_bytes)) return error.InvalidResponse;
    return id.string;
}
fn pagedUrl(a: Allocator, endpoint: []const u8, cursor: []const u8) Allocator.Error![:0]u8 {
    const separator: u8 = if (std.mem.indexOfScalar(u8, endpoint, '?') == null) '?' else '&';
    var buf: [config.max_id_bytes * 3]u8 = undefined;
    var n: usize = 0;
    for (cursor) |byte| {
        if (std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "-._~", byte) != null) {
            buf[n] = byte;
            n += 1;
        } else {
            buf[n] = '%';
            buf[n + 1 ..][0..2].* = std.fmt.bytesToHex([1]u8{byte}, .upper);
            n += 3;
        }
    }
    return std.fmt.allocPrintSentinel(a, "{s}{c}after_id={s}", .{ endpoint, separator, buf[0..n] }, 0);
}
