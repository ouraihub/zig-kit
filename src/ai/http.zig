//! Worker-owned Schannel transfer. Never logs or retains response bytes.
const std = @import("std");
const curl = @import("curl");
const options = @import("http_options");
const destination = @import("http_destination.zig");

comptime {
    // Windows x64 uses LLP64. curl's variadic options distinguish long and curl_off_t.
    if (@bitSizeOf(c_long) != 32 or @bitSizeOf(curl.curl_off_t) != 64)
        @compileError("unexpected Schannel libcurl ABI");
}

pub const Error = error{
    InvalidRequest,
    OutOfMemory,
    TransportFailed,
    Cancelled,
    TimedOut,
    TlsFailed,
    RedirectRejected,
    ResponseTooLarge,
    InvalidResponse,
    ConsumerRejected,
};

/// Classification of the declared Content-Type, without sniffing or decoding bytes.
pub const ContentType = enum { html, text, other, missing };
pub const Response = struct { status: u16, content_type: ContentType = .missing };
pub const Accept = enum { default, json, json_sse, jina_text, reader };

/// The caller keeps all request and callback data alive through `execute`.
/// Callbacks run on the executing worker. Returning false aborts the transfer.
pub const Sink = struct {
    context: *anyopaque,
    head: *const fn (*anyopaque, Response) bool,
    chunk: *const fn (*anyopaque, []const u8) bool,
};

pub const Auth = union(enum) {
    none,
    bearer: []const u8,
    anthropic: ?[]const u8,
    api_key: []const u8,
    subscription_token: []const u8,
    basic: struct { username: []const u8, password: ?[]const u8 = null },
};

pub const Request = struct {
    url: [:0]const u8,
    deadline: std.Io.Clock.Timestamp,
    connect_ms: u31 = 10_000,
    max_bytes: u32,
    auth: Auth = .none,
    /// A non-null body is sent verbatim as a JSON POST, even when empty.
    body: ?[]const u8 = null,
    accept: Accept = .default,
    /// Report final non-2xx metadata via head and return without streaming its body.
    /// Redirect rejection still applies.
    status_only_errors: bool = false,
    /// HTTPS only. Reject non-public connection addresses and ignore proxy settings.
    public_only: bool = false,
    /// A connection address already checked by the caller's destination policy.
    /// HTTPS only; the URL host still supplies SNI and certificate identity.
    pinned_address: ?std.Io.net.IpAddress = null,
};

/// Process-owned curl lifecycle. Init before spawning workers; deinit after joining.
pub fn init() Error!void {
    if (curl.curl_global_init(curl.CURL_GLOBAL_DEFAULT) != curl.CURLE_OK)
        return error.TransportFailed;
    errdefer curl.curl_global_cleanup();
    // In particular, reject a leftover threaded archive advertising AsynchDNS.
    const info = curl.curl_version_info(curl.CURLVERSION_NOW);
    if (info == null or info.*.version_num != curl.LIBCURL_VERSION_NUM or
        info.*.features & curl.CURL_VERSION_ASYNCHDNS == 0 or
        info.*.ares_num != 0x01_22_09 or info.*.ssl_version == null or
        !std.mem.eql(u8, std.mem.span(info.*.ssl_version), "Schannel"))
        return error.TransportFailed;
}

pub fn deinit() void {
    curl.curl_global_cleanup();
}

/// Reads one HTTP(S) response. Plain HTTP is restricted to literal loopback.
/// Cancellation is observed between multi iterations, including during DNS and server silence.
pub fn execute(
    io: std.Io,
    req: Request,
    cancel: *const std.atomic.Value(bool),
    sink: Sink,
) Error!Response {
    return executeImpl(io, req, cancel, sink, null);
}

/// Only the private transport module used by the loopback probe has this entry point.
pub const DnsFixture = if (options.dns_fixture) struct {
    pub fn execute(
        io: std.Io,
        req: Request,
        cancel: *const std.atomic.Value(bool),
        sink: Sink,
        port: u16,
    ) Error!Response {
        if (port == 0 or req.pinned_address != null) return error.InvalidRequest;
        return executeImpl(io, req, cancel, sink, port);
    }
} else struct {};

