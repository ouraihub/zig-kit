//! Modal table-size picker. It only owns picker state; insertion belongs to its caller.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Palette = @import("zig_kit_design").yoru.Palette;

pub const State = struct {
    /// Total table rows, including the header row.
    rows: usize = 3,
    columns: usize = 3,
    row_text: ui.TextBuffer = .{},
    column_text: ui.TextBuffer = .{},
    preview_rows: usize = 3,
    preview_columns: usize = 3,
    focus_pending: bool = true,

    pub fn deinit(s: *State) void {
        s.row_text.deinit();
        s.column_text.deinit();
        s.* = .{};
    }
};

pub const Choice = struct { rows: usize, columns: usize };
pub const Result = union(enum) { none, cancel, insert: Choice };

const max_dimension = 20;
const grid_rows = 8;
const grid_columns = 10;

pub fn reset(s: *State) void {
    s.rows = 3;
    s.columns = 3;
    s.preview_rows = 3;
    s.preview_columns = 3;
    s.row_text.set("3");
    s.column_text.set("3");
    s.focus_pending = true;
}

fn select(s: *State, c: *ui.Context, rows: usize, columns: usize) void {
    s.rows = @min(rows, max_dimension);
    s.columns = @min(columns, max_dimension);
    s.preview_rows = s.rows;
    s.preview_columns = s.columns;
    setNumber(c, &s.row_text, s.rows);
    setNumber(c, &s.column_text, s.columns);
}

fn digit(cp: u21) ?u21 {
    return if (cp >= '0' and cp <= '9') cp else null;
}

fn parse(text: []const u8) ?usize {
    if (text.len == 0) return null;
    var value: usize = 0;
    for (text) |ch| {
        if (ch < '0' or ch > '9') return null;
        value = @min(max_dimension, value * 10 + (ch - '0'));
    }
    return @max(value, 1);
}

fn setNumber(c: *ui.Context, buffer: *ui.TextBuffer, value: usize) void {
    buffer.set(c.print("{d}", .{value}));
}

fn label(c: *ui.Context, text: []const u8, size: f32, color: ui.Color) void {
    ui.text(c, text, .{ .size = size, .color = color, .truncate = .ellipsis });
}

fn button(c: *ui.Context, p: *const Palette, key: []const u8, text: []const u8, width: f32, a11y: []const u8) bool {
    ui.key(c, key);
    const d = ui.div(c).size(width, 28).center().control().rounded(6);
    defer d.end();
    const it = c.interact(d.index, .{ .focusable = true });
    ui.access.describe(c, d.index, .{ .role = .button, .label = a11y });
    if (it.hovered) _ = d.bg(p.chrome_hover);
    if (it.focus_visible) _ = d.border(p.accent);
    label(c, text, 13, p.ink_soft);
    if (it.clicked) c.changed = true;
    return it.clicked;
}

fn updateTextValue(s: *State, c: *ui.Context, buffer: *ui.TextBuffer, is_rows: bool) void {
    const value = parse(buffer.text()) orelse return;
    const bounded = @min(value, max_dimension);
    if (is_rows) {
        select(s, c, bounded, s.columns);
    } else {
        select(s, c, s.rows, bounded);
    }
}

fn dimension(c: *ui.Context, p: *const Palette, s: *State, is_rows: bool) void {
    const value = if (is_rows) s.rows else s.columns;
    const name = if (is_rows) "行" else "列";
    const key = if (is_rows) "table-rows" else "table-columns";
    const buffer = if (is_rows) &s.row_text else &s.column_text;
    const d = ui.div(c).row().h(30).itemsCenter().gap(5);
    defer d.end();
    label(c, name, 13, p.ink_soft);
    if (button(c, p, c.print("{s}-minus", .{key}), "−", 28, if (is_rows) "减少行" else "减少列")) {
        const next = @max(value -| 1, 1);
        if (is_rows) select(s, c, next, s.columns) else select(s, c, s.rows, next);
    }
    ui.key(c, key);
    const field = ui.textField(c, buffer, .{
        .placeholder = if (is_rows) "行数" else "列数",
        .width = .{ .px = 48 },
        .size = 13,
        .select_all_on_focus = true,
        .filter = digit,
    });
    if (field.changed) updateTextValue(s, c, buffer, is_rows);
    if (button(c, p, c.print("{s}-plus", .{key}), "+", 28, if (is_rows) "增加行" else "增加列")) {
        const next = @min(value + 1, max_dimension);
        if (is_rows) select(s, c, next, s.columns) else select(s, c, s.rows, next);
    }
}

