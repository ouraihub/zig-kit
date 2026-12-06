//! Standalone OpenAI-compatible images/generations client. No tool execution or storage.
const std = @import("std");
const http = @import("zig_kit_http");
const provider_config = @import("zig_kit_provider_presets").config;
const Allocator = std.mem.Allocator;
const Usage = @import("zig_kit_activity").Usage;

const max_json_bytes = 24 * 1024 * 1024;
const max_image_bytes = 4 * 1024 * 1024;
const max_images = 4;
const max_url = 4096;
const generation_path = "/images/generations";

pub const Error = http.Error || error{ InvalidPrompt, InvalidSize, InvalidModel, InvalidEndpoint, InvalidImageUrl, InvalidImage, HttpStatus };

pub const Options = struct {
    /// Trusted provider base URL, without query or fragment. An empty path defaults to /v1.
    base_url: []const u8,
    model: []const u8,
    key: ?[]const u8 = null,
    prompt: []const u8,
    size: []const u8 = "1024x1024",
};

pub const Image = struct {
    bytes: []u8,
    /// Detected from the file signature; not a full image decode.
    mime: []const u8,
};

pub const Result = struct {
    images: []Image,
    usage: Usage = .{},

    pub fn deinit(self: *Result, allocator: Allocator) void {
        for (self.images) |image| allocator.free(image.bytes);
        allocator.free(self.images);
        self.* = undefined;
    }
};

/// Call on a worker after zig_kit_http.init. Inputs are borrowed for the call.
/// The `.awake` deadline covers the whole operation's transfers, with respective
/// per-transfer ceilings of 120s (generation) and 60s (each download).
/// Requests one image; accepts 1–4 results as LumaKit does.
/// Caps response JSON at 24 MiB and each image at 4 MiB. A string `b64_json`
/// takes precedence over `url`; URL downloads use public HTTPS without
/// credentials, proxies, or redirects. Provider errors never expose body text.
/// No partial success: the caller owns all returned bytes and must call
/// `Result.deinit` with the same allocator.
pub fn run(a: Allocator, io: std.Io, options: Options, cancel: *const std.atomic.Value(bool), deadline: std.Io.Clock.Timestamp) Error!Result {
    if (deadline.clock != .awake) return error.InvalidRequest;
    if (cancel.load(.acquire)) return error.Cancelled;
    const body = try payload(a, options);
    defer a.free(body);
    const url = try providerUrl(a, options.base_url);
    defer a.free(url);
    const json = try fetch(a, io, cancel, .{
        .url = url,
        .deadline = cappedDeadline(io, deadline, 120_000),
        .max_bytes = max_json_bytes,
        .auth = if (options.key) |key| .{ .bearer = key } else .none,
        .body = body,
        .accept = .json,
        .status_only_errors = true,
    });
    defer a.free(json);
    const parsed = try parseReply(a, json);
    defer parsed.deinit();
    const images = try a.alloc(Image, parsed.value.data.len);
    errdefer a.free(images);
    var initialized: usize = 0;
    errdefer for (images[0..initialized]) |image| a.free(image.bytes);
    for (parsed.value.data, images) |item, *image| {
        if (cancel.load(.acquire)) return error.Cancelled;
        const bytes = if (item.b64_json) |encoded| try decode(a, encoded) else download: {
            const target = item.url orelse return error.InvalidResponse;
            try validateImageUrl(target);
            const download_url = try a.dupeSentinel(u8, target, 0);
            defer a.free(download_url);
            break :download try fetch(a, io, cancel, downloadRequest(download_url, cappedDeadline(io, deadline, 60_000)));
        };
        errdefer a.free(bytes);
        image.* = .{ .bytes = bytes, .mime = try imageMime(bytes) };
        initialized += 1;
    }
    if (cancel.load(.acquire)) return error.Cancelled;
    return .{ .images = images, .usage = imageUsage(parsed.value.usage) };
}

