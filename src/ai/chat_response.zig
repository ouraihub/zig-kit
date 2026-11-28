//! Provider JSON reduction; HTTP and SSE framing live in chat_wire.zig.
const std = @import("std");
const Value = std.json.Value;
const Allocator = std.mem.Allocator;
const Protocol = @import("zig_kit_provider_presets").Protocol;
const Sources = @import("chat_search.zig").Sources;
const eql = std.mem.eql;

pub const Error = error{ OutOfMemory, InvalidResponse, ProviderFailed, IncompleteResponse };
pub const Usage = @import("zig_kit_activity").Usage;

/// Fixed, owned storage for the one generate_image call accepted per round.
pub const ImageCall = struct {
    id_storage: [256]u8 = undefined,
    prompt_storage: [16_000]u8 = undefined,
    size_storage: [32]u8 = undefined,
    id_len: u16 = 0,
    prompt_len: u16 = 0,
    size_len: u8 = 0,

    pub fn init(call_id: []const u8, text: []const u8, dimensions: []const u8) Error!ImageCall {
        var call: ImageCall = .{};
        if (call_id.len == 0 or call_id.len > call.id_storage.len or
            text.len == 0 or text.len > call.prompt_storage.len or
            dimensions.len == 0 or dimensions.len > call.size_storage.len)
            return error.InvalidResponse;
        @memcpy(call.id_storage[0..call_id.len], call_id);
        @memcpy(call.prompt_storage[0..text.len], text);
        @memcpy(call.size_storage[0..dimensions.len], dimensions);
        call.id_len = @intCast(call_id.len);
        call.prompt_len = @intCast(text.len);
        call.size_len = @intCast(dimensions.len);
        return call;
    }
    pub fn id(self: *const ImageCall) []const u8 {
        return self.id_storage[0..self.id_len];
    }
    pub fn prompt(self: *const ImageCall) []const u8 {
        return self.prompt_storage[0..self.prompt_len];
    }
    pub fn size(self: *const ImageCall) []const u8 {
        return self.size_storage[0..self.size_len];
    }
};

