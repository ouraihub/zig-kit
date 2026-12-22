//! Toolbar color chooser bound to the current document selection.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Editor = @import("state.zig").Editor;
const Palette = @import("zig_kit_design").yoru.Palette;
const document = @import("document.zig");
const Range = @import("position.zig").Range;
const color = @import("inline_color.zig");
const Channel = @import("zig_kit_note").markdown.inline_markup.Channel;
const toolbar = @import("toolbar.zig");
const icons = @import("icons.zig");

pub const Origin = enum { toolbar, selection };

pub const State = struct {
    origin: Origin = .toolbar,
    anchor: ui.Rect = .{},
    panel: ui.Rect = .{},
    target: ?struct { range: Range, tab: u64, revision: u64 } = null,
    open: bool = false,
};

const swatches = [_]struct { name: []const u8, ink: u24, fill: u24 }{
    .{ .name = "红色", .ink = 0xb42318, .fill = 0xfbcaca },
    .{ .name = "橙色", .ink = 0xa4470d, .fill = 0xfbd6aa },
    .{ .name = "黄色", .ink = 0x806000, .fill = 0xf7eb9b },
    .{ .name = "绿色", .ink = 0x237337, .fill = 0xd5ebac },
    .{ .name = "青色", .ink = 0x087768, .fill = 0xb8e5dc },
    .{ .name = "蓝色", .ink = 0x215ca4, .fill = 0xc8def8 },
    .{ .name = "紫色", .ink = 0x6944a0, .fill = 0xe3d3f4 },
    .{ .name = "粉色", .ink = 0xa43666, .fill = 0xf5cade },
};

pub fn button(a: *Editor, c: *ui.Context, p: *const Palette, origin: Origin, width: f32) void {
    const s = &a.color_menu;
    const enabled = a.mode == .preview;
    const label = if (origin == .selection) "选区文字与高亮颜色" else "文字与高亮颜色";
    ui.key(c, "inline-colors");
    const box = ui.div(c).size(width, 32).center().rounded(6).control().tooltip("文字与高亮颜色", .{});
    defer box.end();
    const focus = c.focus;
    const hit = c.interact(box.index, .{ .focusable = enabled });
    if (hit.pressed) c.focus = focus;
    ui.access.describe(c, box.index, .{ .role = .button, .label = label, .enabled = enabled });
    if (enabled and ((s.open and s.origin == origin) or hit.hovered)) _ = box.bg(p.chrome_hover);
    const ink = if (!enabled) p.ink_faint else if (origin == .selection) p.ink else p.ink_soft;
    icons.draw(c, "ink-palette", ink, if (origin == .selection) 18 else 20);
    if (enabled and hit.clicked and !a.inputComposing(c)) {
        s.open = !s.open or s.origin != origin;
        s.origin = origin;
        s.anchor = hit.rect orelse .{};
        s.target = if (toolbar.selectedRange(a)) |range|
            .{ .range = range, .tab = a.key(), .revision = a.target().revision }
        else
            null;
        a.paragraph_menu.open = false;
        c.changed = true;
    }
}