fn downloadRequest(url: [:0]const u8, deadline: std.Io.Clock.Timestamp) http.Request {
    return .{
        .url = url,
        .deadline = deadline,
        .max_bytes = max_image_bytes,
        .auth = .none,
        .status_only_errors = true,
        // Gate the actual sockaddr at socket creation. There is no
        // validate-then-resolve gap; transport also forbids proxies/redirects.
        .public_only = true,
    };
}

fn cappedDeadline(io: std.Io, deadline: std.Io.Clock.Timestamp, ms: i64) std.Io.Clock.Timestamp {
    const cap = std.Io.Clock.Timestamp.now(io, .awake).addDuration(.{ .raw = .fromMilliseconds(ms), .clock = .awake });
    return if (cap.raw.nanoseconds < deadline.raw.nanoseconds) cap else deadline;
}

fn providerUrl(a: Allocator, base: []const u8) Error![:0]u8 {
    const uri = parseUrl(base, true) orelse return error.InvalidEndpoint;
    const prefix = std.mem.trimEnd(u8, base, "/");
    const version = if (provider_config.needsDefaultVersion(uri)) "/v1" else "";
    if (prefix.len + version.len + generation_path.len > max_url) return error.InvalidEndpoint;
    return std.fmt.allocPrintSentinel(a, "{s}{s}" ++ generation_path, .{ prefix, version }, 0);
}

fn validateImageUrl(raw: []const u8) Error!void {
    const uri = parseUrl(raw, false) orelse return error.InvalidImageUrl;
    const host = std.mem.trimEnd(u8, uri.host.?.percent_encoded, ".");
    if (std.ascii.eqlIgnoreCase(host, "localhost") or std.ascii.endsWithIgnoreCase(host, ".localhost")) return error.InvalidImageUrl;
}

// Match the transport's HTTPS/loopback contract before allocating a request.
// Check the authority separately so a partial URI parse cannot hide credentials
// or a malformed port. Do not normalize signed query strings.
fn parseUrl(raw: []const u8, provider: bool) ?std.Uri {
    if (raw.len > max_url) return null;
    const https = std.mem.startsWith(u8, raw, "https://");
    if (!https and (!provider or !std.mem.startsWith(u8, raw, "http://"))) return null;
    for (raw, 0..) |ch, i| {
        if (ch <= ' ' or ch >= 127 or ch == '\\') return null;
        if (ch == '%' and (raw.len - i < 3 or !std.ascii.isHex(raw[i + 1]) or !std.ascii.isHex(raw[i + 2]))) return null;
    }
    const start: usize = if (https) "https://".len else "http://".len;
    const end = std.mem.findAnyPos(u8, raw, start, "/?#") orelse raw.len;
    const authority = raw[start..end];
    if (authority.len == 0 or std.mem.findAny(u8, authority, "%@") != null) return null;
    const uri = std.Uri.parse(raw) catch return null;
    if (uri.user != null or uri.password != null or uri.fragment != null or uri.port == 0 or
        (provider and uri.query != null)) return null;
    const host = (uri.host orelse return null).percent_encoded;
    if (host.len == 0) return null;
    const port = std.mem.cutPrefix(u8, authority, host) orelse return null;
    if (port.len != 0) {
        if (port[0] != ':' or uri.port == null) return null;
        for (port[1..]) |ch| if (!std.ascii.isDigit(ch)) return null;
    }
    if (host[0] == '[') {
        if (host[host.len - 1] != ']') return null;
        _ = std.Io.net.Ip6Address.parse(host[1 .. host.len - 1], 0) catch return null;
    } else std.Io.net.HostName.validate(host) catch return null;
    if (!https and !std.mem.eql(u8, host, "127.0.0.1") and !std.mem.eql(u8, host, "[::1]")) return null;
    return uri;
}