fn executeImpl(
    io: std.Io,
    req: Request,
    cancel: *const std.atomic.Value(bool),
    sink: Sink,
    dns_port: ?u16,
) Error!Response {
    const endpoint = try validate(req);
    if (cancel.load(.acquire)) return error.Cancelled;
    const remaining = try remainingMs(io, req.deadline);
    var resolve: [*c]curl.struct_curl_slist = null;
    defer curl.curl_slist_free_all(resolve);
    if (req.pinned_address) |address| {
        var buffer: [320]u8 = undefined;
        const text = try resolveEntry(&buffer, endpoint, address);
        resolve = curl.curl_slist_append(null, text.ptr);
        if (resolve == null) return error.OutOfMemory;
    }
    var headers: Headers = .{};
    defer std.crypto.secureZero(u8, &headers.credential);
    const easy = curl.curl_easy_init() orelse return error.OutOfMemory;
    defer curl.curl_easy_cleanup(easy);
    const multi = curl.curl_multi_init() orelse return error.OutOfMemory;
    defer _ = curl.curl_multi_cleanup(multi);
    // The callback borrow lasts until the easy handle is removed below.
    var transfer: Transfer = .{
        .easy = easy,
        .sink = sink,
        .max_bytes = req.max_bytes,
        .cancel = cancel,
        .status_only_errors = req.status_only_errors,
    };
    if (try headers.prepare(req)) |list| try set(easy, curl.CURLOPT_HTTPHEADER, list);
    try configure(easy, &transfer, req, remaining);
    if (options.dns_fixture) {
        if (dns_port) |port| {
            var buffer: ["127.0.0.1:65535".len + 1]u8 = undefined;
            const server = std.mem.printSentinel(&buffer, "127.0.0.1:{d}", .{port}, 0) catch
                return error.InvalidRequest;
            try set(easy, curl.CURLOPT_DNS_SERVERS, server.ptr);
        }
    }
    if (resolve != null) try set(easy, curl.CURLOPT_RESOLVE, resolve);
    if (curl.curl_multi_add_handle(multi, easy) != curl.CURLM_OK) return error.TransportFailed;
    defer _ = curl.curl_multi_remove_handle(multi, easy);

    while (true) {
        if (cancel.load(.acquire)) return error.Cancelled;
        const left = try remainingMs(io, req.deadline);
        var running: c_int = 0;
        if (curl.curl_multi_perform(multi, &running) != curl.CURLM_OK)
            return error.TransportFailed;
        if (running == 0) return finish(multi, &transfer);
        if (curl.curl_multi_poll(multi, null, 0, @intCast(@min(left, 50)), null) !=
            curl.CURLM_OK) return error.TransportFailed;
    }
}

const Endpoint = struct { host: []const u8, port: u16 };

fn validate(req: Request) Error!Endpoint {
    if (req.url.len > 4096 or req.max_bytes == 0 or req.connect_ms == 0 or
        req.deadline.clock != .awake) return error.InvalidRequest;
    for (req.url) |ch| {
        if (ch <= ' ' or ch >= 127 or ch == '\\') return error.InvalidRequest;
    }
    const http = std.mem.startsWith(u8, req.url, "http://");
    if (!http and !std.mem.startsWith(u8, req.url, "https://")) return error.InvalidRequest;
    const uri = std.Uri.parse(req.url) catch return error.InvalidRequest;
    if (uri.user != null or uri.password != null or uri.fragment != null)
        return error.InvalidRequest;
    const host = switch (uri.host orelse return error.InvalidRequest) {
        .raw, .percent_encoded => |text| text,
    };
    if (host.len == 0 or std.mem.findAny(u8, host, "%@") != null or uri.port == 0)
        return error.InvalidRequest;
    if (http and (req.public_only or
        (!std.mem.eql(u8, host, "127.0.0.1") and !std.mem.eql(u8, host, "[::1]"))))
        return error.InvalidRequest;
    if (req.pinned_address != null) {
        if (http or host.len > 253) return error.InvalidRequest;
        // Require a DNS suffix so curl cannot reinterpret a numeric host as an IP literal.
        const dot = std.mem.lastIndexOfScalar(u8, host, '.') orelse return error.InvalidRequest;
        const suffix = host[dot + 1 ..];
        if (suffix.len == 0 or !std.ascii.isAlphabetic(suffix[0])) return error.InvalidRequest;
        var labels = std.mem.splitScalar(u8, host, '.');
        while (labels.next()) |label| {
            if (label.len == 0 or label.len > 63 or label[0] == '-' or
                label[label.len - 1] == '-') return error.InvalidRequest;
            for (label) |ch| {
                if (!std.ascii.isAlphanumeric(ch) and ch != '-') return error.InvalidRequest;
            }
        }
    }
    return .{ .host = host, .port = uri.port orelse if (http) 80 else 443 };
}

