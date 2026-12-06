//! Provider chat wire. The host owns model policy, curl lifecycle and persistence.
const std = @import("std");
const http = @import("zig_kit_http");
const providers = @import("zig_kit_provider_presets");
const request = @import("chat_request.zig");
const response = @import("chat_response.zig");
const Allocator = std.mem.Allocator;

pub const Protocol = providers.Protocol;
pub const Error = http.Error || response.Error || error{
    InvalidEndpoint,
    InvalidInput,
    InvalidEffort,
    InputTooLarge,
    InputBudgetExceeded,
};
pub const ImageCall = response.ImageCall;
pub const ImageExchange = struct { call: ImageCall, succeeded: bool };
pub const Image = struct { mime: []const u8, data: []const u8 };
pub const Message = struct {
    role: enum { user, assistant },
    text: []const u8,
    /// User messages only; at most four images per request and 4 MiB per image.
    images: []const Image = &.{},
};
pub const Options = struct {
    protocol: Protocol,
    /// Trusted provider base URL. A root-only URL defaults to /v1.
    base_url: []const u8,
    model: []const u8,
    key: ?[]const u8 = null,
    messages: []const Message,
    stream: bool = true,
    /// Native provider search; supported by Responses and Anthropic Messages only.
    web_search: bool = false,
    max_output: u32,
    /// Effective input allowance; the caller reserves output against the model context first.
    max_input: u32,
    /// Null inherits the provider default; "none" explicitly disables reasoning.
    effort: ?[]const u8 = null,
    /// Enables the fixed generate_image tool declaration.
    generation: bool = false,
    /// Prior generate_image calls/results appended to the encoded history.
    image_exchange: []const ImageExchange = &.{},
};
pub const Sink = struct {
    context: *anyopaque,
    /// Called synchronously on the executing worker. Text is only borrowed for the call.
    /// False stops delivery. Text already appended remains provisional until execute succeeds.
    append: *const fn (*anyopaque, []const u8) bool,
};
pub const Activity = @import("zig_kit_activity");
/// Provider totals; null means unavailable rather than zero.
pub const Usage = response.Usage;
pub const estimateMessage = request.estimateMessage;
/// Owned citations returned with a successful response. Iterate with `sources.iterator()`.
pub const Sources = @import("chat_search.zig").Sources;
pub const Result = struct { status: u16, usage: Usage = .{}, sources: Sources = .{}, image_call: ?ImageCall = null };
pub const image_generation = @import("image_generation.zig");
/// Absolute transport budget. A synchronous sink must bound its own blocking.
pub const request_timeout: std.Io.Duration = .fromSeconds(120);
const max_response = 4 * 1024 * 1024;
const eql = std.mem.eql;

/// Validates a request before persistence. No allocation, I/O, or credential requirement.
pub fn validate(options: Options) Error!void {
    _ = try request.validatedEndpoint(options);
}

/// Sends one request with no implicit retry. Non-2xx bodies are not consumed.
/// Redirects rejected by the transport are returned as `error.RedirectRejected`.
pub fn execute(
    a: Allocator,
    io: std.Io,
    cancel: *const std.atomic.Value(bool),
    options: Options,
    sink: Sink,
) Error!Result {
    if (cancel.load(.acquire)) return error.Cancelled;
    const deadline = std.Io.Clock.Timestamp.now(io, .awake).addDuration(.{
        .raw = request_timeout,
        .clock = .awake,
    });
    const target = try request.validatedEndpoint(options);
    const url = try std.fmt.allocPrintSentinel(a, "{s}{s}{s}", .{
        target.loopback_prefix, target.base, target.suffix,
    }, 0);
    defer a.free(url);
    const body = try request.encode(a, options, target);
    defer a.free(body);
    var reader: Reader = .{
        .a = a,
        .protocol = options.protocol,
        .stream = options.stream,
        .sink = sink,
        .cancel = cancel,
        .generation = options.generation,
    };
    defer reader.deinit();
    const result = http.execute(io, .{
        .url = url,
        .body = body,
        .deadline = deadline,
        .max_bytes = max_response,
        .auth = if (options.protocol == .anthropic_messages)
            .{ .anthropic = options.key }
        else if (options.key) |key|
            .{ .bearer = key }
        else
            .none,
        .accept = if (options.stream) .json_sse else .json,
        .status_only_errors = true,
    }, cancel, .{ .context = &reader, .head = Reader.head, .chunk = Reader.chunk }) catch |err|
        return reader.failure orelse err;
    return reader.finish(result.status);
}