// Rust str::trim uses Unicode White_Space. Count scalar values in the trimmed
// span, not bytes or grapheme clusters.
fn trimmed(text: []const u8, limit: usize) ?[]const u8 {
    var it = (std.unicode.Utf8View.init(text) catch return null).iterator();
    var start: usize = 0;
    var end: usize = 0;
    var count: usize = 0;
    while (true) {
        const offset = it.i;
        const cp = it.nextCodepoint() orelse break;
        const space = switch (cp) {
            0x09...0x0d, 0x20, 0x85, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000 => true,
            else => false,
        };
        if (space and end == 0) continue;
        count += 1;
        if (space) continue;
        if (count > limit) return null;
        if (end == 0) start = offset;
        end = it.i;
    }
    return if (end == 0) null else text[start..end];
}

fn payload(a: Allocator, options: Options) Error![]u8 {
    const prompt = trimmed(options.prompt, 4000) orelse return error.InvalidPrompt;
    const size = options.size;
    if (!std.mem.eql(u8, size, "1024x1024") and !std.mem.eql(u8, size, "1024x1536") and
        !std.mem.eql(u8, size, "1536x1024")) return error.InvalidSize;
    _ = trimmed(options.model, std.math.maxInt(usize)) orelse return error.InvalidModel;
    return std.json.Stringify.valueAlloc(a, .{ .prompt = prompt, .size = size, .model = options.model, .n = 1 }, .{});
}

const Reply = struct {
    data: []const struct { b64_json: ?[]const u8 = null, url: ?[]const u8 = null },
    usage: std.json.Value = .null,
};

fn imageUsage(value: std.json.Value) Usage {
    if (value != .object) return .{};
    return .{
        .input = usageCount(value.object.get("input_tokens") orelse .null),
        .output = usageCount(value.object.get("output_tokens") orelse .null),
    };
}

fn usageCount(value: std.json.Value) ?u64 {
    if (value != .number_string or value.number_string[0] == '-') return null;
    return std.fmt.parseInt(u64, value.number_string, 10) catch null;
}

fn parseReply(a: Allocator, json: []const u8) Error!std.json.Parsed(Reply) {
    if (json.len > max_json_bytes) return error.ResponseTooLarge;
    const parsed = std.json.parseFromSlice(Reply, a, json, .{
        .ignore_unknown_fields = true,
        .parse_numbers = false,
    }) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidResponse,
    };
    errdefer parsed.deinit();
    if (parsed.value.data.len == 0 or parsed.value.data.len > max_images) return error.InvalidResponse;
    return parsed;
}

fn decode(a: Allocator, encoded: []const u8) Error![]u8 {
    if (encoded.len > std.base64.standard.Encoder.calcSize(max_image_bytes)) return error.ResponseTooLarge;
    const decoder = std.base64.standard.Decoder;
    const size = decoder.calcSizeForSlice(encoded) catch return error.InvalidImage;
    if (size > max_image_bytes) return error.ResponseTooLarge;
    const bytes = try a.alloc(u8, size);
    errdefer a.free(bytes);
    decoder.decode(bytes, encoded) catch return error.InvalidImage;
    return bytes;
}

fn imageMime(bytes: []const u8) Error![]const u8 {
    const starts = std.mem.startsWith;
    if (starts(u8, bytes, "\x89PNG\r\n\x1a\n")) return "image/png";
    if (starts(u8, bytes, "\xff\xd8\xff")) return "image/jpeg";
    if (starts(u8, bytes, "GIF87a") or starts(u8, bytes, "GIF89a")) return "image/gif";
    if (bytes.len >= 12 and starts(u8, bytes, "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP")) return "image/webp";
    return error.InvalidImage;
}

const Body = struct {
    allocator: Allocator,
    bytes: std.ArrayList(u8) = .empty,
    oom: bool = false,

    fn head(_: *anyopaque, _: http.Response) bool {
        return true;
    }

    fn chunk(ctx: *anyopaque, bytes: []const u8) bool {
        const self: *Body = @ptrCast(@alignCast(ctx));
        self.bytes.appendSlice(self.allocator, bytes) catch {
            self.oom = true;
            return false;
        };
        return true;
    }
};