pub fn draw(a: *Editor, c: *ui.Context, p: *const Palette) void {
    const s = &a.color_menu;
    if (!s.open) return;
    if (!a.editing or (s.origin == .toolbar and !a.toolbar) or a.mode != .preview or
        a.inputBlocked() or a.paragraph_menu.open or
        a.formula_dialog.open or a.link_dialog.open)
    {
        s.open = false;
        return;
    }
    if ((c.input.key == .escape and !a.inputComposing(c)) or
        (c.input.pressed and !s.panel.contains(c.input.mouse) and !s.anchor.contains(c.input.mouse)))
    {
        if (c.input.key == .escape) c.input.key = null;
        s.open = false;
        c.changed = true;
        return;
    }
    const target = if (s.target) |saved| blk: {
        if (saved.tab != a.key() or saved.revision != a.target().revision or
            !std.meta.eql(@as(?Range, saved.range), toolbar.selectedRange(a)))
        {
            s.open = false;
            return;
        }
        break :blk saved.range;
    } else null;
    const width: f32 = 280;
    const padding: f32 = 11;
    const section_gap: f32 = 10;
    const label_height: f32 = 22;
    const row_gap: f32 = 4;
    const swatch_size: f32 = 27;
    const hint_height: f32 = 16;
    const height = 2 * padding + 2 * (label_height + row_gap + swatch_size) + section_gap +
        (if (target == null) section_gap + hint_height else 0);
    const x = std.math.clamp(s.anchor.x, 6, @max(6, c.size.w - width - 6));
    const y = std.math.clamp(s.anchor.y + s.anchor.h + 4, 6, @max(6, c.size.h - height - 6));
    s.panel = .{ .x = x, .y = y, .w = width, .h = height };
    ui.key(c, "inline-color-popup");
    const panel = ui.div(c).fixed().offset(x, y).size(width, height).layer(10).column().p(padding)
        .gap(section_gap).rounded(10).bg(p.paper_raised).border(p.hairline).occlude()
        .shadow(.{ .color = p.shadow.alpha(0.24), .y = 7, .blur = 18 });
    defer panel.end();
    ui.access.describe(c, panel.index, .{ .role = .list, .label = "文字与高亮颜色" });
    for ([_]Channel{ .foreground, .background }) |channel| {
        const label = if (channel == .foreground) "文字颜色" else "高亮颜色";
        ui.key(c, label);
        const section = ui.div(c).column().wFull().gap(row_gap);
        defer section.end();
        {
            const header = ui.div(c).row().wFull().h(label_height).itemsCenter();
            defer header.end();
            ui.text(c, label, .{ .size = 13, .weight = .semibold, .color = p.ink });
            ui.spacer(c);
            const clear = ui.div(c).size(42, label_height).center().rounded(5).control();
            defer clear.end();
            if (interact(a, c, p, clear, c.print("清除{s}", .{label}), target != null)) {
                apply(a, c, target.?, channel, null);
                return;
            }
            ui.text(c, "清除", .{ .size = 12, .color = if (target != null) p.ink_soft else p.ink_faint });
        }
        const row = ui.div(c).row().wFull().h(swatch_size).gap(6);
        defer row.end();
        for (swatches) |swatch| {
            ui.key(c, swatch.name);
            const box = ui.div(c).size(swatch_size, swatch_size).center().rounded(5).border(p.hairline).control();
            defer box.end();
            const value = if (channel == .foreground) swatch.ink else swatch.fill;
            if (channel == .background) _ = box.bg(ui.Color.hex(value));
            if (interact(a, c, p, box, c.print("{s}：{s}", .{ label, swatch.name }), target != null)) {
                apply(a, c, target.?, channel, value);
                return;
            }
            if (channel == .foreground) {
                ui.text(c, "A", .{ .size = 16, .weight = .bold, .color = .hex(value) });
            }
        }
    }
    if (target == null) {
        const hint = ui.div(c).h(hint_height);
        defer hint.end();
        ui.text(c, "先选择要着色的文字", .{ .size = 11, .color = p.ink_soft });
    }
}

fn interact(a: *Editor, c: *ui.Context, p: *const Palette, box: ui.Div, label: []const u8, enabled: bool) bool {
    const hit = c.interact(box.index, .{ .focusable = enabled });
    if (enabled and hit.pressed) c.focus = a.live.field.last_id;
    ui.access.describe(c, box.index, .{ .role = .button, .label = label, .enabled = enabled });
    if (enabled and hit.hovered) _ = box.border(p.accent);
    return enabled and hit.clicked and !a.inputComposing(c);
}

fn apply(a: *Editor, c: *ui.Context, range: Range, channel: Channel, value: ?u24) void {
    a.color_menu.open = false;
    c.changed = true;
    const doc = a.text();
    const start = if (std.mem.lastIndexOfAny(u8, doc[0..range.start], "\r\n")) |i| i + 1 else 0;
    const end = range.end + (std.mem.indexOfAny(u8, doc[range.end..], "\r\n") orelse doc.len - range.end);
    const edit = (color.plan(c.alloc(), doc[start..end], .{
        .start = range.start - start,
        .end = range.end - start,
    }, channel, value) catch {
        a.notice = "无法修改颜色，内存不足";
        return;
    }) orelse return;
    const from = start + edit.range.start;
    const to = start + edit.range.end;
    if (std.mem.eql(u8, doc[from..to], edit.text)) return;
    if (doc.len - (to - from) + edit.text.len > @import("zig_kit_note").Document.max_text_bytes) {
        a.notice = "超过 16 MiB，无法修改颜色";
        return;
    }
    document.applyFormat(a, from, to, edit.text, from + edit.start, from + edit.end);
    // Applying a palette style is a preview action; do not leave the raw Markdown field active.
    a.live.preview_only = true;
    c.focus = 0;
}