const Reader = struct {
    a: Allocator,
    protocol: Protocol,
    stream: bool,
    sink: Sink,
    cancel: *const std.atomic.Value(bool),
    decoder: response.Decoder = .{},
    generation: bool = false,
    image_capture: @import("chat_image_call.zig").Capture = .{},
    // Holds an incomplete line in stream mode, or the entire bounded JSON body otherwise.
    pending: std.ArrayList(u8) = .empty,
    data: std.ArrayList(u8) = .empty,
    has_data: bool = false,
    error_event: bool = false,
    failure: ?Error = null,

    fn deinit(r: *Reader) void {
        r.pending.deinit(r.a);
        r.data.deinit(r.a);
    }

    fn head(_: *anyopaque, _: http.Response) bool {
        return true;
    }

    fn chunk(ctx: *anyopaque, bytes: []const u8) bool {
        const r: *Reader = @ptrCast(@alignCast(ctx));
        r.feed(bytes) catch |err| {
            r.failure = err;
            return false;
        };
        return true;
    }

    fn feed(r: *Reader, bytes: []const u8) Error!void {
        if (!r.stream) return r.pending.appendSlice(r.a, bytes);
        var start: usize = 0;
        while (std.mem.indexOfScalarPos(u8, bytes, start, '\n')) |end| {
            const fragment = bytes[start..end];
            start = end + 1;
            if (r.pending.items.len == 0) {
                try r.line(fragment);
            } else {
                try r.pending.appendSlice(r.a, fragment);
                try r.line(r.pending.items);
                r.pending.clearRetainingCapacity();
            }
        }
        try r.pending.appendSlice(r.a, bytes[start..]);
    }

    fn line(r: *Reader, bytes: []const u8) Error!void {
        const text = std.mem.cutSuffix(u8, bytes, "\r") orelse bytes;
        if (text.len == 0) {
            if (r.has_data) try r.event();
            r.data.clearRetainingCapacity();
            r.has_data = false;
            r.error_event = false;
            return;
        }
        const colon = std.mem.indexOfScalar(u8, text, ':') orelse text.len;
        const raw = if (colon < text.len) text[colon + 1 ..] else "";
        const value = std.mem.cutPrefix(u8, raw, " ") orelse raw;
        const name = text[0..colon];
        if (eql(u8, name, "data")) {
            if (r.has_data) try r.data.append(r.a, '\n');
            try r.data.appendSlice(r.a, value);
            r.has_data = true;
        } else if (eql(u8, name, "event")) {
            r.error_event = eql(u8, value, "error");
        }
    }

    fn event(r: *Reader) Error!void {
        if (r.cancel.load(.acquire)) return error.Cancelled;
        if (r.error_event) return error.ProviderFailed;
        const data = r.data.items;
        if (eql(u8, data, "[DONE]")) {
            if (r.protocol == .openai_chat) r.decoder.done = true;
            return;
        }
        const doc = try response.parse(r.a, data);
        defer doc.deinit();
        try r.image_capture.event(r.a, r.protocol, doc.value);
        const text = try r.decoder.event(r.protocol, doc.value);
        if (text) |value| try r.emit(value);
    }

    fn emit(r: *Reader, text: []const u8) Error!void {
        if (r.cancel.load(.acquire)) return error.Cancelled;
        if (text.len == 0) return;
        const accepted = r.sink.append(r.sink.context, text);
        if (r.cancel.load(.acquire)) return error.Cancelled;
        if (!accepted) return error.ConsumerRejected;
    }

    fn finish(r: *Reader, status: u16) Error!Result {
        if (status < 200 or status >= 300) return .{ .status = status };
        if (r.cancel.load(.acquire)) return error.Cancelled;
        if (r.stream) {
            // A dangling data event is not dispatched, even if it contains a terminal marker.
            const tail = r.pending.items;
            if (!r.decoder.done or r.has_data or (tail.len != 0 and tail[0] != ':'))
                return error.IncompleteResponse;
        } else {
            const doc = try response.parse(r.a, r.pending.items);
            defer doc.deinit();
            var text: response.Text = .{ .a = r.a };
            defer text.deinit();
            try r.decoder.document(r.protocol, doc.value, &text);
            try r.image_capture.document(r.a, r.protocol, doc.value);
            try r.emit(text.slice());
        }
        return .{
            .status = status,
            .usage = try r.decoder.usage(r.protocol),
            .sources = r.decoder.sources,
            .image_call = try r.image_capture.finish(r.a, r.generation),
        };
    }
};

const testing = std.testing;

