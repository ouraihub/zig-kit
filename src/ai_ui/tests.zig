const std = @import("std");
const design = @import("zig_kit_design");
const ui = design.native.ui;
const panel = @import("root.zig");
const testing = std.testing;
const roles = design.theme.Preset.light.roles();
const models = [_]panel.Model{
    .{ .key = "route/one", .label = "Alpha", .detail = "Primary", .provider_id = "a", .provider_name = "Provider A", .efforts = &.{ "none", "low", "medium", "high" } },
    .{ .key = "route/two", .label = "Beta", .detail = "Secondary", .provider_id = "b", .provider_name = "Provider B" },
};

const Fixture = struct {
    state: panel.State = .{},
    snap: panel.Snapshot = .{ .models = &models, .choice = .{ .model = models[0].key } },
    intent: ?panel.Intent = null,
    sends: usize = 0,
    draft_changes: usize = 0,

    fn view(f: *Fixture, c: *ui.Context) void {
        if (f.state.draw(c, roles, f.snap, c.size.w)) |intent| {
            f.intent = intent;
            if (intent == .send) f.sends += 1;
            if (intent == .draft_changed) f.draft_changes += 1;
        }
    }
};

test "composer leaves draft ownership with the host and gates submit, cancel and save" {
    var f: Fixture = .{};
    defer f.state.deinit();
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, ui.View.init(&f, Fixture.view), .{ .width = 320, .height = 560 });
    defer t.deinit();
    try t.clickText("输入消息…");
    t.typeText("Question");
    t.key(.enter);
    try testing.expectEqualStrings("Question\n", f.state.draft.text());
    try testing.expectEqual(@as(usize, 0), f.sends);
    try testing.expectEqual(@as(usize, 2), f.draft_changes);
    const ctrl_enter: ui.Shortcut = .{ .key = ui.Shortcut.enter, .ctrl = true };
    t.textOps(&.{.{ .set_marked = .{ .text = "测", .sel_start = 0, .sel_len = 0 } }});
    _ = t.shortcut(ctrl_enter);
    try testing.expectEqual(@as(usize, 0), f.sends);
    try testing.expectEqual(@as(usize, 2), f.draft_changes);
    t.textOps(&.{.{ .insert = "测试" }});
    try testing.expect(t.shortcut(ctrl_enter));
    try testing.expectEqual(@as(usize, 1), f.sends);
    try testing.expectEqualStrings("Question\n测试", f.state.draft.text());
    f.snap.busy = true;
    t.frame();
    try clickSemantic(&t, "停止");
    try testing.expect(f.intent.? == .stop);
    f.snap.cancelling = true;
    f.intent = null;
    t.frame();
    try clickSemantic(&t, "正在停止…");
    try testing.expect(f.intent == null);
    f.snap.busy = false;
    f.snap.cancelling = false;
    f.snap.save_failed = true;
    t.frame();
    try clickSemantic(&t, "重试保存");
    try testing.expect(f.intent.? == .retry_save);
}

test "picker selects in place and keeps defaults explicit" {
    var f: Fixture = .{};
    defer f.state.deinit();
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, ui.View.init(&f, Fixture.view), .{ .width = 320, .height = 480 });
    defer t.deinit();
    try clickSemantic(&t, "选择模型");
    t.settle(0.3);
    try testing.expect(!f.intent.?.refresh_models);
    try clickSemantic(&t, "Provider A");
    t.settle(0.3);
    try testing.expectError(error.MissingControl, semanticRect(&t, "Alpha"));
    try clickSemantic(&t, "Provider A");
    t.settle(0.3);
    try clickSemantic(&t, "Alpha");
    try testing.expectEqualStrings(models[0].key, f.intent.?.choose.model);
    try testing.expect(f.state.layer == .model);
    f.state.model_picker.query.focus();
    t.frame();
    t.typeText("alpha high");
    t.key(.enter);
    f.snap.choice = f.intent.?.choose;
    try testing.expectEqualStrings("high", f.snap.choice.?.effort.?);
    f.snap.selected = 1;
    t.settle(0.3);
    try testing.expect(f.state.layer == .model and f.snap.default_choice == null);
    try testing.expect(!t.hasText("Beta"));
    try clickSemantic(&t, "设为默认");
    f.snap.default_choice = f.intent.?.set_default;
    t.frame();
    try clickSemantic(&t, "重置为 off");
    f.snap.choice = f.intent.?.choose;
    try testing.expectEqualStrings("none", f.snap.choice.?.effort.?);
    try testing.expectEqualStrings("high", f.snap.default_choice.?.effort.?);
    t.settle(0.3);
    const rail = try semanticRect(&t, "推理强度");
    t.drag(rail.x + 34, rail.y + rail.h / 2, rail.x + rail.w - 34, rail.y + rail.h / 2);
    try testing.expectEqualStrings("high", f.intent.?.choose.effort.?);
    f.snap.choice = f.intent.?.choose;
    t.frame();
    t.key(.home);
    try testing.expectEqualStrings("none", f.intent.?.choose.effort.?);
    try clickSemantic(&t, "刷新");
    try testing.expect(f.intent.?.refresh_models);
    t.key(.escape);
    try testing.expect(f.state.layer == .none);
}

