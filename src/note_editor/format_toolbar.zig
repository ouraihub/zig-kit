//! Persistent formatting toolbar below the document tabs.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Editor = @import("state.zig").Editor;
const Palette = @import("zig_kit_design").yoru.Palette;
const menu = @import("commands.zig");
const icons = @import("icons.zig");

const Button = struct {
    label: []const u8,
    icon: []const u8,
    command: menu.Command,
    divider: bool = false,
};

pub const ParagraphMenu = struct {
    open: bool = false,
    anchor: ui.Rect = .{},
    panel: ui.Rect = .{},
};

const paragraph_items = [_]struct { label: []const u8, command: menu.Command }{
    .{ .label = "段落", .command = .paragraph },
    .{ .label = "一级标题", .command = .heading1 },
    .{ .label = "二级标题", .command = .heading2 },
    .{ .label = "三级标题", .command = .heading3 },
    .{ .label = "四级标题", .command = .heading4 },
    .{ .label = "五级标题", .command = .heading5 },
    .{ .label = "六级标题", .command = .heading6 },
};

const buttons = [_]Button{
    .{ .label = "撤销", .icon = "ink-undo", .command = .undo },
    .{ .label = "重做", .icon = "ink-redo", .command = .redo },
    .{ .label = "段落", .icon = "ink-paragraph", .command = .paragraph, .divider = true },
    .{ .label = "加粗", .icon = "ink-bold", .command = .bold },
    .{ .label = "斜体", .icon = "ink-italic", .command = .italic },
    .{ .label = "下划线", .icon = "ink-underline", .command = .underline },
    .{ .label = "删除线", .icon = "ink-strikethrough", .command = .strike },
    .{ .label = "行内代码", .icon = "ink-code-xml", .command = .code },
    .{ .label = "高亮", .icon = "ink-highlighter", .command = .highlight },
    .{ .label = "无序列表", .icon = "ink-list", .command = .bullet, .divider = true },
    .{ .label = "有序列表", .icon = "ink-list-ordered", .command = .ordered },
    .{ .label = "任务列表", .icon = "ink-list-todo", .command = .task },
    .{ .label = "引用", .icon = "ink-quote", .command = .quote },
    .{ .label = "插入链接", .icon = "ink-link", .command = .link, .divider = true },
    .{ .label = "插入图片", .icon = "ink-image", .command = .image },
    .{ .label = "插入表格", .icon = "ink-table", .command = .table },
    .{ .label = "代码块", .icon = "ink-square-code", .command = .fence },
    .{ .label = "公式块", .icon = "ink-sigma", .command = .formula },
    .{ .label = "插入图表", .icon = "ink-mermaid", .command = .mermaid, .divider = true },
    .{ .label = "水平分割线", .icon = "ink-minus", .command = .rule },
};

fn enabled(a: *Editor, item: Button) bool {
    if (item.command == .undo or item.command == .redo) return a.editing;
    if (item.command == .link or item.command == .image) return a.editing and a.mode == .preview;
    if (a.mode == .edit) return switch (item.command) {
        .paragraph, .heading1, .heading2, .heading3, .heading4, .heading5, .heading6, .promote, .demote, .fence, .quote, .ordered, .bullet, .task, .toggle_task, .rule, .formula, .indent, .outdent, .above, .below, .footnote, .toc, .front_matter, .html, .note, .tip, .important, .warning, .caution, .link, .image, .table, .mermaid => true,
        else => false,
    };
    return menu.enabled(a, item.command);
}

fn drawButton(a: *Editor, c: *ui.Context, p: *const Palette, state: *ParagraphMenu, item: Button) void {
    const ok = if (item.command == .paragraph) a.editing and a.mode == .preview else enabled(a, item);
    ui.key(c, item.label);
    const box = ui.div(c).row().size(if (item.command == .paragraph) 68 else 34, 32)
        .center().gap(4).rounded(6).control().tooltip(item.label, .{});
    defer box.end();
    const old_focus = c.focus;
    const hit = box.interaction();
    c.focus = old_focus;
    if (hit.hovered) _ = box.bg(p.chrome_hover);
    ui.access.describe(c, box.index, .{ .role = .button, .label = item.label, .enabled = ok });
    const color = if (ok) p.ink_soft else p.ink_faint;
    const slot = ui.div(c).size(20, 20).center();
    icons.draw(c, item.icon, color, 20);
    slot.end();
    if (item.command == .paragraph) {
        ui.text(c, item.label, .{ .size = 13, .color = if (ok) p.ink_soft else p.ink_faint });
    }
    if (hit.clicked and ok) {
        if (item.command == .paragraph) {
            state.open = !state.open;
            state.anchor = c.rects.get(box.id()) orelse .{};
        } else {
            menu.execute(a, c, item.command);
            c.focus = if (a.mode == .preview) a.live.field.last_id else a.source_field.last_id;
        }
        c.changed = true;
    }
}

