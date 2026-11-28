//! Reply-local tool activity and reported usage, rendered only when expanded.
const panel = @import("root.zig");
const control = @import("controls.zig");
const ui = @import("zig_kit_design").native.ui;

pub fn tools(s: *panel.State, c: *ui.Context, r: control.Roles, entry: panel.Entry, blocked: bool) void {
    for (entry.rounds, 0..) |round, index| {
        const image = round.image orelse continue;
        const title = if (image.outcome) |outcome| switch (outcome) {
            .saved => "图片生成完成",
            .request_failed => "图片生成请求失败",
            .invalid_image => "图片校验失败",
            .save_failed => "图片保存失败",
            .cancelled => "图片生成已取消",
            .timeout => "图片生成超时",
        } else "图片生成进行中…";
        const open = if (s.image_details_open) |key| key.attempt == entry.id and key.round == index else false;
        if (disclosure(c, r, c.print("image-tool:{d}", .{index}), title, open, blocked)) {
            s.image_details_open = if (open) null else .{ .attempt = entry.id, .round = index };
        }
        if (s.image_details_open) |key| if (key.attempt == entry.id and key.round == index) {
            control.label(c, c.print("工具：generate_image · 尺寸：{s}", .{image.size}), r.text_muted);
            control.label(c, c.print("调用 ID：{s}", .{image.id}), r.text_muted);
            control.label(c, c.print("提示词：{s}", .{control.short(c, image.prompt, 1024)}), r.text_muted);
        };
    }
}

pub fn usage(s: *panel.State, c: *ui.Context, r: control.Roles, entry: panel.Entry, blocked: bool) void {
    if (entry.rounds.len == 0 and entry.status == .running) return;
    const open = s.usage_open == entry.id;
    if (disclosure(c, r, "usage", "用量详情", open, blocked)) s.usage_open = if (open) null else entry.id;
    if (s.usage_open != entry.id) return;
    if (entry.rounds.len == 0) {
        control.label(c, "没有分轮用量记录。", r.text_muted);
        return;
    }
    for (entry.rounds, 1..) |round, index| {
        control.label(c, c.print("第 {d} 轮 · {s} · 输入 {s} · 输出 {s} token", .{
            index,
            if (round.image == null) "聊天" else "生图",
            count(c, round.usage.input),
            count(c, round.usage.output),
        }), r.text_muted);
    }
}

fn count(c: *ui.Context, value: ?u64) []const u8 {
    return if (value) |n| c.print("{d}", .{n}) else "未知";
}

fn disclosure(c: *ui.Context, r: control.Roles, key: []const u8, title: []const u8, open: bool, blocked: bool) bool {
    return control.button(c, r, key, title, "", .{
        .variant = .ghost,
        .size = .xs,
        .selected = open,
        .disabled = blocked,
        .icon = if (open) "chevron.down" else "chevron.right",
    }).clicked;
}
