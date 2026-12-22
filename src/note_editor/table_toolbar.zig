//! Transient overlay for the active table; document edits belong to table_commands.
const std = @import("std");
const Editor = @import("state.zig").Editor;
const Palette = @import("zig_kit_design").yoru.Palette;
const ui = @import("zig_kit_design").native.ui;
const commands = @import("table_commands.zig");
const model = @import("zig_kit_note").markdown.table_actions;
const Frame = @import("live.zig").Frame;
const Block = @import("position.zig").Block;

const height = 38;
const inset = 4;
const button_gap = 2;
const icon_width = 29;
const text_width = 54;
const controls_width = 9 * icon_width + 2 * text_width;
const chrome_width = 2 * inset + 12 * button_gap + 2;
const width = controls_width + chrome_width;

const Button = struct {
    kind: model.Kind,
    label: []const u8,
    icon: []const u8 = "",
    rotate: f32 = 0,
    divider: bool = false,
};

const buttons = [_]Button{
    .{ .kind = .align_left, .label = "列左对齐" },
    .{ .kind = .align_center, .label = "列居中对齐" },
    .{ .kind = .align_right, .label = "列右对齐" },
    .{ .kind = .row_above, .label = "上方插入行", .icon = "arrow.up", .divider = true },
    .{ .kind = .row_below, .label = "下方插入行", .icon = "arrow.up", .rotate = std.math.pi },
    .{ .kind = .column_before, .label = "左侧插入列", .icon = "arrow.left" },
    .{ .kind = .column_after, .label = "右侧插入列", .icon = "arrow.right" },
    .{ .kind = .transpose, .label = "行列转置", .icon = "repeat", .rotate = 1.5707964 },
    .{ .kind = .delete_row, .label = "删除行", .divider = true },
    .{ .kind = .delete_column, .label = "删除列" },
    .{ .kind = .delete_table, .label = "删除表格", .icon = "trash" },
};

pub const State = struct {
    frame: u64 = 0,
    table: ?usize = null,
    caret: usize = 0,
    anchor: u64 = 0,
    panel: u64 = 0,

    pub fn begin(a: *Editor, c: *ui.Context) *State {
        // The editor's UI key already scopes this state to the active tab.
        const s = c.state(State, "table-toolbar-state");
        // NanoUI can rebuild several times within one event frame.
        if ((s.frame != c.frame and s.frame +% 1 != c.frame) or a.inputBlocked()) s.* = .{};
        s.frame = c.frame;
        if (s.table != null) {
            const escape = if (c.input.shortcut) |key| key.key == ui.Shortcut.escape and
                !key.ctrl and !key.cmd and !key.alt and !key.shift else c.input.key == .escape;
            if (escape and !a.inputComposing(c)) {
                _ = c.shortcut(.{ .key = ui.Shortcut.escape });
                c.input.key = null;
                c.changed = true;
                s.table = null;
            } else if (c.input.pressed and !under(c, s.anchor) and !under(c, s.panel)) {
                s.table = null;
            }
        }
        s.anchor = 0;
        s.panel = 0;
        return s;
    }

    pub fn attach(s: *State, from: usize, id: u64) void {
        if (s.table == from) s.anchor = id;
    }

    pub fn doubleClick(
        s: *State,
        f: *Frame,
        table_box: ui.Div,
        from: usize,
        cell: ui.Div,
        value: []const u8,
        style: ui.TextStyle,
    ) void {
        const c = f.c;
        if (!c.input.released or c.input.button != .left or c.input.click_count != 2 or
            c.selection.moved or f.a.inputBlocked()) return;
        const key = cell.id();
        if (c.hot != key and std.mem.indexOfScalar(u64, c.hot_path.items, key) == null) return;
        if (f.a.inputComposing(c)) return;
        const rect = c.rects.get(key) orelse return;
        const block: Block = .{
            .start = f.offset(value),
            .raw = value,
            .rect = rect.inset(c.node(cell.index).style.padding),
            .style = style,
            .plain = f.here(value),
        };
        f.click = block.hit(c, c.input.mouse);
        s.table = from;
        s.caret = f.click.?;
        s.anchor = table_box.id();
    }

    pub fn draw(s: *State, a: *Editor, c: *ui.Context, p: *const Palette, page: u64) void {
        const from = s.table orelse return;
        if (!c.input.window_active or a.live.composing or a.live.selection.drag != null) return;
        const target = commands.current(a) orelse {
            s.table = null;
            return;
        };
        if (target.from != from or s.anchor == 0) {
            s.table = null;
            return;
        }
        const rect = c.rects.get(s.anchor) orelse return;
        const viewport = c.rects.get(page) orelse return;
        if (rect.intersect(viewport).h <= 0) return;
        const w = @min(width, viewport.w - 2 * inset);
        if (w <= chrome_width) return;
        const scale = (w - chrome_width) / controls_width;
        const x = std.math.clamp(rect.x, viewport.x + inset, viewport.x + viewport.w - inset - w);
        const above = rect.y - height - 8;
        const below = rect.y + rect.h + 8;
        const top = viewport.y + inset;
        const bottom = viewport.y + viewport.h - inset;
        const y = if (above >= top) above else if (below + height <= bottom) below else top;
        ui.key(c, "table-toolbar");
        const bar = ui.div(c).fixed().offset(x, y).layer(7).row().size(w, height).p(inset)
            .gap(button_gap).itemsCenter().rounded(11).bg(p.paper_raised).border(p.hairline_strong)
            .shadow(.{ .color = p.shadow.alpha(if (p.dark) 0.55 else 0.20), .y = 4, .blur = 14 })
            .occlude();
        defer bar.end();
        s.panel = bar.id();
        // NanoUI publishes children of lists; a group claims its children.
        ui.access.describe(c, bar.index, .{ .role = .list, .label = "表格工具栏" });
        for (buttons) |button| {
            if (button.divider) ui.div(c).size(1, 16).bg(p.hairline_strong).end();
            if (drawButton(a, c, p, target, button, scale)) {
                // Toolbar focus must not change which cell the command edits.
                a.live.activate(s.caret);
                commands.execute(a, c, button.kind);
                if (button.kind == .delete_table) {
                    s.table = null;
                } else if (commands.current(a)) |updated| {
                    s.table = updated.from;
                } else {
                    s.table = null;
                }
                c.changed = true;
                return;
            }
        }
    }
};

