//! Provider request validation, URL projection and JSON encoding.
const std = @import("std");
const providers = @import("zig_kit_provider_presets");
const wire = @import("chat_wire.zig");
const Message = wire.Message;
const Options = wire.Options;
const Error = wire.Error;
const Allocator = std.mem.Allocator;
const drawing = @import("chat_image_request.zig");
const max_input_bytes = 1024 * 1024;
const max_images = 4; // Across the request, for a combined limit of 16 MiB of raw images.
const max_image_bytes = 4 * 1024 * 1024;
const image_input_tokens = 4096;
const native_search_input_tokens = 256;
const max_url = 4096;
const eql = std.mem.eql;
const testing = std.testing;
const validate = wire.validate;

pub fn validatedEndpoint(options: Options) Error!Endpoint {
    const target = try endpoint(options);
    const config = providers.config;
    if (!config.validId(options.model, config.max_id_bytes) or options.messages.len == 0 or
        options.max_input == 0 or options.max_output == 0) return error.InvalidInput;
    if (options.web_search and options.protocol == .openai_chat) return error.InvalidInput;
    if (options.image_exchange.len > 2) return error.InvalidInput;
    if (options.key) |key| {
        if (key.len == 0 or key.len > 16 * 1024) return error.InvalidInput;
        for (key) |ch| if (ch < 0x21 or ch > 0x7e) return error.InvalidInput;
    }
    if (options.effort) |effort| {
        // The shipped OpenAI and Anthropic effort dialects do not accept "auto".
        const Level = enum { none, minimal, low, medium, high, xhigh, max };
        const level = std.meta.stringToEnum(Level, effort) orelse return error.InvalidEffort;
        if (options.protocol == .anthropic_messages and level == .minimal)
            return error.InvalidEffort;
    }
    var bytes: usize = 0;
    var images: usize = 0;
    for (options.messages) |msg| {
        if (msg.text.len > max_input_bytes - bytes) return error.InputTooLarge;
        bytes += msg.text.len;
        if (msg.images.len > max_images - images) return error.InputTooLarge;
        images += msg.images.len;
        if (msg.images.len != 0 and msg.role != .user) return error.InvalidInput;
        for (msg.images) |image| try validateImage(image);
    }
    // ponytail: LumaKit's conservative scalar and fixed image estimate, not a tokenizer.
    var estimate: u64 = @as(u64, images) * image_input_tokens;
    if (options.web_search) estimate += native_search_input_tokens;
    for (options.messages) |msg| {
        estimate += try estimateMessage(msg.text);
        if (estimate > options.max_input) return error.InputBudgetExceeded;
    }
    return target;
}

fn validateImage(image: wire.Image) Error!void {
    const data = image.data;
    if (data.len > max_image_bytes) return error.InputTooLarge;
    if (data.len == 0) return error.InvalidInput;
    const starts = std.mem.startsWith;
    const valid = if (eql(u8, image.mime, "image/png"))
        starts(u8, data, "\x89PNG\r\n\x1a\n")
    else if (eql(u8, image.mime, "image/jpeg"))
        starts(u8, data, "\xff\xd8\xff")
    else if (eql(u8, image.mime, "image/webp"))
        data.len >= 12 and eql(u8, data[0..4], "RIFF") and eql(u8, data[8..12], "WEBP")
    else if (eql(u8, image.mime, "image/gif"))
        starts(u8, data, "GIF87a") or starts(u8, data, "GIF89a")
    else
        false;
    if (!valid) return error.InvalidInput;
}

/// Conservative admission estimate shared with the host's context indicator, not tokenizer output.
pub fn estimateMessage(text: []const u8) error{InvalidInput}!u64 {
    const scalars = std.unicode.utf8CountCodepoints(text) catch return error.InvalidInput;
    return 4 *| @as(u64, scalars) +| 32;
}

const Endpoint = struct {
    loopback_prefix: []const u8,
    base: []const u8,
    suffix: []const u8,
    openai_direct: bool,
};

fn endpoint(options: Options) Error!Endpoint {
    if (!providers.config.valid(options.base_url)) return error.InvalidEndpoint;
    const base = std.mem.trimEnd(u8, options.base_url, "/");
    const uri = std.Uri.parse(base) catch return error.InvalidEndpoint;
    const host = uri.host.?.percent_encoded;
    const plain = eql(u8, uri.scheme, "http");
    // Match model discovery: use literal loopback so there is no resolver or proxy involved.
    const loopback = if (!plain) "" else if (host[0] == '[')
        "http://[::1]"
    else
        "http://127.0.0.1";
    const rest = if (plain) base["http://".len + host.len ..] else base;
    const default_version = providers.config.needsDefaultVersion(uri);
    const suffix = switch (options.protocol) {
        .openai_chat => if (default_version) "/v1/chat/completions" else "/chat/completions",
        .openai_responses => if (default_version) "/v1/responses" else "/responses",
        .anthropic_messages => if (default_version) "/v1/messages" else "/messages",
    };
    if (loopback.len + rest.len + suffix.len > max_url) return error.InvalidEndpoint;
    return .{
        .loopback_prefix = loopback,
        .base = rest,
        .suffix = suffix,
        .openai_direct = !plain and std.ascii.eqlIgnoreCase(host, "api.openai.com"),
    };
}

