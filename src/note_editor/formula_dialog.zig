//! LaTeX editor for inserting and revising inline and block formulas.
const std = @import("std");
const design = @import("zig_kit_design");
const math = @import("zig_kit_math");
const ui = design.native.ui;
const Editor = @import("state.zig").Editor;
const Palette = @import("zig_kit_design").yoru.Palette;
const Range = @import("position.zig").Range;
const formula_edit = @import("zig_kit_note").formula_block;
const mem = std.mem;

pub const Kind = enum { block, inline_formula };

pub const State = struct {
    source: ui.TextBuffer = .{},
    preview_layout: math.Layout = .{},
    preview_error: ?math.Error = null,
    anchor_y: ?f32 = null,
    range: Range = .{ .start = 0, .end = 0 },
    tab: u64 = 0,
    revision: u64 = 0,
    open: bool = false,
    focus_pending: bool = false,
    kind: Kind = .block,
    block_id: ?u64 = null,
    anchor_x: ?f32 = null,

    pub fn deinit(s: *State) void {
        s.source.deinit();
        s.* = .{};
    }
};

fn openAt(a: *Editor, kind: Kind, range: Range, source: []const u8, anchor: ?ui.Rect) void {
    if (!a.editing or a.mode != .preview or a.live.composing or a.live.selection.drag != null) return;
    if (range.start > range.end or range.end > a.text().len) return;
    a.formula_dialog.source.set(source);
    if (!mem.eql(u8, a.formula_dialog.source.text(), source)) {
        a.notice = "内存不足，无法载入公式";
        return;
    }
    a.formula_dialog.block_id = null;
    a.formula_dialog.anchor_x = if (anchor) |rect| rect.x else null;
    a.formula_dialog.anchor_y = if (anchor) |rect| rect.y else null;
    a.formula_dialog.range = range;
    a.formula_dialog.tab = a.key();
    a.formula_dialog.revision = a.target().revision;
    a.formula_dialog.kind = kind;
    a.formula_dialog.open = true;
    a.formula_dialog.focus_pending = true;
}

fn beginAt(a: *Editor, kind: Kind, source: []const u8, anchor: ?ui.Rect) void {
    const at = a.live.caret orelse 0;
    const range: Range = a.live.selection.range(at) orelse .{ .start = at, .end = at };
    openAt(a, kind, range, source, anchor);
}

pub fn begin(a: *Editor) void {
    beginAt(a, .block, "", null);
}

/// Keep the delimiters out of the field and capture the exact gap between them.
pub fn beginBlockEdit(a: *Editor, id: u64, start: usize, end: usize) void {
    if (a.formula_dialog.open or start > end or end > a.text().len) return;
    const body = mem.trim(u8, a.text()[start..end], " \t\r\n");
    openAt(a, .block, .{ .start = start, .end = end }, body, null);
    if (a.formula_dialog.open) a.formula_dialog.block_id = id;
}

pub fn beginInline(a: *Editor, c: *ui.Context, range: Range) void {
    const anchor = if (c.focused_text) |text|
        (if (text.id == a.live.field.last_id) text.caret_rect else null)
    else
        null;
    openAt(a, .inline_formula, range, a.text()[range.start..range.end], anchor);
    c.changed = true;
}

pub fn beginInlineRange(a: *Editor, range: Range, source: []const u8, anchor: ui.Rect) void {
    if (range.end > a.text().len or range.start > range.end) return;
    openAt(a, .inline_formula, range, source, anchor);
}

fn previewError(err: math.Error) []const u8 {
    return switch (err) {
        error.Invalid => "公式括号或上下标不完整",
        error.UnsupportedCommand => "含暂不支持的 LaTeX 命令",
        error.TooLong, error.TooManyOps, error.TooDeep, error.InvalidMetrics => "公式超出排版限制",
    };
}

fn contentColumn(field: ?ui.Rect, size: ui.Size, paper: ui.Rect) struct { x: f32, width: f32 } {
    if (field) |rect| return .{ .x = @max(0, rect.x), .width = @max(0, @min(rect.w, size.w - @max(0, rect.x))) };
    const pane_x = @max(0, paper.x);
    const pane_width = @max(0, @min(paper.w, size.w - pane_x));
    const inset = @min(pane_width * 0.15, @max(56, (pane_width - 790) / 2));
    return .{ .x = pane_x + inset, .width = @max(0, pane_width - 2 * inset - 10) };
}