fn semanticRect(t: *ui.Tester, name: []const u8) !ui.Rect {
    for (t.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, name)) continue;
        return t.ctx.node(item.node_index).rect;
    }
    return error.MissingControl;
}

fn clickSemantic(t: *ui.Tester, name: []const u8) !void {
    const rect = try semanticRect(t, name);
    t.click(rect.x + rect.w / 2, rect.y + rect.h / 2);
}

test "candidate copy reports the raw answer ID without using the clipboard" {
    var f: Fixture = .{};
    defer f.state.deinit();
    f.snap.selected = 10;
    f.snap.entries = &.{
        .{ .id = 80, .turn = 99, .input = "Question", .output = "First **answer**", .model = "Alpha", .status = .failed },
        .{ .id = 81, .turn = 99, .input = "Question", .output = "Latest **answer**", .model = "Alpha", .status = .completed, .chosen = true },
    };
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, ui.View.init(&f, Fixture.view), .{ .width = 414, .height = 560 });
    defer t.deinit();
    try testing.expect(!t.containsText("First answer"));
    try testing.expect(t.containsText("Latest answer"));
    const copy = try semanticRect(&t, "复制原文");
    t.click(copy.x + copy.w / 2, copy.y + copy.h / 2);
    try testing.expectEqual(@as(i64, 81), f.intent.?.copy_answer);
    try testing.expect(t.clipboard.items.len == 0);
    try t.clickText("之前的 1 次回答");
    try testing.expect(t.containsText("First answer"));
}

test "streaming respects scroll position and keeps the composer inside the panel" {
    var f: Fixture = .{};
    defer f.state.deinit();
    var entries: [20]panel.Entry = undefined;
    for (&entries, 0..) |*entry, i| entry.* = .{
        .id = @intCast(i + 1),
        .turn = @intCast(i + 1),
        .input = "A question",
        .output = "An answer",
        .model = "Alpha",
        .status = .completed,
    };
    f.snap.selected = 10;
    f.snap.entries = &entries;
    f.state.draft.set("A draft");
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, ui.View.init(&f, Fixture.view), .{ .width = 320, .height = 560 });
    defer t.deinit();
    t.settle(0.5);
    t.scroll(140, 160, 160);
    t.settle(0.5);
    _ = try semanticRect(&t, "回到底部");
    entries[entries.len - 1].output = "More output\n\nSecond paragraph\n\nThird paragraph";
    t.frame();
    try clickSemantic(&t, "回到底部");
    t.settle(0.5);
    try testing.expectError(error.MissingControl, semanticRect(&t, "回到底部"));
    entries[entries.len - 1].output = "Another line\n\nTwo\n\nThree\n\nFour\n\nFive";
    t.settle(0.5);
    try testing.expectError(error.MissingControl, semanticRect(&t, "回到底部"));
    for ([_]f32{ 320, 375, 414, 768 }) |width| {
        t.resize(width, 560);
        const send = try semanticRect(&t, "发送");
        try testing.expect(send.x >= 0 and send.x + send.w <= width);
        try testing.expect(send.y >= 0 and send.y + send.h <= 560);
    }
}