fn resolveEntry(
    buffer: []u8,
    endpoint: Endpoint,
    address: std.Io.net.IpAddress,
) Error![:0]const u8 {
    if (address.getPort() != endpoint.port) return error.InvalidRequest;
    return switch (address) {
        .ip4 => |ip| std.mem.printSentinel(buffer, "{s}:{d}:{d}.{d}.{d}.{d}", .{
            endpoint.host, endpoint.port, ip.bytes[0], ip.bytes[1], ip.bytes[2], ip.bytes[3],
        }, 0),
        .ip6 => |ip| std.mem.printSentinel(buffer, "{s}:{d}:[{f}]", .{
            endpoint.host,
            endpoint.port,
            std.Io.net.Ip6Address.Unresolved{ .bytes = ip.bytes, .interface_name = null },
        }, 0),
    } catch error.InvalidRequest;
}

fn remainingMs(io: std.Io, deadline: std.Io.Clock.Timestamp) Error!c_long {
    const now = std.Io.Clock.Timestamp.now(io, .awake);
    const left = now.durationTo(deadline).raw;
    if (left.nanoseconds <= 0) return error.TimedOut;
    return @intCast(std.math.clamp(left.toMilliseconds(), 1, std.math.maxInt(c_long)));
}

fn configure(easy: *curl.CURL, t: *Transfer, req: Request, remaining: c_long) Error!void {
    try set(easy, curl.CURLOPT_URL, req.url.ptr);
    const protocols: [*:0]const u8 = if (req.public_only) "https" else "http,https";
    try set(easy, curl.CURLOPT_PROTOCOLS_STR, protocols);
    try set(easy, curl.CURLOPT_FOLLOWLOCATION, @as(c_long, 0));
    try set(easy, curl.CURLOPT_SUPPRESS_CONNECT_HEADERS, @as(c_long, 1));
    if (req.public_only or std.mem.startsWith(u8, req.url, "http://")) {
        const no_proxy: [*:0]const u8 = "";
        switch (curl.curl_easy_setopt(easy, curl.CURLOPT_PROXY, no_proxy)) {
            // The pinned build compiles out proxy handling and the option itself.
            curl.CURLE_OK, curl.CURLE_UNKNOWN_OPTION => {},
            else => return error.TransportFailed,
        }
    }
    if (req.public_only) {
        const open_socket: curl.curl_opensocket_callback = destination.openPublicSocket;
        try set(easy, curl.CURLOPT_OPENSOCKETFUNCTION, open_socket);
    }
    if (req.body) |body| {
        const len = std.math.cast(curl.curl_off_t, body.len) orelse return error.InvalidRequest;
        // A null POSTFIELDS pointer tells curl to use a read callback, not an empty body.
        const bytes: [*]const u8 = if (body.len == 0) "" else body.ptr;
        try set(easy, curl.CURLOPT_POSTFIELDSIZE_LARGE, len);
        try set(easy, curl.CURLOPT_POSTFIELDS, bytes);
    }
    try set(easy, curl.CURLOPT_SSL_VERIFYPEER, @as(c_long, 1));
    try set(easy, curl.CURLOPT_SSL_VERIFYHOST, @as(c_long, 2));
    try set(easy, curl.CURLOPT_TIMEOUT_MS, remaining);
    try set(easy, curl.CURLOPT_CONNECTTIMEOUT_MS, @min(remaining, @as(c_long, req.connect_ms)));
    // In status-only mode curl must let the final head through even for a huge error body.
    // receiveChunk still enforces the byte limit on every streamed response.
    if (!req.status_only_errors)
        try set(easy, curl.CURLOPT_MAXFILESIZE_LARGE, @as(curl.curl_off_t, req.max_bytes));
    try set(easy, curl.CURLOPT_HTTP_CONTENT_DECODING, @as(c_long, 0));
    try set(easy, curl.CURLOPT_HEADERDATA, t);
    try set(easy, curl.CURLOPT_HEADERFUNCTION, @as(curl.curl_write_callback, receiveHeader));
    try set(easy, curl.CURLOPT_WRITEDATA, t);
    try set(easy, curl.CURLOPT_WRITEFUNCTION, @as(curl.curl_write_callback, receiveChunk));
}