test "formula preview and dialog stay inside the text field at every width" {
    const field: ui.Rect = .{ .x = 304, .y = 92, .w = 680, .h = 500 };
    const column = contentColumn(field, .{ .w = 1000, .h = 700 }, .{ .x = 264, .w = 728 });
    try std.testing.expectEqual(field.x, column.x);
    try std.testing.expectEqual(field.w, column.width);
    const panel_width = @min(@as(f32, 540), @max(0, column.width - 24));
    const panel_x = column.x + (column.width - panel_width) / 2;
    try std.testing.expect(panel_x >= column.x);
    try std.testing.expect(panel_x + panel_width <= column.x + column.width);
    const compact = contentColumn(.{ .x = 190, .y = 48, .w = 440, .h = 300 }, .{ .w = 700, .h = 500 }, .{ .x = 48, .w = 652 });
    const compact_panel_width = @min(@as(f32, 540), @max(0, compact.width - 24));
    const compact_panel_x = compact.x + (compact.width - compact_panel_width) / 2;
    try std.testing.expect(compact_panel_x >= compact.x);
    try std.testing.expect(compact_panel_x + compact_panel_width <= compact.x + compact.width);
    const missing = contentColumn(null, .{ .w = 800, .h = 600 }, .{ .x = 264, .w = 528 });
    try std.testing.expect(missing.x >= 264);
    try std.testing.expect(missing.x + missing.width <= 792);
}

fn drawPreview(c: *ui.Context, p: *const Palette, s: *State, x: f32, width: f32, y: f32) void {
    const preview_width = @min(@as(f32, 790), width);
    const preview_height: f32 = 42;
    const preview = ui.div(c).fixed().offset(x, y).size(preview_width, preview_height).center().rounded(9)
        .bg(p.paper).border(p.accent.alpha(0.55)).layer(21).occlude();
    defer preview.end();
    if (s.source.text().len == 0) {
        s.preview_layout.count = 0;
        s.preview_error = null;
        ui.text(c, "空公式块", .{ .size = 13, .color = p.ink_soft });
        return;
    }
    design.math_native.layout(c, &s.preview_layout, s.source.text()) catch |err| {
        s.preview_error = err;
        s.preview_layout.count = 0;
        ui.text(c, previewError(err), .{ .size = 12, .color = p.caution });
        return;
    };
    s.preview_error = null;
    const inset = ui.div(c).absolute().offset(12, 0);
    defer inset.end();
    design.math_native.draw(&s.preview_layout, c, p.ink, preview_width - 24, preview_height);
}

fn drawInlinePreview(c: *ui.Context, p: *const Palette, s: *State, rect: ui.Rect) void {
    const preview = ui.div(c).fixed().offset(rect.x, rect.y).size(rect.w, rect.h).center()
        .rounded(9).bg(p.paper).border(p.accent.alpha(0.55)).layer(21).clip().occlude();
    defer preview.end();
    if (s.preview_error) |err| {
        ui.text(c, previewError(err), .{ .size = 11, .color = p.caution, .wrap = true });
        return;
    }
    if (s.source.text().len == 0) {
        ui.text(c, "$ $", .{ .size = 16, .color = p.ink });
        return;
    }
    const inset = ui.div(c).absolute().offset(6, 4);
    defer inset.end();
    design.math_native.draw(&s.preview_layout, c, p.ink, rect.w - 12, rect.h - 8);
}

fn commitInline(a: *Editor, c: *ui.Context, s: *State) void {
    defer close(a, c);
    const doc = a.text();
    if (a.live.composing or !a.editing or a.mode != .preview or a.key() != s.tab or
        a.target().revision != s.revision or s.range.end > doc.len)
    {
        a.notice = "文档已变化，请重新插入内联公式";
        return;
    }
    const edit = (@import("zig_kit_note").inline_formula.plan(c.alloc(), doc, s.range.start, s.range.end, s.source.text()) catch {
        a.notice = "无法插入内联公式，内存不足";
        return;
    }) orelse return;
    if (mem.eql(u8, doc[edit.from..edit.to], edit.text)) return;
    @import("document.zig").apply(a, .{ .from = edit.from, .to = edit.to, .text = edit.text, .caret = edit.start }) catch {
        a.notice = "无法插入内联公式，内存不足";
        return;
    };
    a.live.activate(edit.start);
}