pub const Decoder = struct {
    done: bool = false,
    counts: Usage = .{},
    cache_read: u64 = 0,
    cache_write: u64 = 0,
    sources: Sources = .{},

    pub fn usage(d: *const Decoder, protocol: Protocol) Error!Usage {
        var counts = d.counts;
        if (protocol == .anthropic_messages) if (counts.input) |input| {
            const cached = std.math.add(u64, d.cache_read, d.cache_write) catch
                return error.InvalidResponse;
            counts.input = std.math.add(u64, input, cached) catch return error.InvalidResponse;
        };
        return counts;
    }

    fn readUsage(d: *Decoder, protocol: Protocol, root: Value) Error!void {
        const value = field(root, "usage");
        if (value == .null) return;
        if (value != .object) return error.InvalidResponse;
        const chat = protocol == .openai_chat;
        if (try count(value, if (chat) "prompt_tokens" else "input_tokens")) |n|
            d.counts.input = n;
        if (try count(value, if (chat) "completion_tokens" else "output_tokens")) |n|
            d.counts.output = n;
        if (protocol == .anthropic_messages) {
            if (try count(value, "cache_read_input_tokens")) |n| d.cache_read = n;
            if (try count(value, "cache_creation_input_tokens")) |n| d.cache_write = n;
            _ = try d.usage(protocol);
        }
    }

    pub fn event(d: *Decoder, protocol: Protocol, value: Value) Error!?[]const u8 {
        if (value != .object) return error.InvalidResponse;
        if (field(value, "error") != .null or eql(u8, tag(value), "error"))
            return error.ProviderFailed;
        if (protocol == .openai_chat) {
            try d.readUsage(protocol, value);
            const choices = field(value, "choices");
            if (choices == .null and field(value, "usage") != .null) return null;
            const first = try choice(choices) orelse return null;
            const reason = try optionalString(field(first, "finish_reason"));
            if (reason) |name| {
                try chatStop(name);
                d.done = true;
            }
            const delta = field(first, "delta");
            if (delta == .null and reason != null) return null;
            return chatText(delta);
        }

        const kind = try string(field(value, "type"));
        switch (protocol) {
            .openai_chat => unreachable,
            .openai_responses => {
                if (eql(u8, kind, "response.failed")) return error.ProviderFailed;
                if (eql(u8, kind, "response.incomplete")) return error.IncompleteResponse;
                const envelope = field(value, "response");
                if (field(envelope, "error") != .null) return error.ProviderFailed;
                if (eql(u8, kind, "response.completed")) {
                    const status = try optionalString(field(envelope, "status"));
                    if (status) |name| try responsesStop(name);
                    d.done = true;
                }
                try d.readUsage(protocol, if (envelope == .object) envelope else value);
                if (eql(u8, kind, "response.output_text.delta"))
                    return try string(field(value, "delta"));
                if (eql(u8, kind, "response.refusal.delta") or eql(u8, kind, "response.refusal.done"))
                    return error.IncompleteResponse;
                d.sources.responsesEvent(kind, value);
            },
            .anthropic_messages => {
                if (eql(u8, kind, "message_start")) {
                    const message = field(value, "message");
                    try d.readUsage(protocol, message);
                    d.sources.anthropic(message);
                } else {
                    try d.readUsage(protocol, value);
                }
                if (eql(u8, kind, "message_delta")) {
                    const delta = field(value, "delta");
                    if (delta != .object) return error.InvalidResponse;
                    if (try optionalString(field(delta, "stop_reason"))) |name|
                        try anthropicStop(name);
                } else if (eql(u8, kind, "message_stop")) {
                    d.done = true;
                } else if (eql(u8, kind, "content_block_delta")) {
                    const delta = field(value, "delta");
                    const delta_kind = try string(field(delta, "type"));
                    if (eql(u8, delta_kind, "citations_delta"))
                        d.sources.anthropicCitation(field(delta, "citation"));
                    if (eql(u8, delta_kind, "text_delta"))
                        return try string(field(delta, "text"));
                } else if (eql(u8, kind, "content_block_start")) {
                    const block = field(value, "content_block");
                    d.sources.anthropicBlock(block);
                    if (eql(u8, try string(field(block, "type")), "text"))
                        return try string(field(block, "text"));
                }
            },
        }
        return null;
    }

    pub fn document(d: *Decoder, protocol: Protocol, value: Value, text: *Text) Error!void {
        if (value != .object) return error.InvalidResponse;
        if (field(value, "error") != .null or eql(u8, tag(value), "error"))
            return error.ProviderFailed;
        try d.readUsage(protocol, value);
        switch (protocol) {
            .openai_chat => {
                const first = try choice(field(value, "choices")) orelse
                    return error.InvalidResponse;
                try chatStop((try optionalString(field(first, "finish_reason"))) orelse
                    return error.IncompleteResponse);
                if (try chatText(field(first, "message"))) |part| try text.append(part);
            },
            .openai_responses => {
                try responsesStop((try optionalString(field(value, "status"))) orelse
                    return error.IncompleteResponse);
                for (try array(field(value, "output"))) |item| {
                    if (item != .object) return error.InvalidResponse;
                    const content = field(item, "content");
                    if (content != .null or eql(u8, tag(item), "message")) {
                        for (try array(content)) |part| {
                            const kind = try string(field(part, "type"));
                            if (eql(u8, kind, "output_text"))
                                try text.append(try string(field(part, "text")));
                            if (eql(u8, kind, "refusal")) return error.IncompleteResponse;
                        }
                    }
                    d.sources.responsesItem(item);
                }
            },
            .anthropic_messages => {
                try anthropicStop((try optionalString(field(value, "stop_reason"))) orelse
                    return error.IncompleteResponse);
                for (try array(field(value, "content"))) |part| {
                    if (eql(u8, try string(field(part, "type")), "text"))
                        try text.append(try string(field(part, "text")));
                    d.sources.anthropicBlock(part);
                }
            },
        }
    }
};

/// Borrow the common one-part response without a copy; join only real multipart bodies.
pub const Text = struct {
    a: Allocator,
    first: []const u8 = "",
    joined: std.ArrayList(u8) = .empty,

    pub fn deinit(t: *Text) void {
        t.joined.deinit(t.a);
    }

    pub fn slice(t: *const Text) []const u8 {
        return if (t.joined.items.len == 0) t.first else t.joined.items;
    }

    fn append(t: *Text, part: []const u8) Allocator.Error!void {
        if (part.len == 0) return;
        if (t.first.len == 0) {
            t.first = part;
        } else {
            if (t.joined.items.len == 0) {
                try t.joined.ensureTotalCapacity(t.a, t.first.len + part.len);
                t.joined.appendSliceAssumeCapacity(t.first);
            }
            try t.joined.appendSlice(t.a, part);
        }
    }
};

pub fn parse(a: Allocator, data: []const u8) Error!std.json.Parsed(Value) {
    // Keep numeric tokens exact so unsigned usage can reach u64 max without rounding.
    return std.json.parseFromSlice(Value, a, data, .{ .parse_numbers = false }) catch |err|
        return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidResponse;
}

fn field(value: Value, key: []const u8) Value {
    return if (value == .object) value.object.get(key) orelse .null else .null;
}