test "composer keeps submit flush right and usage and expansion are functional" {
    var f: Fixture = .{};
    defer f.state.deinit();
    f.snap.conversation_tokens = 7;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, ui.View.init(&f, Fixture.view), .{ .width = 928, .height = 560 });
    defer t.deinit();
    for ([_]f32{ 320, 375, 414, 768, 928 }) |width| {
        t.resize(width, 560);
        t.settle(0.3);
        const send = try semanticRect(&t, "发送");
        const model = try semanticRect(&t, "选择模型");
        const usage = try semanticRect(&t, "上下文用量");
        const expected_edge = width / 2 + @min(width - 24, 760) / 2 - 8;
        try testing.expectApproxEqAbs(expected_edge, send.x + send.w, 2);
        try testing.expectApproxEqAbs(send.w, send.h, 0.1);
        try testing.expect(model.x + model.w <= usage.x and usage.x + usage.w <= send.x);
    }
    try clickSemantic(&t, "上下文用量");
    t.settle(0.5);
    try testing.expect(t.containsText("当前对话请求累计：7 tokens"));
    try clickSemantic(&t, "关闭用量详情");
    t.settle(0.5);
    const before = try semanticRect(&t, "输入消息");
    try clickSemantic(&t, "添加附件与输入工具");
    t.settle(0.5);
    try clickSemantic(&t, "展开输入");
    t.settle(0.5);
    const after = try semanticRect(&t, "输入消息");
    try testing.expect(after.h > before.h and after.y < before.y);
}

test "drawing can be configured from the empty picker and switched off at the composer" {
    var f: Fixture = .{};
    defer f.state.deinit();
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, ui.View.init(&f, Fixture.view), .{ .width = 375, .height = 560 });
    defer t.deinit();
    try clickSemantic(&t, "添加附件与输入工具");
    t.settle(0.3);
    try clickSemantic(&t, "生成图片");
    t.settle(0.3);
    try clickSemantic(&t, "模型设置");
    try testing.expect(f.intent.? == .open_settings);

    f.snap.image_models = &.{.{ .key = "image", .label = "画图模型", .detail = "图片线路" }};
    t.settle(0.3);
    try clickSemantic(&t, "添加附件与输入工具");
    t.settle(0.3);
    try clickSemantic(&t, "生成图片");
    t.settle(0.3);
    try clickSemantic(&t, "画图模型");
    try testing.expectEqualStrings("image", f.intent.?.set_image.?);
    f.snap.image_model = f.intent.?.set_image;
    t.settle(0.3);
    try testing.expect(t.containsText("生图"));
    try clickSemantic(&t, "关闭生成图片");
    try testing.expectEqual(@as(?[]const u8, null), f.intent.?.set_image);
}

test "visible generated image loads inline and opens its registered preview" {
    var f: Fixture = .{};
    defer f.state.deinit();
    f.snap.selected = 1;
    var entries = [_]panel.Entry{.{
        .id = 2,
        .turn = 3,
        .input = "Draw",
        .output = "已生成图片 🎨",
        .model = "Alpha",
        .status = .running,
        .progress = "图片生成中…",
    }};
    f.snap.entries = &entries;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, ui.View.init(&f, Fixture.view), .{ .width = 320, .height = 560 });
    defer t.deinit();
    try testing.expect(t.containsText("图片生成中…"));
    entries[0].status = .completed;
    entries[0].generated = &.{4};
    t.settle(0.3);
    try testing.expectEqual(panel.GeneratedRef{ .attempt = 2, .id = 4 }, f.intent.?.load_thumbnail);

    const source: ui.ImageSource.Pixels = .{
        .width = 2,
        .height = 1,
        .bgra = &.{ 0, 0, 255, 255, 0, 0, 255, 255 },
    };
    f.snap.thumbnails = &.{.{ .id = 4, .pixels = source }};
    f.intent = null;
    t.settle(0.3);
    try testing.expect(t.containsText("已生成图片 🎨"));
    if (@import("builtin").os.tag == .windows) {
        for (t.ctx.nodes.items) |node| {
            if (node.content != .text or !std.mem.eql(u8, node.content.text.str, entries[0].output))
                continue;
            const shaped = t.text.layout("🎨", node.content.text.style);
            try testing.expect(shaped.glyphs.len == 1 and shaped.glyphs[0].glyph != 0);
            break;
        } else return error.MissingCaption;
    }
    for (t.ctx.nodes.items) |node| {
        if (node.content != .image) continue;
        const src = node.content.image.source;
        if (src != .pixels or src.pixels.bgra.ptr != source.bgra.ptr) continue;
        try testing.expectEqual(@as(f32, 2), node.rect.w);
        try testing.expectEqual(@as(f32, 1), node.rect.h);
        break;
    } else return error.MissingGeneratedImage;
    const image = try semanticRect(&t, "生成图片，点击打开");
    const send = try semanticRect(&t, "发送");
    try testing.expect(image.x >= 0 and image.x + image.w <= 320 and image.y + image.h <= send.y);
    try clickSemantic(&t, "生成图片，点击打开");
    const opened = f.intent.?.preview_media.generated;
    try testing.expectEqual(panel.GeneratedRef{ .attempt = 2, .id = 4 }, opened);
    f.snap.preview = .{ .pixels = source };
    t.settle(0.3);
    try clickSemantic(&t, "关闭图片预览");
    try testing.expect(f.intent.? == .close_preview);
}

