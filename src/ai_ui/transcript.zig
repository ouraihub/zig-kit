//! Group replies by question; display previews, keeping IDs for every reported action.
const panel = @import("root.zig");
const control = @import("controls.zig");
const layers = @import("layers.zig");
const picker = @import("model_picker.zig");
const details = @import("reply_details.zig");
const ui = @import("zig_kit_design").native.ui;
const space = control.space;

const max_entries = 64;
const max_question_bytes = 4096;
const max_reply_bytes = 16 * 1024;
const image_width: f32 = 240;
const image_height: f32 = 220;
const ImageLayout = struct {
    viewport: ?ui.Rect,
    width: f32,
    next: ?panel.GeneratedRef = null,
};

pub fn draw(
    s: *panel.State,
    c: *ui.Context,
    r: control.Roles,
    snap: panel.Snapshot,
    width: f32,
    blocked: bool,
) struct { id: u64, intent: ?panel.Intent, thumbnail: ?panel.GeneratedRef = null } {
    const thread = ui.scrollBox(c, .{
        .width = .fill,
        .grow = 1,
        .align_items = .center,
        .padding = .{ .top = space.md, .bottom = space.md, .left = space.xs, .right = space.md },
        .follow_end = true,
    }, if (snap.selected) |id| c.print("chat-transcript:{d}", .{id}) else "chat-transcript:new");
    defer c.end();
    if (s.reset_scroll) {
        ui.scrollToEnd(c, thread);
        s.reset_scroll = false;
    }
    const column = ui.div(c).column().wFull().maxW(control.content_width).gap(space.md);
    defer column.end();
    if (snap.entries.len == 0) {
        control.label(c, "输入消息，开始一个新对话", r.text_muted);
        return .{ .id = thread, .intent = null };
    }
    const first = snap.entries.len -| max_entries;
    if (first != 0) control.label(c, "仅显示最近的回答。", r.text_muted);
    var intent: ?panel.Intent = null;
    var images: ImageLayout = .{
        .viewport = c.rects.get(thread),
        .width = @max(1, @min(width - space.xs - space.md, control.content_width) -
            2 * space.sm - 2),
    };
    var i = first;
    while (i < snap.entries.len) {
        const start = i;
        const turn = snap.entries[i].turn;
        i += 1;
        while (i < snap.entries.len and snap.entries[i].turn == turn) i += 1;
        ui.keyInt(c, @bitCast(turn));
        const group = ui.div(c).column().wFull().gap(space.xs);
        defer group.end();
        const media_intent = question(c, r, snap.entries[start], width, blocked or !panel.idle(snap));
        intent = intent orelse media_intent;
        if (i - start > 1) {
            const expanded = s.previous_turn == turn;
            const title = c.print("之前的 {d} 次回答", .{i - start - 1});
            if (control.button(c, r, "previous", title, "", .{
                .size = .sm,
                .variant = .ghost,
                .disabled = blocked,
                .selected = expanded,
                .icon = if (expanded) "chevron.down" else "chevron.right",
            }).clicked) s.previous_turn = if (expanded) null else turn;
            if (s.previous_turn == turn) for (snap.entries[start .. i - 1]) |entry| {
                const next = answer(s, c, r, snap, entry, blocked, &images);
                intent = intent orelse next;
            };
        }
        const next = answer(s, c, r, snap, snap.entries[i - 1], blocked, &images);
        intent = intent orelse next;
    }
    return .{ .id = thread, .intent = intent, .thumbnail = images.next };
}