fn fetch(a: Allocator, io: std.Io, cancel: *const std.atomic.Value(bool), req: http.Request) Error![]u8 {
    var body: Body = .{ .allocator = a };
    defer body.bytes.deinit(a);
    const response = http.execute(io, req, cancel, .{ .context = &body, .head = Body.head, .chunk = Body.chunk }) catch |err| {
        return if (body.oom) error.OutOfMemory else err;
    };
    if (response.status < 200 or response.status >= 300) return error.HttpStatus;
    return body.bytes.toOwnedSlice(a);
}

test "reference provider endpoint and exact four-field payload" {
    const a = std.testing.allocator;
    var options: Options = .{ .base_url = "https://example.com/v1//", .model = "image-model", .prompt = "\u{3000}a猫\n" };
    const url = try providerUrl(a, options.base_url);
    defer a.free(url);
    try std.testing.expectEqualStrings("https://example.com/v1/images/generations", url);
    const body = try payload(a, options);
    defer a.free(body);
    try std.testing.expectEqualStrings("{\"prompt\":\"a猫\",\"size\":\"1024x1024\",\"model\":\"image-model\",\"n\":1}", body);
    options.size = "512x512";
    try std.testing.expectError(error.InvalidSize, payload(a, options));
    options.prompt = "\u{85}\t ";
    try std.testing.expectError(error.InvalidPrompt, payload(a, options));
    const chars: [4001][3]u8 = @splat("猫".*);
    const utf8 = std.mem.asBytes(&chars);
    try std.testing.expect(trimmed(utf8[0 .. 4000 * 3], 4000) != null);
    try std.testing.expect(trimmed(utf8, 4000) == null);
    try std.testing.expect(trimmed("\xff", 4000) == null);
    try std.testing.expectError(error.InvalidEndpoint, providerUrl(a, "https://example.com/v1?key=secret"));
}

test "bounded provider reply and image signatures" {
    const a = std.testing.allocator;
    const reply = try parseReply(a, "{\"data\":[{\"b64_json\":\"iVBORw0KGgo=\"}],\"created\":1}");
    defer reply.deinit();
    const bytes = try decode(a, reply.value.data[0].b64_json.?);
    defer a.free(bytes);
    try std.testing.expectEqualStrings("image/png", try imageMime(bytes));
    try std.testing.expectError(error.InvalidImage, decode(a, "!!!!"));
    try std.testing.expectError(error.InvalidImage, imageMime("<html>error</html>"));
    try std.testing.expectError(error.InvalidResponse, parseReply(a, "{\"data\":[]}"));
    try std.testing.expectError(error.InvalidResponse, parseReply(a, "{\"data\":[{},{},{},{},{}]}"));
}

test "download URLs require HTTPS without credentials or fragments; signed queries survive" {
    try validateImageUrl("https://cdn.example.com/image.png?sig=a%2Bb");
    for ([_][]const u8{
        "http://127.0.0.1/image.png",      "https://user@example.com/image.png",
        "https://example.com/image.png#x", "https://a.Localhost./image.png",
        "https://exa%6dple.com/image.png", "https://example.com/bad%2",
    }) |url| try std.testing.expectError(error.InvalidImageUrl, validateImageUrl(url));
}

test "cancelled generation does not reach transport" {
    const cancel: std.atomic.Value(bool) = .init(true);
    const io = std.testing.io;
    const deadline = std.Io.Clock.Timestamp.now(io, .awake);
    try std.testing.expectError(error.Cancelled, run(std.testing.allocator, io, .{
        .base_url = "https://example.com/v1",
        .model = "image-model",
        .prompt = "a cat",
    }, &cancel, deadline));
}

test "download request is a credential-free, bounded public-only GET" {
    const url = "https://cdn.example.com/image.png?sig=a%2Bb";
    const deadline = std.Io.Clock.Timestamp.now(std.testing.io, .awake);
    const req = downloadRequest(url, deadline);
    try std.testing.expectEqualStrings(url, req.url);
    try std.testing.expect(req.auth == .none and req.body == null and req.public_only);
    try std.testing.expectEqual(@as(u32, 4 * 1024 * 1024), req.max_bytes);
}