const Capture = struct {
    bytes: [64]u8 = undefined,
    len: usize = 0,
    calls: usize = 0,
    reject: bool = false,

    fn append(ctx: *anyopaque, bytes: []const u8) bool {
        const c: *Capture = @ptrCast(@alignCast(ctx));
        if (c.reject or bytes.len > c.bytes.len - c.len or
            !std.unicode.utf8ValidateSlice(bytes)) return false;
        @memcpy(c.bytes[c.len..][0..bytes.len], bytes);
        c.len += bytes.len;
        c.calls += 1;
        return true;
    }

    fn reader(c: *Capture, protocol: Protocol, stream: bool) Reader {
        const cancel: *const std.atomic.Value(bool) = &.init(false);
        return .{
            .a = testing.allocator,
            .sink = .{ .context = c, .append = append },
            .cancel = cancel,
            .protocol = protocol,
            .stream = stream,
        };
    }
};

test "one-byte SSE chunks preserve UTF-8, CRLF, multiline data and tail usage" {
    const fixtures = [_]struct { Protocol, []const u8 }{
        .{ .openai_chat, ": keepalive\r\ndata: {\"choices\":[\r\ndata: {\"delta\":{\"content\":\"你🙂\"}}]}\r\n\r\n" ++
            "data: {\"choices\":[{\"finish_reason\":\"stop\"}]}\n\n" ++
            "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":12,\"completion_tokens\":3}}\n\n" },
        .{ .openai_responses, "data: {\"type\":\"response.output_text.delta\",\"delta\":\"你🙂\"}\r\n\r\n" ++
            "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\"," ++
            "\"usage\":{\"input_tokens\":12,\"output_tokens\":3}}}\r\n\r\n" },
        .{ .anthropic_messages, "data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":7," ++
            "\"cache_read_input_tokens\":3,\"cache_creation_input_tokens\":2}}}\n\n" ++
            "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"你🙂\"}}\n\n" ++
            "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}," ++
            "\"usage\":{\"output_tokens\":3}}\n\ndata: {\"type\":\"message_stop\"}\n\n" },
    };
    for (fixtures) |f| {
        var output: Capture = .{};
        var r = output.reader(f[0], true);
        defer r.deinit();
        for (f[1], 0..) |_, i| try testing.expect(Reader.chunk(&r, f[1][i..][0..1]));
        try testing.expectEqual(Usage{ .input = 12, .output = 3 }, (try r.finish(200)).usage);
        try testing.expectEqualStrings("你🙂", output.bytes[0..output.len]);
    }
}

test "missing completion and late provider failure cannot become successful streams" {
    const cases = [_]struct { Protocol, []const u8, ?Error }{
        .{ .openai_chat, "data: [DONE]\n\n", null },
        .{ .openai_chat, "data: [DONE]\n", error.IncompleteResponse },
        .{ .openai_chat, "data: [DONE]\n\nda", error.IncompleteResponse },
        .{ .openai_responses, "data: [DONE]\n\n", error.IncompleteResponse },
        .{ .anthropic_messages, "data: [DONE]\n\n", error.IncompleteResponse },
        .{ .openai_chat, "data: [DONE]\n\ndata: {\"choices\":[{\"finish_reason\":\"length\"}]}\n\n", error.IncompleteResponse },
        .{ .openai_responses, "data: {\"type\":\"response.completed\"}\n\ndata: {\"type\":\"response.failed\"}\n\n", error.ProviderFailed },
        .{ .anthropic_messages, "event: error\ndata: {}\n\n", error.ProviderFailed },
        .{ .anthropic_messages, "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"max_tokens\"}}\n\n", error.IncompleteResponse },
        .{ .openai_chat, "data: {oops}\n\n", error.InvalidResponse },
    };
    for (cases) |c| {
        var output: Capture = .{};
        var r = output.reader(c[0], true);
        defer r.deinit();
        const accepted = Reader.chunk(&r, c[1]);
        if (c[2]) |err| {
            if (accepted) try testing.expectError(err, r.finish(200)) else try testing.expectEqual(@as(?Error, err), r.failure);
        } else {
            try testing.expect(accepted);
            try testing.expectEqual(@as(u16, 200), (try r.finish(200)).status);
        }
        try testing.expectEqual(@as(usize, 0), output.calls);
    }
}

test {
    _ = response;
    _ = request;
    _ = @import("chat_search.zig");
    _ = image_generation;
}

test "preflight rejects URL and cancellation before network or sink" {
    var output: Capture = .{};
    const sink: Sink = .{ .context = &output, .append = Capture.append };
    const opts: Options = .{
        .protocol = .openai_chat,
        .base_url = "http://example.invalid",
        .model = "demo",
        .messages = &.{.{ .role = .user, .text = "ok" }},
        .max_input = 80,
        .max_output = 64,
    };
    const a = testing.allocator;
    const io = testing.io;
    try testing.expectError(error.InvalidEndpoint, execute(a, io, &.init(false), opts, sink));
    try testing.expectError(error.Cancelled, execute(a, io, &.init(true), opts, sink));
    try testing.expectEqual(@as(usize, 0), output.calls);
}