fn under(c: *const ui.Context, id: u64) bool {
    if (id == 0) return false;
    return if (c.rects.get(id)) |r| r.contains(c.input.mouse) else false;
}

fn drawButton(a: *Editor, c: *ui.Context, p: *const Palette, t: model.Table, b: Button, scale: f32) bool {
    const text = b.kind == .delete_row or b.kind == .delete_column;
    const alignment = b.kind == .align_left or b.kind == .align_center or b.kind == .align_right;
    const insert = b.kind == .row_above or b.kind == .row_below or
        b.kind == .column_before or b.kind == .column_after;
    const enabled = t.enabled(b.kind);
    const selected = alignment and !enabled;
    ui.key(c, b.label);
    const button_width: f32 = if (text) text_width else icon_width;
    const box = ui.div(c).row().size(button_width * scale, 28)
        .center().rounded(6).control().tooltip(b.label, .{});
    defer box.end();
    const old_focus = c.focus;
    const hit = c.interact(box.index, .{ .focusable = enabled });
    if (hit.pressed) c.focus = a.live.field.last_id;
    if (old_focus == a.live.field.last_id and !hit.pressed) c.focus = old_focus;
    ui.access.describe(c, box.index, .{
        .role = .button,
        .label = b.label,
        .enabled = enabled,
        .selected = selected,
    });
    if (selected or (enabled and hit.hovered)) _ = box.bg(p.accent_soft);
    const color = if (selected or (enabled and hit.hovered)) p.accent else if (enabled)
        p.ink_soft
    else
        p.ink_faint;
    if (text) {
        ui.text(c, b.label, .{ .size = 13, .color = color });
    } else if (alignment) {
        const cv = ui.canvas(c, .{ .width = .{ .px = 16 }, .height = .{ .px = 16 } });
        for ([_]f32{ 12, 7, 10 }, 0..) |len, i| {
            const x: f32 = if (b.kind == .align_left) 2 else if (b.kind == .align_right)
                14 - len
            else
                8 - len / 2;
            const y = 4 + 4 * @as(f32, @floatFromInt(i));
            cv.line(.{ .x = x, .y = y }, .{ .x = x + len, .y = y }, .{ .width = 1.35, .color = color });
        }
    } else {
        ui.icon(c, b.icon, .{ .size = 15, .color = color, .rotation = b.rotate });
        if (insert) ui.icon(c, "plus", .{ .size = 9, .color = color });
    }
    return enabled and hit.clicked;
}