test "reply details disclose tool activity and per-round usage independently" {
    var f: Fixture = .{};
    defer f.state.deinit();
    f.snap.selected = 1;
    var rounds = [_]panel.Activity.Round{
        .{ .usage = .{ .input = 7, .output = 0 } },
        .{ .image = .{ .id = "call_1", .prompt = "红点", .size = "1024x1536" } },
        .{ .usage = .{ .input = 19, .output = 6 } },
    };
    f.snap.entries = &.{.{
        .id = 2,
        .turn = 3,
        .input = "画一个红点",
        .output = "这是结果。",
        .model = "Alpha",
        .status = .completed,
        .rounds = &rounds,
    }};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, ui.View.init(&f, Fixture.view), .{ .width = 320, .height = 640 });
    defer t.deinit();
    try testing.expect(!t.containsText("调用 ID：call_1"));
    try testing.expect(!t.containsText("第 1 轮"));
    try clickSemantic(&t, "图片生成进行中…");
    t.settle(0.3);
    try testing.expect(t.containsText("调用 ID：call_1"));
    try testing.expect(t.containsText("提示词：红点"));
    rounds[1].image.?.outcome = .saved;
    t.settle(0.3);
    _ = try semanticRect(&t, "图片生成完成");
    try clickSemantic(&t, "用量详情");
    t.settle(0.3);
    try testing.expect(t.containsText("第 1 轮 · 聊天 · 输入 7 · 输出 0 token"));
    try testing.expect(t.containsText("第 2 轮 · 生图 · 输入 未知 · 输出 未知 token"));
    try testing.expect(t.containsText("第 3 轮 · 聊天 · 输入 19 · 输出 6 token"));
    try clickSemantic(&t, "图片生成完成");
    t.settle(0.3);
    try testing.expect(!t.containsText("提示词：红点"));
    try testing.expect(t.containsText("第 3 轮"));
}

test "toolbar switches and drag change only the pinned order" {
    var f: Fixture = .{};
    defer f.state.deinit();
    f.snap.can_attach = true;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, ui.View.init(&f, Fixture.view), .{ .width = 375, .height = 560 });
    defer t.deinit();
    try clickSemantic(&t, "添加附件与输入工具");
    t.settle(0.3);
    try clickSemantic(&t, "自定义工具栏");
    t.settle(0.3);
    try clickSemantic(&t, "上传附件");
    f.snap.toolbar = f.intent.?.set_toolbar;
    f.intent = null;
    t.settle(0.3);

    const first = try semanticRect(&t, "调整新对话顺序");
    const last = try semanticRect(&t, "调整上传附件顺序");
    t.drag(first.x + first.w / 2, first.y + first.h / 2, last.x + last.w / 2, last.y + last.h / 2);
    f.snap.toolbar = f.intent.?.set_toolbar;
    const Tool = @import("tools.zig").Tool;
    try testing.expectEqualSlices(Tool, &.{ .web, .attachment, .new }, f.snap.toolbar.slice());
    t.settle(0.3);
    try clickSemantic(&t, "恢复默认");
    const reset = f.intent.?.set_toolbar;
    try testing.expectEqualSlices(Tool, &.{ .new, .web }, reset.slice());
}