fn drawInlineDialog(a: *Editor, c: *ui.Context, p: *const Palette, s: *State, column: anytype, caret_y: f32, confirm: bool, outside_click: bool) void {
    s.preview_error = null;
    if (s.source.text().len == 0) {
        s.preview_layout = .{};
    } else design.math_native.layout(c, &s.preview_layout, s.source.text()) catch |err| {
        s.preview_error = err;
    };
    const natural_width = if (s.preview_error != null) 160 else s.preview_layout.box.width + 12;
    const preview_width = @min(column.width, @max(34, natural_width));
    const compact = natural_width <= 242;
    const panel_width = @min(column.width, std.math.clamp(natural_width, 242, 628));
    const panel_height: f32 = if (compact) 72 else 94;
    const gap: f32 = 4;
    const max_preview_height = @max(0, c.size.h - panel_height - gap - 16);
    const preview_height = @min(max_preview_height, @max(32, s.preview_layout.height + 8));
    const width = @max(preview_width, panel_width);
    const x = std.math.clamp(s.anchor_x orelse column.x, column.x, column.x + (column.width - width));
    const bottom = @max(8, c.size.h - preview_height - gap - panel_height - 8);
    const top = std.math.clamp(caret_y, 8, bottom);
    if ((confirm or (outside_click and s.preview_error == null)) and !a.inputComposing(c)) {
        if (confirm) c.input.key = null;
        return commitInline(a, c, s);
    }
    drawInlinePreview(c, p, s, .{ .x = x, .y = top, .w = preview_width, .h = preview_height });
    const panel = ui.div(c).fixed().offset(x, top + preview_height + gap).layer(22)
        .size(panel_width, panel_height).column().rounded(15).bg(p.paper_raised).border(p.hairline).occlude()
        .shadow(.{ .color = p.shadow.alpha(0.24), .y = 10, .blur = 24 });
    defer panel.end();
    {
        const title = ui.div(c).row().wFull().h(30).px(12).itemsCenter();
        defer title.end();
        ui.text(c, "内联公式", .{ .size = 14, .weight = .bold, .color = p.ink });
    }
    {
        const body = ui.div(c).column().wFull().grow().px(12);
        defer body.end();
        ui.key(c, "inline-formula-source");
        _ = ui.textField(c, &s.source, .{
            .placeholder = "LaTeX, 例如 E = mc^2",
            .width = .fill,
            .bare = true,
            .size = 14,
            .mono = true,
            .multiline = true,
            .max_lines = if (compact) 2 else 3,
            .line_height = 19,
        });
        if (s.focus_pending) {
            s.source.focus();
            c.focus = s.source.last_id;
            s.focus_pending = false;
        }
    }
}

fn button(c: *ui.Context, p: *const Palette, name: []const u8, primary: bool) bool {
    ui.key(c, name);
    const box = ui.div(c).size(62, 30).center().rounded(7).control();
    defer box.end();
    const hit = box.interaction();
    ui.access.describe(c, box.index, .{ .role = .button, .label = name });
    _ = box.bg(if (primary) p.accent else p.paper_raised);
    _ = box.border(p.hairline);
    ui.text(c, name, .{ .size = 13, .color = if (primary) p.paper else p.ink_soft });
    return hit.clicked;
}

fn close(a: *Editor, c: *ui.Context) void {
    a.formula_dialog.open = false;
    a.formula_dialog.focus_pending = false;
    if (a.editing and a.mode == .preview and a.live.caret != null) {
        a.live.field.focus();
        c.focus = a.live.field.last_id;
    } else if (c.focus == a.formula_dialog.source.last_id) {
        c.focus = 0;
    }
    c.changed = true;
}

fn commitBlockEdit(a: *Editor, c: *ui.Context, s: *State) void {
    const doc = a.text();
    const r = s.range;
    const input = s.source.text();
    const original = doc[r.start..r.end];
    const after = if (mem.indexOfScalarPos(u8, doc, r.end, '\n')) |lf| lf + 1 else doc.len;
    if (mem.eql(u8, mem.trim(u8, original, " \t\r\n"), input)) {
        a.live.activate(after);
        return close(a, c);
    }
    const text = formula_edit.blockReplacement(c.alloc(), original, input, a.stats.crlf) catch {
        a.notice = "无法修改公式块，内存不足";
        return;
    };
    if (doc.len - (r.end - r.start) + text.len > @import("zig_kit_note").Document.max_text_bytes) {
        a.notice = "超过 16 MiB，无法修改公式块";
        return;
    }
    const caret = after - original.len + text.len;
    @import("document.zig").applySource(a, r.start, r.end, text, caret) catch {
        a.notice = "无法修改公式块，内存不足";
        return;
    };
    a.live.activate(caret);
    close(a, c);
}

