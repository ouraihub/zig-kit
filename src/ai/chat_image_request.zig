//! The fixed image tool declaration and provider-specific continuation items.
const std = @import("std");
const wire = @import("chat_wire.zig");
const name = "generate_image";
const description = "仅当用户要求图片、绘画、插图或照片时生成一张图片；描述完整画面、构图与氛围，每次回复最多调用两次。失败时如实报告，不要重试同一失败请求。";
const parameters = .{
    .type = "object",
    .properties = .{
        .prompt = .{ .type = "string", .minLength = 1, .maxLength = 4000 },
        .size = .{ .type = "string", .@"enum" = .{ "1024x1024", "1024x1536", "1536x1024" } },
    },
    .required = .{"prompt"},
    .additionalProperties = false,
};

pub const Tools = struct {
    options: wire.Options,

    pub fn jsonStringify(t: Tools, jw: *std.json.Stringify) !void {
        try jw.beginArray();
        if (t.options.web_search) switch (t.options.protocol) {
            .openai_chat => {},
            .openai_responses => try jw.write(.{ .type = "web_search" }),
            .anthropic_messages => try jw.write(.{
                .type = "web_search_20250305",
                .name = "web_search",
                .max_uses = 5,
            }),
        };
        if (t.options.generation) switch (t.options.protocol) {
            .openai_chat => try jw.write(.{ .type = "function", .function = .{
                .name = name,
                .description = description,
                .parameters = parameters,
            } }),
            .openai_responses => try jw.write(.{
                .type = "function",
                .name = name,
                .description = description,
                .parameters = parameters,
                .strict = false,
            }),
            .anthropic_messages => try jw.write(.{
                .name = name,
                .description = description,
                .input_schema = parameters,
            }),
        };
        try jw.endArray();
    }
};

const Args = struct {
    prompt: []const u8,
    size: []const u8,
};

const EncodedArgs = struct {
    value: Args,
    pub fn jsonStringify(self: EncodedArgs, jw: *std.json.Stringify) !void {
        var buf = std.Io.Writer.fixed(&scratch);
        try std.json.Stringify.value(self.value, .{}, &buf);
        try jw.write(buf.buffered());
    }
    threadlocal var scratch: [100_000]u8 = undefined;
};

pub fn exchange(jw: *std.json.Stringify, protocol: wire.Protocol, item: *const wire.ImageExchange) !void {
    const id = item.call.id();
    const args: Args = .{ .prompt = item.call.prompt(), .size = item.call.size() };
    const result: []const u8 = if (item.succeeded) "Image generated and saved." else "Image generation failed; do not retry this call.";
    switch (protocol) {
        .openai_chat => {
            try jw.write(.{ .role = "assistant", .tool_calls = .{.{ .id = id, .type = "function", .function = .{
                .name = name,
                .arguments = EncodedArgs{ .value = args },
            } }} });
            try jw.write(.{ .role = "tool", .tool_call_id = id, .content = result });
        },
        .openai_responses => {
            try jw.write(.{ .type = "function_call", .call_id = id, .name = name, .arguments = EncodedArgs{ .value = args } });
            try jw.write(.{ .type = "function_call_output", .call_id = id, .output = result });
        },
        .anthropic_messages => {
            try jw.write(.{ .role = "assistant", .content = .{.{ .type = "tool_use", .id = id, .name = name, .input = args }} });
            try jw.write(.{ .role = "user", .content = .{.{ .type = "tool_result", .tool_use_id = id, .content = result, .is_error = !item.succeeded }} });
        },
    }
}