fn drawParagraphMenu(a: *Editor, c: *ui.Context, p: *const Palette, state: *ParagraphMenu) void {
    if (!state.open) return;
    if (c.input.key == .escape) {
        c.input.key = null;
        state.open = false;
        c.changed = true;
        return;
    }
    if (c.input.pressed and !state.anchor.contains(c.input.mouse) and !state.panel.contains(c.input.mouse)) {
        state.open = false;
        return;
    }
    const width: f32 = 200;
    const row_height: f32 = 27;
    const height = row_height * @as(f32, @floatFromInt(paragraph_items.len)) + 10;
    const x = std.math.clamp(state.anchor.x, 5, c.size.w - width - 5);
    const y = @min(state.anchor.y + state.anchor.h + 3, c.size.h - height - 5);
    ui.key(c, "paragraph-level-menu");
    const panel = ui.div(c).fixed().offset(x, y).layer(9).size(width, height)
        .column().p(5).gap(0).rounded(10).bg(p.paper_raised).border(p.hairline)
        .occlude().shadow(.{ .color = p.shadow.alpha(if (p.dark) 0.55 else 0.2), .y = 7, .blur = 18 });
    defer panel.end();
    state.panel = .{ .x = x, .y = y, .w = width, .h = height };
    for (paragraph_items) |entry| {
        ui.key(c, entry.label);
        const row = ui.div(c).row().wFull().h(row_height).px(9).gap(6).itemsCenter().rounded(6).control();
        defer row.end();
        const hit = row.interaction();
        const ok = menu.enabled(a, entry.command);
        ui.access.describe(c, row.index, .{ .role = .button, .label = entry.label, .value = menu.shortcut(entry.command), .enabled = ok });
        if (hit.hovered and ok) _ = row.bg(p.accent_soft);
        const color = if (ok) p.ink else p.ink_faint;
        ui.text(c, entry.label, .{ .size = 13, .color = color });
        ui.spacer(c);
        ui.text(c, menu.shortcut(entry.command), .{ .size = 12, .color = p.ink_soft });
        if (hit.clicked and ok) {
            state.open = false;
            menu.execute(a, c, entry.command);
            c.focus = a.live.field.last_id;
            c.changed = true;
            return;
        }
    }
}

pub fn draw(a: *Editor, c: *ui.Context, p: *const Palette) void {
    const state = &a.paragraph_menu;
    {
        const row = ui.div(c).row().wFull().h(40).itemsCenter().px(10).gap(2)
            .bg(p.paper).border(p.hairline);
        defer row.end();
        const bar = c.open(.{
            .direction = .row,
            .width = .fill,
            .height = .fill,
            .align_items = .center,
            .gap = 1,
            .scroll_x = true,
            .clip = true,
        }, "note-format-toolbar");
        defer c.end();
        ui.access.describe(c, bar, .{ .role = .list, .label = "格式工具栏" });
        const rect = c.rects.get(c.node(bar).id) orelse ui.Rect{};
        for (buttons) |item| {
            if (item.divider) {
                ui.div(c).w(12).end();
                ui.div(c).h(20).w(1).bg(p.hairline).end();
                ui.div(c).w(8).end();
            }
            drawButton(a, c, p, state, item);
            if (item.command == .highlight) @import("color_menu.zig").button(a, c, p, .toolbar, 34);
        }
        if (state.open and c.input.pressed and !rect.contains(c.input.mouse) and !state.panel.contains(c.input.mouse)) state.open = false;
    }
    drawParagraphMenu(a, c, p, state);
}

pub fn drawParagraphPopup(a: *Editor, c: *ui.Context, p: *const Palette) void {
    const state = &a.paragraph_menu;
    drawParagraphMenu(a, c, p, state);
}