fn tag(value: Value) []const u8 {
    const kind = field(value, "type");
    return if (kind == .string) kind.string else "";
}

fn choice(value: Value) Error!?Value {
    const choices = try array(value);
    if (choices.len == 0) return null;
    if (choices[0] != .object) return error.InvalidResponse;
    return choices[0];
}

fn array(value: Value) Error![]const Value {
    return if (value == .array) value.array.items else error.InvalidResponse;
}

fn optionalString(value: Value) Error!?[]const u8 {
    return if (value == .null) null else try string(value);
}

fn string(value: Value) Error![]const u8 {
    return if (value == .string) value.string else error.InvalidResponse;
}

fn chatText(message: Value) Error!?[]const u8 {
    if (message != .object) return error.InvalidResponse;
    if (try optionalString(field(message, "refusal"))) |refusal|
        if (refusal.len != 0) return error.IncompleteResponse;
    return optionalString(field(message, "content"));
}

fn count(value: Value, key: []const u8) Error!?u64 {
    const number = field(value, key);
    if (number == .null) return null;
    if (number != .number_string or number.number_string[0] == '-') return error.InvalidResponse;
    return @as(?u64, std.fmt.parseInt(u64, number.number_string, 10) catch
        return error.InvalidResponse);
}

fn chatStop(name: []const u8) Error!void {
    if (!eql(u8, name, "stop") and !eql(u8, name, "tool_calls"))
        return error.IncompleteResponse;
}

fn responsesStop(name: []const u8) Error!void {
    if (eql(u8, name, "failed")) return error.ProviderFailed;
    if (!eql(u8, name, "completed")) return error.IncompleteResponse;
}

fn anthropicStop(name: []const u8) Error!void {
    if (!eql(u8, name, "end_turn") and !eql(u8, name, "stop_sequence") and
        !eql(u8, name, "tool_use")) return error.IncompleteResponse;
}

test "nonstream protocols decode validated text and exact independent totals" {
    const a = std.testing.allocator;
    const cases = [_]struct { Protocol, []const u8, Usage }{
        .{ .openai_chat, "{\"choices\":[{\"message\":{\"content\":\"ab\"},\"finish_reason\":\"stop\"}]," ++
            "\"usage\":{\"prompt_tokens\":18446744073709551615}}", .{ .input = std.math.maxInt(u64) } },
        .{ .openai_responses, "{\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\"},{\"type\":\"message\"," ++
            "\"content\":[{\"type\":\"output_text\",\"text\":\"a\"}," ++
            "{\"type\":\"output_text\",\"text\":\"b\"}]}],\"usage\":{\"output_tokens\":9}}", .{ .output = 9 } },
        .{ .anthropic_messages, "{\"stop_reason\":\"end_turn\",\"content\":[{\"type\":\"text\",\"text\":\"a\"}," ++
            "{\"type\":\"thinking\",\"thinking\":\"hidden\"},{\"type\":\"text\",\"text\":\"b\"}]," ++
            "\"usage\":{\"input_tokens\":3,\"cache_read_input_tokens\":5,\"output_tokens\":2}}", .{ .input = 8, .output = 2 } },
    };
    for (cases) |c| {
        const doc = try parse(a, c[1]);
        defer doc.deinit();
        var d: Decoder = .{};
        var text: Text = .{ .a = a };
        defer text.deinit();
        try d.document(c[0], doc.value, &text);
        try std.testing.expectEqualStrings("ab", text.slice());
        try std.testing.expectEqual(c[2], try d.usage(c[0]));
    }
}

test "nonstream business failure, refusal, invalid usage and incomplete status are distinct" {
    const a = std.testing.allocator;
    const cases = [_]struct { Protocol, []const u8, Error }{
        .{ .openai_chat, "{\"error\":{}}", error.ProviderFailed },
        .{ .openai_chat, "{\"usage\":{\"prompt_tokens\":\"2\"}}", error.InvalidResponse },
        .{ .openai_responses, "{\"status\":\"incomplete\"}", error.IncompleteResponse },
        .{ .anthropic_messages, "{\"stop_reason\":\"refusal\"}", error.IncompleteResponse },
        .{ .anthropic_messages, "{\"usage\":{\"input_tokens\":18446744073709551615," ++
            "\"cache_read_input_tokens\":1}}", error.InvalidResponse },
    };
    for (cases) |c| {
        const doc = try parse(a, c[1]);
        defer doc.deinit();
        var d: Decoder = .{};
        var text: Text = .{ .a = a };
        defer text.deinit();
        try std.testing.expectError(c[2], d.document(c[0], doc.value, &text));
    }
}
