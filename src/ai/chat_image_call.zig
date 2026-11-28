//! Bounded parser for the one application-defined image tool, not a generic dispatcher.
const std = @import("std");
const response = @import("chat_response.zig");
const Protocol = @import("zig_kit_provider_presets").Protocol;
const Value = std.json.Value;
const Error = response.Error;
const eq = std.mem.eql;
const tool_name = "generate_image";

pub const Capture = struct {
    id: Buffer(256) = .{},
    name: Buffer(64) = .{},
    arguments: Buffer(32 * 1024) = .{},
    call: ?response.ImageCall = null,
    index: ?u64 = null,
    expected: bool = false,

    pub fn event(s: *Capture, a: std.mem.Allocator, protocol: Protocol, obj: Value) Error!void {
        switch (protocol) {
            .openai_chat => {
                const choices = items(get(obj, "choices"));
                if (choices.len == 0) return;
                const first = choices[0];
                for (items(get(get(first, "delta"), "tool_calls"))) |item| {
                    if (!eq(u8, number(get(item, "index")), "0")) return error.InvalidResponse;
                    try append(&s.id, str(get(item, "id")));
                    const f = get(item, "function");
                    try append(&s.name, str(get(f, "name")));
                    try append(&s.arguments, str(get(f, "arguments")));
                }
                if (is(get(first, "finish_reason"), "tool_calls")) s.expected = true;
            },
            .openai_responses => {
                if (is(get(obj, "type"), "response.completed"))
                    try s.document(a, protocol, get(obj, "response"));
            },
            .anthropic_messages => {
                const kind = get(obj, "type");
                if (is(kind, "content_block_start")) {
                    const block = get(obj, "content_block");
                    if (!is(get(block, "type"), "tool_use")) return;
                    if (s.index != null) return error.InvalidResponse;
                    s.index = std.fmt.parseInt(u64, number(get(obj, "index")), 10) catch
                        return error.InvalidResponse;
                    try append(&s.id, str(get(block, "id")));
                    try append(&s.name, str(get(block, "name")));
                    const input = get(block, "input");
                    if (input == .object and input.object.count() != 0)
                        try s.set(a, s.id.slice(), s.name.slice(), input);
                } else if (is(kind, "content_block_delta")) {
                    const delta = get(obj, "delta");
                    if (!is(get(delta, "type"), "input_json_delta")) return;
                    const index = std.fmt.parseInt(u64, number(get(obj, "index")), 10) catch
                        return error.InvalidResponse;
                    if (s.index != index or s.call != null) return error.InvalidResponse;
                    try append(&s.arguments, str(get(delta, "partial_json")));
                } else if (is(kind, "message_delta")) {
                    if (is(get(get(obj, "delta"), "stop_reason"), "tool_use")) s.expected = true;
                }
            },
        }
    }

    pub fn document(s: *Capture, a: std.mem.Allocator, protocol: Protocol, obj: Value) Error!void {
        switch (protocol) {
            .openai_chat => {
                const choices = items(get(obj, "choices"));
                if (choices.len == 0) return;
                const first = choices[0];
                s.expected = is(get(first, "finish_reason"), "tool_calls");
                for (items(get(get(first, "message"), "tool_calls"))) |item| {
                    const f = get(item, "function");
                    try s.parse(a, str(get(item, "id")), str(get(f, "name")), str(get(f, "arguments")));
                }
            },
            .openai_responses => for (items(get(obj, "output"))) |item| {
                if (is(get(item, "type"), "function_call")) {
                    s.expected = true;
                    try s.parse(a, str(get(item, "call_id")), str(get(item, "name")), str(get(item, "arguments")));
                }
            },
            .anthropic_messages => {
                s.expected = is(get(obj, "stop_reason"), "tool_use");
                for (items(get(obj, "content"))) |item| if (is(get(item, "type"), "tool_use")) {
                    try s.set(a, str(get(item, "id")), str(get(item, "name")), get(item, "input"));
                };
            },
        }
    }

    pub fn finish(s: *Capture, a: std.mem.Allocator, enabled: bool) Error!?response.ImageCall {
        if (s.arguments.len != 0) try s.parse(a, s.id.slice(), s.name.slice(), s.arguments.slice());
        if (s.expected != (s.call != null) or (!enabled and s.call != null) or
            (s.id.len != 0 and s.call == null)) return error.InvalidResponse;
        return s.call;
    }

    fn parse(s: *Capture, a: std.mem.Allocator, id: []const u8, name: []const u8, bytes: []const u8) Error!void {
        if (bytes.len > 32 * 1024) return error.InvalidResponse;
        const parsed = try response.parse(a, bytes);
        defer parsed.deinit();
        try s.set(a, id, name, parsed.value);
    }

    fn set(s: *Capture, _: std.mem.Allocator, id: []const u8, name: []const u8, args: Value) Error!void {
        if (s.call != null or !eq(u8, name, tool_name) or args != .object) return error.InvalidResponse;
        const prompt = std.mem.trim(u8, str(get(args, "prompt")), " \r\n\t");
        const count = std.unicode.utf8CountCodepoints(prompt) catch return error.InvalidResponse;
        if (count == 0 or count > 4000) return error.InvalidResponse;
        const raw = args.object.get("size");
        if (args.object.count() != @as(usize, if (raw == null) 1 else 2)) return error.InvalidResponse;
        const size = if (raw) |value| str(value) else "1024x1024";
        if (!eq(u8, size, "1024x1024") and !eq(u8, size, "1024x1536") and !eq(u8, size, "1536x1024"))
            return error.InvalidResponse;
        s.call = try response.ImageCall.init(id, prompt, size);
    }
};

fn Buffer(comptime capacity: usize) type {
    return struct {
        bytes: [capacity]u8 = undefined,
        len: usize = 0,

        fn slice(self: *const @This()) []const u8 {
            return self.bytes[0..self.len];
        }
    };
}

fn append(dst: anytype, bytes: []const u8) Error!void {
    if (bytes.len > dst.bytes.len - dst.len) return error.InvalidResponse;
    @memcpy(dst.bytes[dst.len..][0..bytes.len], bytes);
    dst.len += bytes.len;
}
fn get(v: Value, key: []const u8) Value {
    return if (v == .object) v.object.get(key) orelse .null else .null;
}
fn items(v: Value) []const Value {
    return if (v == .array) v.array.items else &.{};
}
fn str(v: Value) []const u8 {
    return if (v == .string) v.string else "";
}
fn number(v: Value) []const u8 {
    return if (v == .number_string) v.number_string else "";
}
fn is(v: Value, text: []const u8) bool {
    return eq(u8, str(v), text);
}