fn question(c: *ui.Context, r: control.Roles, entry: panel.Entry, width: f32, blocked: bool) ?panel.Intent {
    const row = ui.div(c).column().wFull().itemsEnd();
    defer row.end();
    const max_width = @max(1, @min(width - space.lg, control.content_width) * 0.85);
    const bubble = ui.div(c).column().maxW(max_width).px(space.sm).py(space.xs)
        .bg(r.control_bg).border(r.border_muted).rounded(control.radius);
    defer bubble.end();
    var reading = control.reading;
    reading.color = r.text_default;
    ui.text(c, control.short(c, entry.input, max_question_bytes), reading);
    for (entry.attachments) |file| {
        const title = c.print("附件 · {s}", .{control.short(c, file.name, 120)});
        if (!file.image) {
            control.label(c, title, r.text_muted);
        } else {
            ui.keyInt(c, @bitCast(file.id));
            if (control.button(c, r, "view-image", title, "", .{
                .size = .xs,
                .variant = .ghost,
                .disabled = blocked,
                .icon = "photo",
            }).clicked) return .{ .preview_media = .{ .turn = .{ .turn = entry.turn, .id = file.id } } };
        }
    }
    return null;
}

fn answer(
    s: *panel.State,
    c: *ui.Context,
    r: control.Roles,
    snap: panel.Snapshot,
    entry: panel.Entry,
    blocked: bool,
    images: *ImageLayout,
) ?panel.Intent {
    ui.keyInt(c, @bitCast(entry.id));
    const reply = ui.div(c).column().wFull().gap(space.xs).p(space.sm)
        .rounded(control.radius).bg(r.elevated_bg)
        .border(if (entry.chosen) r.border_strong else r.border_muted);
    defer reply.end();
    const model = if (picker.find(snap.models, entry.model)) |m| m.label else entry.model;
    const health: ui.Color = switch (entry.status) {
        .running => r.accent,
        .failed, .timeout => r.danger,
        .completed => if (entry.chosen) r.success else r.text_muted,
        .cancelled, .interrupted => r.text_muted,
    };
    const phase = if (entry.status == .running) entry.progress else null;
    control.line(c, c.print("{s} · {s}{s}", .{
        if (model.len == 0) "助手" else control.short(c, model, 128),
        phase orelse status(entry.status),
        if (entry.chosen and entry.status == .completed) " · 已选上下文" else "",
    }), health, 12);
    details.tools(s, c, r, entry, blocked);
    if (entry.sources.len != 0) {
        const expanded = s.sources_open == entry.id;
        if (control.button(c, r, "sources", "搜索来源", "", .{
            .variant = .ghost,
            .size = .xs,
            .selected = expanded,
            .disabled = blocked,
            .icon = if (expanded) "chevron.down" else "chevron.right",
        }).clicked) s.sources_open = if (expanded) null else entry.id;
        if (s.sources_open == entry.id) for (entry.sources) |source| {
            const label = if (source.title.len != 0) source.title else source.url;
            if (control.button(c, r, source.url, control.short(c, label, 120), "", .{
                .variant = .link,
                .size = .xs,
                .disabled = blocked,
            }).clicked) return .{ .open_source = source.url };
        };
    }
    if (generated(c, r, snap, entry, blocked, images)) |intent| return intent;
    if (entry.output.len != 0) {
        var reading = control.reading;
        // Prose can contain emoji the default Windows font search misses.
        if (@import("builtin").os.tag == .windows) reading.family = "system-ui, Segoe UI Emoji";
        reading.color = r.text_default;
        // NanoUI Markdown has no link, image or raw HTML execution path.
        const text = control.preview(entry.output, max_reply_bytes);
        ui.markdown.view(c, text, reading, .{ .code_background = r.control_hover });
        if (text.len < entry.output.len)
            control.label(c, "仅显示回答开头，复制原文可获取全部内容。", r.text_muted);
    }
    details.usage(s, c, r, entry, blocked);
    const actions = ui.div(c).row().wFull().gap(space.xxs);
    defer actions.end();
    if (entry.output.len != 0) {
        const copy = control.icon(c, r, "copy", "doc.on.doc", "复制原文", blocked);
        if (copy.clicked) return .{ .copy_answer = entry.id };
    }
    if (entry.status != .running) {
        const locked = blocked or !panel.idle(snap);
        const latest = snap.entries.len != 0 and snap.entries[snap.entries.len - 1].turn == entry.turn;
        const retryable = latest and picker.valid(snap.models, .{
            .model = entry.model,
            .effort = entry.effort,
        });
        if (control.icon(c, r, "retry", "arrow.clockwise", "重试 / 重新生成", locked or
            !retryable).clicked) return .{ .retry = entry.id };
        if (entry.status == .completed) {
            const use = control.button(c, r, "use", "", if (entry.chosen)
                "已选上下文"
            else
                "选择上下文", .{
                .size = .sm,
                .variant = .ghost,
                .icon = "checkmark",
                .selected = entry.chosen,
                .disabled = locked or entry.chosen,
            });
            if (use.clicked) return .{ .use_answer = entry.id };
        }
        const more = control.icon(c, r, "more", "ellipsis.circle", "更多操作", locked);
        if (more.clicked) layers.open(s, c, .{ .more = entry.id }, more);
    }
    return null;
}

