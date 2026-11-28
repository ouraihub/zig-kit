//! Built-in model service presets. Import this module independently of UI and transport.

pub const Protocol = enum { openai_chat, openai_responses, anthropic_messages };
pub const config = @import("provider_config.zig");
pub const model_type = @import("model_type.zig");

test {
    _ = model_type;
}

pub const Preset = struct {
    id: []const u8,
    name: []const u8,
    base_url: []const u8,
    protocol: Protocol,
    /// Public provider console, not a credential or a request endpoint.
    key_url: []const u8,
};

/// Disabled, with no keys or models, when provisioned by the host.
pub const builtins = [_]Preset{
    .{
        .id = "preset-qiniu",
        .name = "七牛云",
        .base_url = "https://api.qnaigc.com",
        .protocol = .openai_chat,
        .key_url = "https://s.qiniu.com/BfyeU3",
    },
    .{
        .id = "preset-siliconflow",
        .name = "硅基流动",
        .base_url = "https://api.siliconflow.cn/v1",
        .protocol = .openai_chat,
        .key_url = "https://cloud.siliconflow.cn/i/ieP7r6Bx",
    },
    .{
        .id = "preset-fenno",
        .name = "Fenno",
        .base_url = "https://api.fenno.ai/v1",
        .protocol = .openai_chat,
        .key_url = "https://api.fenno.ai/s/vWbM",
    },
};