const History = struct {
    messages: []const Message,
    exchanges: []const wire.ImageExchange,
    protocol: wire.Protocol,

    pub fn jsonStringify(h: History, jw: *std.json.Stringify) !void {
        try jw.beginArray();
        for (h.messages) |msg| try writeMessage(jw, h.protocol, msg);
        for (h.exchanges) |*exchange| try drawing.exchange(jw, h.protocol, exchange);
        try jw.endArray();
    }
};

fn writeMessage(jw: *std.json.Stringify, protocol: wire.Protocol, msg: Message) !void {
    if (msg.images.len == 0) {
        try jw.write(.{ .role = msg.role, .content = msg.text });
        return;
    }
    try jw.beginObject();
    try jw.objectField("role");
    try jw.write(msg.role);
    try jw.objectField("content");
    try jw.beginArray();
    try jw.write(.{ .type = if (protocol == .openai_responses) @as([]const u8, "input_text") else "text", .text = msg.text });
    for (msg.images) |image| switch (protocol) {
        .openai_chat => try jw.write(.{ .type = "image_url", .image_url = .{ .url = ImageData{ .bytes = image.data, .mime = image.mime } } }),
        .openai_responses => try jw.write(.{ .type = "input_image", .image_url = ImageData{ .bytes = image.data, .mime = image.mime } }),
        .anthropic_messages => try jw.write(.{ .type = "image", .source = .{ .type = "base64", .media_type = image.mime, .data = ImageData{ .bytes = image.data } } }),
    };
    try jw.endArray();
    try jw.endObject();
}

const ImageData = struct {
    bytes: []const u8,
    mime: ?[]const u8 = null, // Present only for a data URL.

    pub fn jsonStringify(image: ImageData, jw: *std.json.Stringify) !void {
        // Both the validated MIME and the Base64 alphabet are JSON-safe ASCII.
        try jw.beginWriteRaw();
        try jw.writer.writeByte('"');
        if (image.mime) |mime| try jw.writer.print("data:{s};base64,", .{mime});
        const encoder = std.base64.standard.Encoder;
        const buf = try jw.writer.writableSlice(encoder.calcSize(image.bytes.len));
        _ = encoder.encode(buf, image.bytes);
        try jw.writer.writeByte('"');
        jw.endWriteRaw();
    }
};

/// The caller must validate options before encoding.
pub fn encode(a: Allocator, options: Options, target: Endpoint) Allocator.Error![]u8 {
    const flags: std.json.Stringify.Options = .{ .emit_null_optional_fields = false };
    const h: History = .{ .messages = options.messages, .exchanges = options.image_exchange, .protocol = options.protocol };
    const effort = options.effort;
    const tools: ?drawing.Tools = if (options.generation or options.web_search)
        .{ .options = options }
    else
        null;
    return switch (options.protocol) {
        .openai_chat => std.json.Stringify.valueAlloc(a, .{
            .model = options.model,
            .messages = h,
            .max_tokens = options.max_output,
            .stream = options.stream,
            .stream_options = if (options.stream) .{ .include_usage = true } else null,
            .reasoning_effort = effort,
            .tools = tools,
            .parallel_tool_calls = if (options.generation) @as(?bool, false) else null,
        }, flags),
        .openai_responses => std.json.Stringify.valueAlloc(a, .{
            .model = options.model,
            .input = h,
            .max_output_tokens = options.max_output,
            .stream = options.stream,
            .tools = tools,
            .parallel_tool_calls = if (options.generation) @as(?bool, false) else null,
            .reasoning = if (effort) |level| .{
                .effort = level,
                .summary = if (target.openai_direct) @as(?[]const u8, "auto") else null,
            } else null,
        }, flags),
        .anthropic_messages => std.json.Stringify.valueAlloc(a, .{
            .model = options.model,
            .messages = h,
            .max_tokens = options.max_output,
            .stream = options.stream,
            .tools = tools,
            .thinking = if (effort) |level| .{
                .type = if (eql(u8, level, "none")) @as([]const u8, "disabled") else "adaptive",
            } else null,
            .output_config = if (effort) |level|
                if (eql(u8, level, "none")) null else .{ .effort = level }
            else
                null,
        }, flags),
    };
}