fn generated(
    c: *ui.Context,
    r: control.Roles,
    snap: panel.Snapshot,
    entry: panel.Entry,
    blocked: bool,
    layout: *ImageLayout,
) ?panel.Intent {
    if (entry.generated.len == 0) return null;
    const columns: usize = if (layout.width >= 2 * image_width + space.xs) 2 else 1;
    const width = @min(image_width, layout.width);
    var intent: ?panel.Intent = null;
    var offset: usize = 0;
    while (offset < entry.generated.len) : (offset += columns) {
        const row = ui.div(c).row().wFull().gap(space.xs);
        defer row.end();
        for (entry.generated[offset..@min(entry.generated.len, offset + columns)]) |id| {
            ui.keyInt(c, @bitCast(id));
            const box = ui.div(c).column().size(width, image_height).center()
                .rounded(control.radius).clip();
            defer box.end();
            const ref: panel.GeneratedRef = .{ .attempt = entry.id, .id = id };
            for (snap.thumbnails) |image| {
                if (image.id != id) continue;
                if (image.pixels) |pixels| {
                    const w: f32 = @floatFromInt(pixels.width);
                    const h: f32 = @floatFromInt(pixels.height);
                    if (w == 0 or h == 0) break;
                    const fit = @min(1, @min(width / w, image_height / h));
                    _ = ui.image(c, .{
                        .key = c.print("generated:{d}", .{id}),
                        .source = .{ .pixels = pixels },
                        .box = .{ .w = w * fit, .h = h * fit },
                    });
                    const enabled = !blocked and panel.idle(snap);
                    if (enabled) {
                        const hit = c.interact(box.index, .{ .focusable = true });
                        if (hit.hovered) c.cursor = .hand;
                        if (hit.focused) {
                            c.node(box.index).style.border = r.accent;
                            c.node(box.index).style.border_width = 2;
                        }
                        if (hit.clicked) intent = .{ .preview_media = .{ .generated = ref } };
                    }
                    ui.access.describe(c, box.index, .{
                        .label = "生成图片，点击打开",
                        .enabled = enabled,
                    });
                    _ = box.tooltip("打开生成图片", .{});
                } else control.label(c, "无法预览生成图片", r.danger);
                break;
            } else {
                if (layout.next == null and !blocked and !snap.picking and !snap.thumbnail_loading) {
                    if (layout.viewport) |area| if (c.rects.get(c.node(box.index).id)) |bounds| {
                        if (area.intersect(bounds).h > 0) layout.next = ref;
                    };
                }
                control.label(c, "正在加载图片…", r.text_muted);
            }
        }
    }
    return intent;
}

fn status(value: panel.Status) []const u8 {
    return switch (value) {
        .running => "生成中…",
        .completed => "已完成",
        .failed => "失败",
        .timeout => "超时",
        .cancelled => "已取消",
        .interrupted => "已中断",
    };
}