const Headers = struct {
    const credential_capacity = "Authorization: Bearer ".len + 16 * 1024 + 1;

    nodes: [4]curl.struct_curl_slist = undefined,
    len: usize = 0,
    credential: [credential_capacity]u8 = undefined,

    // libcurl borrows this list until easy cleanup; there is no curl_slist_append copy.
    fn prepare(h: *Headers, req: Request) Error!?*curl.struct_curl_slist {
        switch (req.auth) {
            .none => {},
            .bearer => |key| try h.addKey("Authorization: Bearer ", key),
            .anthropic => |key| {
                if (key) |value| try h.addKey("x-api-key: ", value);
                h.add("anthropic-version: 2023-06-01");
            },
            .api_key => |key| try h.addKey("x-api-key: ", key),
            .subscription_token => |key| try h.addKey("x-subscription-token: ", key),
            .basic => |basic| try h.addBasic(basic.username, basic.password orelse ""),
        }
        switch (req.accept) {
            .default => {},
            .json => h.add("Accept: application/json"),
            .json_sse => h.add("Accept: application/json, text/event-stream"),
            .jina_text => h.add("X-Return-Format: text"),
            .reader => h.add("Accept: text/plain, text/html;q=0.8"),
        }
        if (req.body != null) h.add("Content-Type: application/json");
        return if (h.len == 0) null else &h.nodes[0];
    }

    fn add(h: *Headers, line: [*:0]const u8) void {
        const node = &h.nodes[h.len];
        node.* = .{ .data = @constCast(line), .next = null };
        if (h.len > 0) h.nodes[h.len - 1].next = node;
        h.len += 1;
    }

    fn addKey(h: *Headers, prefix: []const u8, key: []const u8) Error!void {
        if (key.len == 0 or key.len > h.credential.len - prefix.len - 1)
            return error.InvalidRequest;
        for (key) |byte| if (byte < 0x21 or byte > 0x7e) return error.InvalidRequest;
        const header = std.mem.printSentinel(&h.credential, "{s}{s}", .{ prefix, key }, 0) catch
            return error.InvalidRequest;
        h.add(header.ptr);
    }

    fn addBasic(h: *Headers, username: []const u8, password: []const u8) Error!void {
        const prefix = "Authorization: Basic ";
        var raw: [(credential_capacity - prefix.len - 1) / 4 * 3]u8 = undefined;
        if (username.len >= raw.len or password.len > raw.len - username.len - 1 or
            std.mem.indexOfScalar(u8, username, ':') != null) return error.InvalidRequest;
        for (username) |ch| if (ch < ' ' or ch == 0x7f) return error.InvalidRequest;
        for (password) |ch| if (ch < ' ' or ch == 0x7f) return error.InvalidRequest;
        const plain = raw[0 .. username.len + 1 + password.len];
        defer std.crypto.secureZero(u8, plain);
        @memcpy(plain[0..username.len], username);
        plain[username.len] = ':';
        @memcpy(plain[username.len + 1 ..], password);
        @memcpy(h.credential[0..prefix.len], prefix);
        const encoded = std.base64.standard.Encoder.encode(h.credential[prefix.len..], plain);
        const end = prefix.len + encoded.len;
        h.credential[end] = 0;
        h.add(h.credential[0..end :0].ptr);
    }
};