test "requests preserve saved version and history; effort off differs from inherit" {
    var o: Options = .{
        .protocol = .openai_chat,
        .base_url = "http://localhost:1234/vendor/v2///",
        .model = "fixture/model",
        .messages = &.{ .{ .role = .user, .text = "你\n" }, .{ .role = .assistant, .text = "ok" } },
        .max_output = 128,
        .max_input = 80,
    };
    const fixtures = .{
        .{ .openai_chat, "/chat/completions", null, "messages", "max_tokens", true },
        .{ .openai_chat, "/chat/completions", "none", "messages", "max_tokens", false },
        .{ .openai_responses, "/responses", "high", "input", "max_output_tokens", false },
        .{ .anthropic_messages, "/messages", "none", "messages", "max_tokens", true },
        .{ .anthropic_messages, "/messages", "max", "messages", "max_tokens", false },
    };
    inline for (fixtures) |f| {
        o.protocol = f[0];
        o.stream = f[5];
        o.effort = f[2];
        try validate(o);
        const target = try endpoint(o);
        try testing.expectEqualStrings("http://127.0.0.1", target.loopback_prefix);
        try testing.expectEqualStrings(":1234/vendor/v2", target.base);
        try testing.expectEqualStrings(f[1], target.suffix);
        const body = try encode(testing.allocator, o, target);
        defer testing.allocator.free(body);
        const json = try std.json.parseFromSlice(std.json.Value, testing.allocator, body, .{});
        defer json.deinit();
        const fields = json.value.object;
        const messages = fields.get(f[3]).?.array.items;
        try testing.expectEqualStrings("user", messages[0].object.get("role").?.string);
        try testing.expectEqualStrings("你\n", messages[0].object.get("content").?.string);
        try testing.expectEqualStrings("assistant", messages[1].object.get("role").?.string);
        try testing.expectEqual(@as(i64, 128), fields.get(f[4]).?.integer);
        try testing.expectEqual(o.stream, fields.get("stream").?.bool);
        try testing.expect(!fields.contains("tools"));
        switch (o.protocol) {
            .openai_chat => {
                if (o.effort) |level| {
                    try testing.expectEqualStrings(level, fields.get("reasoning_effort").?.string);
                    try testing.expect(!fields.contains("stream_options"));
                } else {
                    try testing.expect(!fields.contains("reasoning_effort"));
                    const stream_opts = fields.get("stream_options").?.object;
                    try testing.expect(stream_opts.get("include_usage").?.bool);
                }
            },
            .openai_responses => {
                const reasoning = fields.get("reasoning").?.object;
                try testing.expectEqualStrings("high", reasoning.get("effort").?.string);
                try testing.expect(!reasoning.contains("summary"));
            },
            .anthropic_messages => {
                const thinking = fields.get("thinking").?.object.get("type").?.string;
                if (eql(u8, o.effort.?, "none")) {
                    try testing.expectEqualStrings("disabled", thinking);
                    try testing.expect(!fields.contains("output_config"));
                } else {
                    try testing.expectEqualStrings("adaptive", thinking);
                    const config = fields.get("output_config").?.object;
                    try testing.expectEqualStrings("max", config.get("effort").?.string);
                }
            },
        }
    }
    o.effort = "minimal";
    try testing.expectError(error.InvalidEffort, validate(o));
    o.protocol = .openai_chat;
    try validate(o);
    o.effort = "auto";
    try testing.expectError(error.InvalidEffort, validate(o));
    o.effort = null;
    o.key = "key\r\n";
    try testing.expectError(error.InvalidInput, validate(o));
    o.key = null;
    o.max_input = 79;
    try testing.expectError(error.InputBudgetExceeded, validate(o));
    o.base_url = "https://example.invalid/v1?x=1";
    try testing.expectError(error.InvalidEndpoint, validate(o));
}

test "request validation bounds raw text and rejects malformed UTF-8" {
    var opts: Options = .{
        .protocol = .anthropic_messages,
        .base_url = "http://[0:0:0:0:0:0:0:1]:4321/custom",
        .model = "test/anthropic",
        .messages = &.{.{ .role = .user, .text = "\xc0\x80" }},
        .max_input = 5 * 1024 * 1024,
        .max_output = 1024,
    };
    try testing.expectError(error.InvalidInput, validate(opts));
    const target = try endpoint(opts);
    try testing.expectEqualStrings("http://[::1]", target.loopback_prefix);
    try testing.expectEqualStrings(":4321/custom", target.base);
    const large = try testing.allocator.alloc(u8, max_input_bytes);
    defer testing.allocator.free(large);
    @memset(large, 'x');
    opts.messages = &.{ .{ .role = .user, .text = large }, .{ .role = .assistant, .text = "x" } };
    try testing.expectError(error.InputTooLarge, validate(opts));
}

