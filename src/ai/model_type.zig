//! Model purposes shared by catalogs and pickers. Inference only names a starting type
//! for discovered IDs; a saved type always wins.
const std = @import("std");

/// Tag names are the saved `model_type` values; keep the order stable.
pub const Purpose = enum { chat, image, video, tts, stt, embedding, rerank, unknown };

pub const all = std.enums.values(Purpose);

pub fn label(p: Purpose) []const u8 {
    return switch (p) {
        .chat => "聊天",
        .image => "图片",
        .video => "视频",
        .tts => "语音合成",
        .stt => "语音识别",
        .embedding => "向量",
        .rerank => "重排",
        .unknown => "未知",
    };
}

/// Same word list and order as LumaKit `ModelType::infer`.
pub fn infer(id: []const u8) Purpose {
    const rules = [_]struct { words: []const []const u8, purpose: Purpose }{
        .{ .words = &.{"embed"}, .purpose = .embedding },
        .{ .words = &.{"rerank"}, .purpose = .rerank },
        .{ .words = &.{ "tts", "speech" }, .purpose = .tts },
        .{ .words = &.{ "whisper", "stt", "transcri" }, .purpose = .stt },
        .{ .words = &.{ "dall-e", "image", "flux", "imagen" }, .purpose = .image },
        .{ .words = &.{ "video", "sora", "veo" }, .purpose = .video },
    };
    for (rules) |rule| {
        for (rule.words) |word| if (containsIgnoreCase(id, word)) return rule.purpose;
    }
    return .chat;
}

/// The ID up to its first `-`, `/` or `:`; empty when the ID starts with one.
pub fn prefix(id: []const u8) []const u8 {
    return id[0 .. std.mem.indexOfAny(u8, id, "-/:") orelse id.len];
}

/// Picker group: `prefix`, or "其他" when it is empty (LumaDesk `sync_view`).
pub fn group(id: []const u8) []const u8 {
    const p = prefix(id);
    return if (p.len == 0) "其他" else p;
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len > haystack.len) return false;
    for (0..haystack.len - needle.len + 1) |i| {
        if (std.ascii.eqlIgnoreCase(haystack[i..][0..needle.len], needle)) return true;
    }
    return false;
}

test "infer classifies catalog IDs by name" {
    const cases = [_]struct { []const u8, Purpose }{
        .{ "gpt-5.6-luna", .chat },
        .{ "codex-auto-review", .chat },
        .{ "Qwen/Qwen3-VL-235B", .chat },
        .{ "gpt-image-2", .image },
        .{ "gpt-image-2.5-flare", .image },
        .{ "dall-e-3", .image },
        .{ "black-forest-labs/FLUX.1-dev", .image },
        .{ "text-embedding-3-large", .embedding },
        .{ "BAAI/bge-m3", .chat },
        .{ "BAAI/bge-reranker-v2-m3", .rerank },
        .{ "whisper-1", .stt },
        .{ "gpt-4o-transcribe", .stt },
        .{ "gpt-4o-mini-tts", .tts },
        .{ "sora-2", .video },
    };
    for (cases) |case| try std.testing.expectEqual(case[1], infer(case[0]));
}

test "group uses the first ID segment" {
    try std.testing.expectEqualStrings("gpt", group("gpt-6-luna"));
    try std.testing.expectEqualStrings("Qwen", group("Qwen/Qwen3-VL"));
    try std.testing.expectEqualStrings("composer", group("composer"));
    try std.testing.expectEqualStrings("其他", group("-odd"));
}