pub fn draw(s: *State, c: *ui.Context, p: *const Palette) Result {
    // The picker is modal: consume these before any text field can offer them
    // to the editor behind the backdrop.
    if (c.shortcut(.{ .key = ui.Shortcut.escape }) or c.input.key == .escape) {
        c.input.key = null;
        c.input.chars = "";
        c.changed = true;
        return .cancel;
    }
    if (c.shortcut(.{ .key = ui.Shortcut.enter }) or c.input.key == .enter) {
        c.input.key = null;
        c.input.chars = "";
        c.changed = true;
        return .{ .insert = .{ .rows = s.rows, .columns = s.columns } };
    }

    if (s.row_text.text().len == 0) setNumber(c, &s.row_text, s.rows);
    if (s.column_text.text().len == 0) setNumber(c, &s.column_text, s.columns);

    const backdrop = ui.div(c).fixed().size(c.size.w, c.size.h).layer(6).bg(p.ink.alpha(0.30)).occlude();
    const back_hit = backdrop.interaction();
    backdrop.end();
    if (back_hit.clicked) return .cancel;

    const width = @min(@as(f32, 380), @max(260, c.size.w - 24));
    const height: f32 = 320;
    const x = @max(12, (c.size.w - width) / 2);
    const y = @max(12, (c.size.h - height) / 2);
    const panel = ui.div(c).fixed().offset(x, y).layer(7).size(width, height).column().p(16).gap(7)
        .rounded(16).bg(p.paper_raised).border(p.hairline).occlude()
        .shadow(.{ .color = p.shadow.alpha(0.25), .y = 10, .blur = 24 });
    defer panel.end();

    const header = ui.div(c).row().wFull().h(28).itemsCenter();
    ui.key(c, "table-picker-title");
    const title = ui.div(c).h(28).center();
    ui.access.describe(c, title.index, .{ .role = .static_text, .label = "插入表格", .header = true, .level = 2 });
    label(c, "插入表格", 16, p.ink);
    title.end();
    ui.spacer(c);
    const close = button(c, p, "table-picker-close", "×", 28, "关闭插入表格");
    header.end();
    if (close) return .cancel;

    // Use NanoUI's actual interaction rectangle. A fixed coordinate formula
    // drifts with padding, DPI and font metrics; collecting the hover target
    // while laying out the real cells keeps pointer and painted grid aligned.
    const display_rows = s.rows;
    const display_columns = s.columns;
    const header_fill = p.paper.mix(p.accent, 0.46);
    const body_fill = p.paper.mix(p.accent, 0.15);
    const selected_border = p.hairline_strong.mix(p.accent, 0.55);
    var hover_row: usize = 0;
    var hover_column: usize = 0;
    var has_hover = false;
    for (0..grid_rows) |r| {
        const line = ui.div(c).row().gap(2).h(18);
        defer line.end();
        for (0..grid_columns) |col| {
            const cell_label = c.print("{d} 行 × {d} 列", .{ r + 1, col + 1 });
            ui.key(c, cell_label);
            const cell = ui.div(c).size(27, 18).rounded(3).control();
            defer cell.end();
            const it = c.interact(cell.index, .{ .focusable = true });
            if (it.double_clicked) return .{ .insert = .{ .rows = r + 1, .columns = col + 1 } };
            if (it.hovered or it.clicked) {
                hover_row = r + 1;
                hover_column = col + 1;
                has_hover = true;
            }
            ui.access.describe(c, cell.index, .{ .role = .button, .label = cell_label, .selected = r < display_rows and col < display_columns });
            const active = r < display_rows and col < display_columns;
            _ = cell.bg(if (!active) p.paper else if (r == 0) header_fill else body_fill);
            _ = cell.border(if (it.focus_visible) p.accent else if (active) selected_border else p.hairline_strong);
        }
    }
    if (has_hover and (hover_row != s.rows or hover_column != s.columns)) {
        select(s, c, hover_row, hover_column);
        c.changed = true;
    }

    const controls = ui.div(c).row().wFull().justifyCenter().gap(16);
    dimension(c, p, s, true);
    dimension(c, p, s, false);
    controls.end();

    const footer = ui.div(c).row().wFull().h(32).itemsCenter();
    defer footer.end();
    label(c, c.print("{d} × {d}", .{ s.rows, s.columns }), 12, p.ink_faint);
    ui.spacer(c);
    if (button(c, p, "table-picker-insert", "插入", 76, "插入表格"))
        return .{ .insert = .{ .rows = s.rows, .columns = s.columns } };

    // The first control owns the keyboard, never the editor behind this modal.
    if (s.focus_pending) {
        s.focus_pending = false;
        c.focus = s.row_text.last_id;
    }
    return .none;
}