test "native search uses the reference tool shape and reserves input budget" {
    var o: Options = .{
        .protocol = .openai_chat,
        .base_url = "https://fixture.invalid/v1",
        .model = "fixture",
        .messages = &.{.{ .role = .user, .text = "a" }},
        .max_input = 292,
        .max_output = 1,
        .web_search = true,
    };
    try testing.expectError(error.InvalidInput, validate(o));
    const tests = .{
        .{ .openai_responses, "[{\"type\":\"web_search\"}]" },
        .{ .anthropic_messages, "[{\"type\":\"web_search_20250305\",\"name\":\"web_search\",\"max_uses\":5}]" },
    };
    inline for (tests) |fixture| {
        o.protocol = fixture[0];
        const target = try validatedEndpoint(o);
        const body = try encode(testing.allocator, o, target);
        defer testing.allocator.free(body);
        const json = try std.json.parseFromSlice(std.json.Value, testing.allocator, body, .{});
        defer json.deinit();
        const tools = try std.json.Stringify.valueAlloc(
            testing.allocator,
            json.value.object.get("tools").?,
            .{},
        );
        defer testing.allocator.free(tools);
        try testing.expectEqualStrings(fixture[1], tools);
    }
    o.max_input -= 1;
    try testing.expectError(error.InputBudgetExceeded, validate(o));
}

test "raw images are encoded with provider-specific content parts" {
    var o: Options = .{
        .protocol = .openai_chat,
        .base_url = "https://fixture.invalid/v1",
        .model = "fixture",
        .messages = &.{.{ .role = .user, .text = "", .images = &.{png} }},
        .max_output = 1,
        .max_input = 32 + image_input_tokens,
    };
    const fixtures = .{
        .{ .openai_chat, "messages", "[{\"type\":\"text\",\"text\":\"\"},{\"type\":\"image_url\",\"image_url\":{" ++
            "\"url\":\"data:image/png;base64,iVBORw0KGgo=\"}}]" },
        .{ .openai_responses, "input", "[{\"type\":\"input_text\",\"text\":\"\"},{\"type\":\"input_image\"," ++
            "\"image_url\":\"data:image/png;base64,iVBORw0KGgo=\"}]" },
        .{ .anthropic_messages, "messages", "[{\"type\":\"text\",\"text\":\"\"},{\"type\":\"image\",\"source\":{\"type\":\"base64\"," ++
            "\"media_type\":\"image/png\",\"data\":\"iVBORw0KGgo=\"}}]" },
    };
    inline for (fixtures) |fixture| {
        o.protocol = fixture[0];
        const body = try encode(testing.allocator, o, try validatedEndpoint(o));
        defer testing.allocator.free(body);
        const json = try std.json.parseFromSlice(std.json.Value, testing.allocator, body, .{});
        defer json.deinit();
        const msg = json.value.object.get(fixture[1]).?.array.items[0].object;
        try testing.expectEqualStrings("user", msg.get("role").?.string);
        const parts = try std.json.Stringify.valueAlloc(testing.allocator, msg.get("content").?, .{});
        defer testing.allocator.free(parts);
        try testing.expectEqualStrings(fixture[2], parts);
    }
}

const png: wire.Image = .{ .mime = "image/png", .data = "\x89PNG\r\n\x1a\n" };

test "image count and token estimates include history; MIME, bytes and role are checked" {
    var history = [_]Message{
        .{ .role = .user, .text = "", .images = &.{ png, png, png } },
        .{ .role = .user, .text = "", .images = &.{png} },
    };
    var o: Options = .{
        .protocol = .openai_responses,
        .base_url = "https://fixture.invalid/v1",
        .model = "fixture",
        .messages = &history,
        .max_output = 1,
        .max_input = 64 + max_images * image_input_tokens,
    };
    try validate(o);
    o.max_input -= 1;
    try testing.expectError(error.InputBudgetExceeded, validate(o));
    o.max_input += 1;
    history[1].images = &.{ png, png };
    try testing.expectError(error.InputTooLarge, validate(o));
    history[1].images = &.{png};
    history[1].role = .assistant;
    try testing.expectError(error.InvalidInput, validate(o));
    history[1].role = .user;
    const bad = [_]wire.Image{
        .{ .mime = "image/svg+xml", .data = png.data },
        .{ .mime = "image/gif", .data = png.data },
        .{ .mime = "image/png", .data = "" },
    };
    for (&bad) |*image| {
        history[1].images = image[0..1];
        try testing.expectError(error.InvalidInput, validate(o));
    }
    const oversized = try testing.allocator.alloc(u8, max_image_bytes + 1);
    defer testing.allocator.free(oversized);
    history[1].images = &.{.{ .mime = png.mime, .data = oversized }};
    try testing.expectError(error.InputTooLarge, validate(o));
}