fn set(easy: *curl.CURL, option: curl.CURLoption, value: anytype) Error!void {
    if (curl.curl_easy_setopt(easy, option, value) != curl.CURLE_OK)
        return error.TransportFailed;
}

fn finish(multi: *curl.CURLM, t: *Transfer) Error!Response {
    if (t.failure) |failure| return failure;
    var queued: c_int = 0;
    const done = curl.curl_multi_info_read(multi, &queued);
    if (done == null or done.*.msg != curl.CURLMSG_DONE) return error.TransportFailed;
    return switch (done.*.data.result) {
        curl.CURLE_OK => t.response orelse error.InvalidResponse,
        curl.CURLE_WRITE_ERROR => if (t.stopped_at_head) t.response.? else error.TransportFailed,
        curl.CURLE_OPERATION_TIMEDOUT => error.TimedOut,
        curl.CURLE_FILESIZE_EXCEEDED => error.ResponseTooLarge,
        curl.CURLE_PEER_FAILED_VERIFICATION, curl.CURLE_SSL_CONNECT_ERROR => error.TlsFailed,
        else => error.TransportFailed,
    };
}

const Transfer = struct {
    easy: *curl.CURL,
    sink: Sink,
    cancel: *const std.atomic.Value(bool),
    max_bytes: usize,
    status_only_errors: bool,
    received: usize = 0,
    header_bytes: usize = 0,
    status: ?u16 = null,
    content_type: ContentType = .missing,
    unsupported_encoding: bool = false,
    response: ?Response = null,
    stopped_at_head: bool = false,
    failure: ?Error = null,

    fn reject(t: *Transfer, failure: Error) usize {
        t.failure = failure;
        return 0;
    }
};

fn classifyContentType(value: []const u8) ContentType {
    const end = std.mem.indexOfScalar(u8, value, ';') orelse value.len;
    const mime = std.mem.trim(u8, value[0..end], " \t\r\n");
    if (std.ascii.eqlIgnoreCase(mime, "text/html") or
        std.ascii.eqlIgnoreCase(mime, "application/xhtml+xml")) return .html;
    const prefix = "text/";
    if (!std.ascii.startsWithIgnoreCase(mime, prefix) or mime.len == prefix.len) return .other;
    for (mime[prefix.len..]) |ch| {
        const punctuation = "!#$%&'*+-.^_`|~";
        if (!std.ascii.isAlphanumeric(ch) and std.mem.indexOfScalar(u8, punctuation, ch) == null)
            return .other;
    }
    return .text;
}