pub fn draw(a: *Editor, c: *ui.Context, p: *const Palette) void {
    const s = &a.formula_dialog;
    if (!s.open) return;
    if (c.input.key == .escape and !a.inputComposing(c)) {
        c.input.key = null;
        close(a, c);
        return;
    }
    const editing = s.block_id != null;
    if (editing and (!a.editing or a.mode != .preview or a.key() != s.tab or
        a.target().revision != s.revision or s.range.end > a.text().len))
    {
        a.notice = "文档已变化，请重新打开公式块";
        return close(a, c);
    }
    const confirm = c.shortcut(.{ .ctrl = true, .key = ui.Shortcut.enter });
    const backdrop = ui.div(c).fixed().size(c.size.w, c.size.h).layer(20).occlude();
    if (s.kind == .block and !editing) _ = backdrop.bg(p.ink.alpha(0.20));
    const back = backdrop.interaction();
    backdrop.end();
    // Keep the formula field focused until the click can be accepted on release.
    if ((s.kind == .inline_formula or editing) and back.pressed) c.focus = s.source.last_id;
    if (back.clicked and s.kind == .block and !editing) return close(a, c);

    const height: f32 = 126;
    if (!editing and s.anchor_y == null) {
        if (c.focused_text) |focused| {
            if (focused.id == a.live.field.last_id) {
                const anchor = if (s.kind == .inline_formula and focused.ends != null)
                    focused.ends.?[0]
                else
                    focused.caret_rect;
                s.anchor_y = anchor.y;
                s.anchor_x = anchor.x;
            }
        }
    }
    const field_rect = c.rects.get(s.block_id orelse a.live.field.last_id);
    const paper = if (a.paper_rect.w > 0) a.paper_rect else ui.Rect{ .w = c.size.w, .h = c.size.h };
    const column = contentColumn(field_rect, c.size, paper);
    if (s.kind == .inline_formula) {
        const top = s.anchor_y orelse if (field_rect) |r| r.y else c.size.h * 0.25;
        return drawInlineDialog(a, c, p, s, column, top, confirm, back.clicked);
    }
    const width = @min(@as(f32, 540), @max(0, column.width - 24));
    const caret_y = s.anchor_y orelse c.size.h * 0.25;
    const top = if (editing and field_rect != null)
        std.math.clamp(field_rect.?.y + (field_rect.?.h - 42) / 2, 8, c.size.h - 50)
    else if (caret_y + 12 + 66 + height <= c.size.h - 8)
        caret_y + 12
    else
        @max(8, caret_y - 66 - height - 12);
    drawPreview(c, p, s, column.x, column.width, top);
    const panel_x = column.x + (column.width - width) / 2;
    const below = top + @as(f32, if (editing) 46 else 66);
    const panel_y = if (below + height <= c.size.h - 8) below else top - height - 4;
    const panel = ui.div(c).fixed().offset(@max(column.x, panel_x), panel_y).layer(22)
        .size(width, height).column().rounded(15).bg(p.paper_raised).border(p.hairline).occlude()
        .shadow(.{ .color = p.shadow.alpha(0.24), .y = 10, .blur = 24 });
    defer panel.end();
    {
        const title = ui.div(c).row().wFull().h(30).px(12).itemsCenter();
        defer title.end();
        ui.text(c, "公式块", .{ .size = 12, .weight = .bold, .color = p.ink_faint });
    }
    {
        const body = ui.div(c).column().wFull().grow().px(12);
        defer body.end();
        ui.key(c, "formula-source");
        const composing = a.inputComposing(c);
        const result = ui.textField(c, &s.source, .{
            .placeholder = "输入 LaTeX 公式",
            .width = .fill,
            .bare = true,
            .size = 14,
            .mono = true,
            .multiline = true,
            .max_lines = 3,
            .line_height = 18,
        });
        if (editing and !composing and !a.inputComposing(c) and
            (result.submitted or confirm or (back.clicked and s.preview_error == null)))
        {
            c.input.key = null;
            return commitBlockEdit(a, c, s);
        }
        if (s.focus_pending) {
            s.source.focus();
            c.focus = s.source.last_id;
            s.focus_pending = false;
        }
    }
    {
        const footer = ui.div(c).row().wFull().h(36).px(12).itemsCenter().gap(8);
        defer footer.end();
        if (editing) {
            ui.text(c, "回车完成，Shift+Enter 换行", .{ .size = 11, .color = p.ink_faint });
            return;
        }
        ui.text(c, "按 Esc 取消，Ctrl+Enter 完成", .{ .size = 11, .color = p.ink_faint });
        ui.spacer(c);
        if (button(c, p, "取消", false)) return close(a, c);
        if (button(c, p, "插入", true) or confirm) {
            if (a.live.composing or !a.editing or a.mode != .preview or a.key() != s.tab or a.target().revision != s.revision or
                s.range.end > a.text().len)
            {
                a.notice = "文档已变化，请重新插入公式块";
                return close(a, c);
            }
            const plan = formula_edit.build(c.alloc(), a.text(), s.range.start, s.range.end, a.stats.crlf, s.source.text()) catch {
                a.notice = "无法插入公式块，内存不足";
                return close(a, c);
            };
            const edit = plan orelse return close(a, c);
            close(a, c);
            @import("document.zig").apply(a, .{ .from = edit.from, .to = edit.to, .text = edit.text, .caret = edit.start }) catch {
                a.notice = "无法插入公式块，内存不足";
                return;
            };
            a.live.activate(edit.start);
        }
    }
}