test "status-only bypasses parsing and nonstream emits validated text in one call" {
    var output: Capture = .{};
    var r = output.reader(.anthropic_messages, false);
    defer r.deinit();
    const limited = try r.finish(429);
    try testing.expectEqual(@as(u16, 429), limited.status);
    try testing.expectEqual(Usage{}, limited.usage);
    var sources = limited.sources.iterator();
    try testing.expect(sources.next() == null);
    try testing.expectEqual(@as(usize, 0), output.calls);
    try r.feed("{\"stop_reason\":\"end_turn\",\"content\":[{\"type\":\"text\",\"text\":\"a\"},");
    try r.feed("{\"type\":\"text\",\"text\":\"b\"}]}");
    output.reject = true;
    try testing.expectError(error.ConsumerRejected, r.finish(200));
    output.reject = false;
    _ = try r.finish(200);
    try testing.expectEqual(@as(usize, 1), output.calls);
    try testing.expectEqualStrings("ab", output.bytes[0..output.len]);
}

test "native search citations survive framing and JSON lifetime without changing text delivery" {
    const cases = [_]struct { Protocol, bool, []const u8 }{
        .{
            .openai_responses, true,
            \\data: {"type":"response.output_text.delta","delta":"answer"}
            \\
            \\data: {"type":"response.output_text.annotation.added","annotation":
            \\data: {"type":"url_citation","url":"https://one.example","title":"First"}}
            \\
            \\data: {"type":"response.output_item.done","item":{"type":"web_search_call","action":
            \\data: {"sources":[{"type":"url","url":"https://two.example"}]}}}
            \\
            \\data: {"type":"response.completed","response":{"status":"completed","output":[
            \\data: {"type":"message","content":[{"type":"output_text","text":"not emitted again",
            \\data: "annotations":[{"type":"url_citation","url":"https://one.example"},
            \\data: {"type":"url_citation","url":"https://two.example","title":"Second"}]}]}]}}
            \\
            \\
        },
        .{
            .openai_responses, false,
            \\{"status":"completed","output":[{"type":"message","content":[
            \\  {"type":"output_text","text":"answer","annotations":[
            \\    {"type":"file_citation","url":"https://ignored.example"},
            \\    {"type":"url_citation","url":"https://one.example","title":"First"},
            \\    {"type":"url_citation","url":"https://two.example","title":"Second"},
            \\    {"type":"url_citation","url":"javascript:alert(1)"}
            \\  ]}]}]}
        },
        .{
            .anthropic_messages, true,
            \\data: {"type":"content_block_start","content_block":{"type":"web_search_tool_result",
            \\data: "content":[{"type":"web_search_result","url":"https://one.example","title":"First"}]}}
            \\
            \\data: {"type":"content_block_delta","delta":{"type":"citations_delta","citation":
            \\data: {"type":"web_search_result_location","url":"https://one.example"}}}
            \\
            \\data: {"type":"content_block_delta","delta":{"type":"citations_delta","citation":
            \\data: {"type":"web_search_result_location","url":"https://two.example","title":"Second"}}}
            \\
            \\data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"answer"}}
            \\
            \\data: {"type":"message_stop"}
            \\
            \\
        },
        .{
            .anthropic_messages, false,
            \\{"stop_reason":"end_turn","content":[{"type":"web_search_tool_result",
            \\  "content":[{"type":"web_search_result","url":"https://one.example","title":"First"}]},
            \\  {"type":"text","text":"answer","citations":[
            \\    {"type":"web_search_result_location","url":"https://one.example"},
            \\    {"type":"web_search_result_location","url":"https://two.example","title":"Second"}
            \\  ]}]}
        },
    };
    for (cases) |case| {
        var output: Capture = .{};
        const result = finish: {
            var r = output.reader(case[0], case[1]);
            defer r.deinit();
            for (case[2], 0..) |_, i| try r.feed(case[2][i..][0..1]);
            break :finish try r.finish(200);
        };
        try testing.expectEqualStrings("answer", output.bytes[0..output.len]);
        try testing.expectEqual(@as(usize, 1), output.calls);
        var sources = result.sources.iterator();
        const first = sources.next().?;
        try testing.expectEqualStrings("https://one.example", first.url);
        try testing.expectEqualStrings("First", first.title);
        const second = sources.next().?;
        try testing.expectEqualStrings("https://two.example", second.url);
        try testing.expectEqualStrings("Second", second.title);
        try testing.expect(sources.next() == null);
    }
}