fn receiveHeader(ptr: [*c]u8, size: usize, count: usize, data: ?*anyopaque) callconv(.c) usize {
    const t: *Transfer = @ptrCast(@alignCast(data orelse return 0));
    const len = std.math.mul(usize, size, count) catch return t.reject(error.ResponseTooLarge);
    if (t.cancel.load(.acquire)) return t.reject(error.Cancelled);
    if (len > 32 * 1024 - t.header_bytes) return t.reject(error.ResponseTooLarge);
    t.header_bytes += len;
    if (t.response != null) return len; // trailers are not a second response
    const field = ptr[0..len];
    if (std.mem.startsWith(u8, field, "HTTP/")) {
        var words = std.mem.tokenizeScalar(u8, field, ' ');
        _ = words.next();
        const code = std.mem.trimEnd(u8, words.next() orelse "", "\r\n");
        const status = std.fmt.parseInt(u16, code, 10) catch
            return t.reject(error.InvalidResponse);
        if (code.len != 3 or status < 100 or status > 599)
            return t.reject(error.InvalidResponse);
        t.status = status;
    } else if (std.mem.eql(u8, field, "\r\n") or std.mem.eql(u8, field, "\n")) {
        const status = t.status orelse return t.reject(error.InvalidResponse);
        if (status == 101) return t.reject(error.InvalidResponse);
        if (status < 200) {
            t.status = null;
            t.content_type = .missing;
            t.unsupported_encoding = false;
            return len;
        }
        if (status >= 300 and status < 400 and status != 304)
            return t.reject(error.RedirectRejected);
        const status_only = t.status_only_errors and status >= 300;
        if (!status_only) {
            if (t.unsupported_encoding) return t.reject(error.InvalidResponse);
            if (t.status_only_errors) {
                // curl has already applied its framing rules (e.g. ignore CL for chunked).
                var advertised: curl.curl_off_t = -1;
                if (curl.curl_easy_getinfo(
                    t.easy,
                    curl.CURLINFO_CONTENT_LENGTH_DOWNLOAD_T,
                    &advertised,
                ) != curl.CURLE_OK) return t.reject(error.TransportFailed);
                if (advertised > @as(curl.curl_off_t, @intCast(t.max_bytes)))
                    return t.reject(error.ResponseTooLarge);
            }
        }
        const response: Response = .{ .status = status, .content_type = t.content_type };
        if (!t.sink.head(t.sink.context, response)) return t.reject(error.ConsumerRejected);
        t.response = response;
        if (status_only) {
            // Abort in the header callback so neither slow nor oversized error bodies are read.
            t.stopped_at_head = true;
            return 0;
        }
    } else if (std.ascii.startsWithIgnoreCase(field, "Content-Encoding:")) {
        const encoding = std.mem.trim(u8, field["Content-Encoding:".len..], " \t\r\n");
        if (!std.ascii.eqlIgnoreCase(encoding, "identity")) t.unsupported_encoding = true;
    } else if (std.ascii.startsWithIgnoreCase(field, "Content-Type:")) {
        t.content_type = if (t.content_type == .missing)
            classifyContentType(field["Content-Type:".len..])
        else
            .other;
    }
    return len;
}

fn receiveChunk(ptr: [*c]u8, size: usize, count: usize, data: ?*anyopaque) callconv(.c) usize {
    const t: *Transfer = @ptrCast(@alignCast(data orelse return 0));
    const len = std.math.mul(usize, size, count) catch return t.reject(error.ResponseTooLarge);
    if (t.cancel.load(.acquire)) return t.reject(error.Cancelled);
    if (t.response == null) return t.reject(error.InvalidResponse);
    if (len > t.max_bytes - t.received) return t.reject(error.ResponseTooLarge);
    if (!t.sink.chunk(t.sink.context, ptr[0..len])) return t.reject(error.ConsumerRejected);
    t.received += len;
    return len;
}

test "status-only reports final metadata and aborts at the header boundary" {
    const SinkTest = struct {
        fn head(ctx: *anyopaque, response: Response) bool {
            const capture: *Response = @ptrCast(@alignCast(ctx));
            capture.* = response;
            return true;
        }
        fn chunk(_: *anyopaque, _: []const u8) bool {
            @panic("unexpected error body");
        }
    };
    var capture: Response = .{ .status = 0 };
    const cancel: std.atomic.Value(bool) = .init(false);
    var t: Transfer = .{
        .easy = undefined, // Only a streamed success queries curl's body framing info.
        .sink = .{ .context = &capture, .head = SinkTest.head, .chunk = SinkTest.chunk },
        .cancel = &cancel,
        .max_bytes = 1,
        .status_only_errors = true,
    };
    for ([_][]const u8{
        "HTTP/1.1 103 Early Hints\r\n",       "Content-Type: text/html\r\n", "\r\n",
        "HTTP/1.1 429 Too Many Requests\r\n", "Content-Encoding: gzip\r\n",  "cOnTeNt-TyPe: TEXT/PLAIN; charset=utf-8\r\n",
    }) |line| {
        try std.testing.expectEqual(line.len, receiveHeader(@constCast(line.ptr), 1, line.len, &t));
    }
    try std.testing.expectEqual(@as(usize, 0), receiveHeader(@constCast("\r\n"), 1, 2, &t));
    try std.testing.expectEqual(Response{ .status = 429, .content_type = .text }, capture);
}
