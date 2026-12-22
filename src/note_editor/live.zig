//! A single native field follows the active Markdown block. Commit only after
//! layout: all source slices held by the renderer must remain valid this frame.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Palette = @import("zig_kit_design").yoru.Palette;
const code = @import("code.zig");
const Editor = @import("state.zig").Editor;
const mem = std.mem;
const inline_md = @import("zig_kit_note").markdown.inline_markup;
const C = ui.Context;
pub const Role = enum { paragraph, heading, bullet, quote, cell, literal, opening };
const pos = @import("position.zig");
const sel = @import("selection.zig");
const Range = pos.Range;
const document = @import("document.zig");
const Change = document.Change;

fn containsColorMarkup(s: []const u8) bool {
    var i: usize = 0;
    while (i < s.len) {
        if (inline_md.escape(s, i)) {
            i += 2;
            continue;
        }
        if (inline_md.match(s, i)) |m| switch (m.mark) {
            .text_color, .highlight_color => return true,
            else => {},
        };
        i += inline_md.literalEnd(s, i);
    }
    return false;
}

pub const Frame = struct {
    a: *Editor,
    c: *C,
    p: *const Palette,
    scroll_id: u64,
    change: ?Change = null,
    task_toggle: ?Change = null,
    click: ?usize = null,
    formula_clicked: bool = false,
    inline_run: ?struct { line: Range, before: ?usize, after: ?usize } = null,
    prev: ?pos.Block = null,
    next: ?pos.Block = null,
    pointer: sel.Pointer = .{},
    destination: ?usize = null,
    extend: bool = false,
    vertical: bool = false,
    nearest: ?usize = null,
    active: bool = false,
    direction: enum { stay, backward, forward } = .stay,

    pub fn offset(f: *const Frame, s: []const u8) usize {
        if (s.len == 0 and f.a.text().len == 0) return 0;
        return @intFromPtr(s.ptr) - @intFromPtr(f.a.text().ptr);
    }

    pub fn here(f: *const Frame, s: []const u8) bool {
        if (f.a.mode == .split) return false;
        const at = f.a.live.caret orelse return false;
        const start = f.offset(s);
        return at >= start and at <= start + s.len;
    }

    // Return true when the native editor replaces the static text run.
    pub fn field(f: *Frame, box: ui.Div, s: []const u8, role: Role, style: ui.TextStyle) bool {
        const c = f.c;
        const start = f.offset(s);
        const st = &f.a.live;
        const dialog = &f.a.formula_dialog;
        // Build the active field once so a keyboard-opened dialog can read its caret.
        const dialog_hides_block = dialog.open and dialog.kind == .inline_formula and
            (!dialog.focus_pending or dialog.anchor_y != null) and
            dialog.range.start >= start and dialog.range.end <= start + s.len;
        const input = c.input;
        const hit = c.interact(box.index, .{});
        if (hit.hovered) c.cursor_text = true;
        const double_click = input.pressed and input.button == .left and input.click_count >= 2 and hit.hovered;
        const press = input.pressed and input.button == .left and hit.hovered;
        // Color/highlight markup stays rendered; other inline formatting keeps its normal editor behavior.
        const empty_document = s.len == 0 and f.a.text().len == 0;
        const active = !f.active and (empty_document or f.here(s)) and (role == .literal or !containsColorMarkup(s)) and !st.preview_only and
            st.pending_preview_click == null and !double_click and !dialog_hides_block;
        const node = c.node(box.index);
        const rect = (c.rects.get(node.id) orelse ui.Rect{}).inset(node.style.padding);
        const block = pos.Block{ .start = start, .raw = s, .rect = rect, .style = style, .plain = active or role == .literal };
        // Hit state is prepared before the active field check so double-click never activates source mode.
        if (f.a.mode == .split) {
            if (hit.clicked) f.click = block.hit(c, input.mouse);
            return false;
        }
        if ((st.pending_preview_click != null or st.preview_only or double_click) and press) {
            if (input.click_count >= 2) {
                st.pending_preview_click = null;
                st.preview_only = true;
                const clicked = block.hit(c, input.mouse);
                const word = sel.doubleClickRange(block.raw, clicked -| block.start);
                st.caret = block.start + word.end;
                st.selection.anchor = block.start + word.start;
                st.selection.drag = null;
                // Double-click selects the rendered word and keeps the WYSIWYG view.
                c.focus = 0;
                c.changed = true;
            } else {
                st.pending_preview_click = .{ .at = block.hit(c, input.mouse), .deadline = c.time + 0.25 };
                c.frameIn(0.26);
            }
        } else if (press or st.selection.drag != null) {
            st.preview_only = false;
            f.pointer.visit(c, block, press, st.selection.drag != null);
        }
        if (st.caret) |at| {
            if (st.selection.range(at)) |selected| block.paint(c, selected, if (role == .literal) f.a.codeColors(f.p).selection else f.p.selection);
        }
        if (active) {
            f.active = true;
            f.edit(box, block, role);
            return true;
        }
        if (st.caret) |at| {
            if (!f.active and f.nearest == null and at < start) f.nearest = start;
            if (st.selection.range(at)) |range| block.paint(c, range, if (role == .literal) f.a.codeColors(f.p).selection else f.p.selection);
        }
        if (!f.active) f.prev = block else if (f.next == null) {
            f.next = block;
        }
        return false;
    }

    fn edit(f: *Frame, box: ui.Div, block: pos.Block, role: Role) void {
        const range = Range{ .start = block.start, .end = block.end() };
        const s = block.raw;
        const style = block.style;
        const st = &f.a.live;
        const c = f.c;
        const b = &st.field;
        if (s.len == 0 and f.a.text().len == 0 and st.caret == null) {
            st.caret = 0;
            st.load = true;
        }
        const load = st.load or (!st.composing and !mem.eql(u8, b.text(), s));
        if (load) {
            b.set(s);
            if (!mem.eql(u8, b.text(), s)) {
                f.a.notice = "无法载入当前段落";
                st.caret = null;
                return;
            }
            const at = st.caret.? - range.start;
            const anchor = std.math.clamp(st.selection.anchor orelse st.caret.?, range.start, range.end) - range.start;
            b.want_selection = .{ anchor, at };
            b.focus();
            st.load = false;
        }
        if (load) c.changed = true;
        const was_composing = st.composing;
        f.handleKeys(block, role);
        const held = c.input.down;
        defer c.input.down = held;
        if (st.selection.drag != null) c.input.down = false;
        ui.key(c, "live");
        const result = ui.textField(c, b, .{
            .width = .fill,
            .multiline = true,
            .max_lines = 4096,
            .bare = true,
            .size = style.size,
            .mono = style.mono,
            .weight = style.weight,
            .line_height = style.line_height,
            .placeholder = if (f.a.text().len == 0) f.a.placeholder else "",
            .label = if (f.a.text().len == 0) "Markdown 正文" else "",
            .placeholder_color = f.p.ink_faint.mix(f.p.paper, 0.25),
            .caret_color = if (role == .literal) f.a.codeColors(f.p).fg else f.p.accent,
        });
        const node = c.node(c.node(box.index).last_child);
        node.style.padding = .{};
        node.style.height = .{ .px = @as(f32, @floatFromInt(@min(result.lines, 4096))) * style.line_height };
        if (b.text().len != 0) code.styleLive(f, node.first_child, block, b.text(), role == .literal);
        f.accept(block, role, result, was_composing);
        if (c.edits.getPtr(b.last_id)) |state| state.undo.deinit(c.gpa);
        if (c.focused_text) |*ft| {
            if (ft.id != b.last_id) return;
            ft.caret_rect.y -= 2;
            if (result.focused) f.a.visible_offset = range.start + @min(result.caret, block.raw.len);
            if (result.focused and (st.reveal or result.changed or c.input.key != null)) {
                if (c.rects.get(f.scroll_id)) |r| {
                    const caret = ft.caret_rect;
                    const dy = if (caret.y < r.y) caret.y - r.y - 24 else if (caret.y + caret.h > r.y + r.h) caret.y + caret.h - r.y - r.h + 32 else 0;
                    if (dy != 0 and caret.y != 0 and st.selection.drag == null) ui.setScrollOffset(c, f.scroll_id, .y, @max(0, ui.scrollOffset(c, f.scroll_id, .y) + dy));
                    if (!load) st.reveal = false;
                }
            }
        }
        if (result.focused) f.a.visible_offset = range.start + @min(result.caret, block.raw.len);
    }

    fn handleKeys(f: *Frame, block: pos.Block, role: Role) void {
        const c = f.c;
        const st = &f.a.live;
        const b = &st.field;
        if (!b.want_focus and (b.last_id == 0 or c.focus != b.last_id)) return;
        const at = st.caret.?;
        const range = Range{ .start = block.start, .end = block.end() };
        const key = c.input.key;
        if (st.composing) {
            if (key == .escape) {
                st.composing = false;
                st.load = true;
                c.changed = true;
            }
            c.input.key = null;
            return;
        }
        if (f.selectedInput(range)) return;
        const line = if (f.inline_run) |run| run.line else range;
        if (key == null and c.input.ops.len == 0) return;
        const enter = key == .enter or (c.input.ops.len == 1 and c.input.ops[0] == .command and c.input.ops[0].command == .insert_newline);
        if (enter or (key == .tab and role == .cell)) {
            if (role == .cell) f.direction = if (c.input.shift) .backward else .forward else f.newline(role, line, at);
            c.input.key = null;
            if (enter) c.input.ops = &.{};
            return;
        }
        if (key != .up and key != .down) st.selection.goal = null;
        f.extend = c.input.shift;
        if (key == .home or key == .end) {
            f.destination = if (c.input.ctrl) (if (key == .home) 0 else f.a.text().len) else if (key == .home) line.start else line.end;
            c.input.key = null;
            return;
        }
        if (key == .left or key == .right) {
            if (key == .left and at == range.start) f.direction = .backward else if (key == .right and at == range.end) f.direction = .forward else if (!c.input.ctrl) {
                const text = f.a.text();
                f.destination = if (key == .left) pos.previous(text, at) else pos.next(text, at);
            } else return;
        } else if (key == .up or key == .down) {
            f.vertical = true;
            f.destination = block.vertical(c, at, key == .up, &st.selection.goal);
            if (f.destination == null) f.direction = if (key == .up) .backward else .forward;
        } else if ((key == .backspace and at == range.start) or (key == .delete and at == range.end)) {
            f.join(role, at, key == .backspace);
        } else return;
        c.input.key = null;
    }

    fn selectedInput(f: *Frame, block: Range) bool {
        const c = f.c;
        const st = &f.a.live;
        const at = st.caret.?;
        const doc = f.a.text();
        const cmd = if (c.input.ops.len == 1 and c.input.ops[0] == .command) c.input.ops[0].command else null;
        if (cmd == .select_all or c.shortcut(.{ .ctrl = true, .key = 'a' })) {
            st.activate(at);
            st.selection.anchor = 0;
            f.destination = doc.len;
            f.extend = true;
            c.input.ops = &.{};
            c.changed = true;
            return true;
        }
        const r = st.selection.range(at) orelse return false;
        const key = c.input.key;
        const cut = cmd == .cut or c.shortcut(.{ .ctrl = true, .key = 'x' });
        if (cut or cmd == .copy or c.shortcut(.{ .ctrl = true, .key = 'c' })) {
            sel.copy(c, doc[r.start..r.end]);
            c.input.ops = &.{};
            if (!cut) return true;
        }
        if (!c.input.shift and (key == .left or key == .right or key == .escape)) {
            f.destination = if (key == .left) r.start else if (key == .escape) at else r.end;
        } else if (cut or key == .delete or key == .backspace or cmd == .delete_backward or cmd == .delete_forward) {
            f.replace(r, "");
        } else if (key == .enter or cmd == .insert_newline) {
            f.replace(r, if (f.a.stats.crlf) "\r\n" else "\n");
        } else if (r.start < block.start or r.end > block.end) {
            if (c.input.chars.len > 0) {
                f.replace(r, c.input.chars);
                c.input.chars = "";
            } else if (c.input.ops.len == 1 and c.input.ops[0] == .insert) {
                f.replace(r, c.input.ops[0].insert);
            } else return false;
        } else return false;
        c.input.key = null;
        c.input.ops = &.{};
        return true;
    }

    fn replace(f: *Frame, r: Range, text: []const u8) void {
        f.change = .{ .from = r.start, .to = r.end, .text = text, .caret = r.start + text.len };
        f.a.live.load = true;
    }

    fn accept(f: *Frame, block: pos.Block, role: Role, result: ui.TextFieldResult, was_composing: bool) void {
        const st = &f.a.live;
        const c = f.c;
        if (st.load or f.change != null or f.destination != null or f.direction != .stay) return;
        if (st.selection.drag != null) return;
        const e = c.edits.getPtr(st.field.last_id) orelse return;
        const r = Range{ .start = block.start, .end = block.end() };
        st.composing = e.marked != null;
        if (f.a.reveal_offset) |target| if (target >= block.start and target <= block.end()) {
            f.a.reveal_offset = null;
            st.caret = target;
            st.field.want_caret = target - block.start;
            st.load = true;
        };
        var committed: ?[]const u8 = null;
        for (c.input.ops) |op| if (op == .insert) {
            committed = op.insert;
        };
        if (st.composing) {
            if (committed) |text| {
                const at = st.caret.?;
                const selected = st.selection.range(at) orelse Range.between(at, at);
                f.change = .{ .from = selected.start, .to = selected.end, .text = text, .caret = selected.start + text.len };
            }
            return;
        }
        if (was_composing) {
            if (committed) |text| {
                if (st.selection.range(st.caret.?)) |selected| {
                    if (selected.start < r.start or selected.end > r.end) return f.replace(selected, text);
                }
            } else {
                st.load = true;
                c.changed = true;
                return;
            }
        }
        if (result.changed) {
            f.updated(block.raw, st.field.text(), r, result.caret, e.anchor, role);
        } else if (result.focused and st.selection.drag == null and (c.input.key != null or c.input.ops.len > 0 or c.input.pressed)) {
            st.caret = r.start + @min(result.caret, block.raw.len);
            if (e.anchor != e.caret) st.selection.anchor = r.start + e.anchor else if (c.input.key != null or c.input.pressed) st.selection.anchor = null;
        }
    }

    fn updated(f: *Frame, s: []const u8, now: []const u8, r: Range, caret: usize, anchor: usize, role: Role) void {
        if (role == .cell and mem.indexOfAny(u8, now, "|\r\n") != null) {
            f.a.notice = "单元格内请使用单行文字，不含竖线";
            f.a.live.load = true;
            return;
        }
        f.change = document.delta(s, now, r.start, .{ .caret = caret, .anchor = anchor });
    }

    fn newline(f: *Frame, role: Role, r: Range, from: usize) void {
        const text = f.a.text();
        const prefix: []const u8 = if (role == .bullet or role == .quote) text[r.start - 2 .. r.start] else "";
        if (r.start == r.end and prefix.len != 0) {
            f.change = .{ .from = from - 2, .to = from, .text = "", .caret = from - 2 };
            return;
        }
        const eol: []const u8 = if (f.a.stats.crlf) "\r\n" else "\n";
        if (role == .opening and from == r.end) {
            const mark = text[r.start..][0..3];
            const suffix = text[r.end..];
            var lines = mem.splitScalar(u8, suffix, '\n');
            while (lines.next()) |line| {
                if (mem.eql(u8, mem.trim(u8, line, " \t\r"), mark)) break;
            } else {
                const block = f.c.print("{s}{s}{s}", .{ eol, eol, mark });
                f.change = .{ .from = from, .to = from, .text = block, .caret = from + eol.len };
                return;
            }
        }
        const insert = if (prefix.len == 0) eol else f.c.print("{s}{s}", .{ eol, prefix });
        if (role == .literal or role == .opening or from == r.start or from == r.end)
            return f.replace(.between(from, from), insert);
        const split = inline_md.lineBreak(f.c.alloc(), text[r.start..r.end], from - r.start, insert) catch {
            f.a.notice = "内存不足，无法换行";
            return;
        };
        const at = r.start + split.at;
        f.replace(.between(at, at), split.bytes);
        f.change.?.caret += split.within;
    }

    fn join(f: *Frame, role: Role, at: usize, backward: bool) void {
        if (f.inline_run) |run| {
            const other = if (backward) run.before else run.after;
            if (other) |edge| return f.replace(.between(at, edge), "");
        }
        if (role == .cell or role == .opening) return;
        const text = f.a.text();
        if (backward and (role == .heading or role == .bullet or role == .quote)) {
            const start = if (mem.lastIndexOfScalar(u8, text[0..at], '\n')) |n| n + 1 else 0;
            return f.replace(.{ .start = start, .end = at }, "");
        }
        if (sel.join(text, at, backward, role == .literal)) |r| f.replace(r, "");
    }

    fn pointerMove(f: *Frame) bool {
        const c = f.c;
        const st = &f.a.live;
        const drag = st.selection.drag;
        if (c.input.pointer_cancelled or !c.input.window_active) {
            st.selection.drag = null;
            return false;
        }
        const at = f.pointer.at orelse return false;
        if (c.input.pressed) {
            st.selection.drag = if (c.input.shift) st.selection.anchor orelse st.caret orelse at else at;
            st.selection.goal = null;
            c.selection.clear();
            c.selection.blocked = true;
        } else if (drag == null) return false;
        const anchor = st.selection.drag.?;
        if (c.input.down) sel.scrollDrag(c, f.scroll_id) else st.selection.drag = null;
        if (st.caret != at or c.input.pressed or c.input.released) {
            st.move(at, false);
            st.selection.anchor = if (anchor != at) anchor else null;
            c.changed = true;
        }
        return true;
    }

    pub fn finish(f: *Frame) void {
        const a = f.a;
        const st = &a.live;
        if (a.diagram_dialog.open) return;
        if (st.pending_preview_click) |pending| {
            if (f.c.time >= pending.deadline) {
                st.pending_preview_click = null;
                st.preview_only = false;
                st.activate(pending.at);
                f.c.changed = true;
                return;
            }
            f.c.frameIn(@floatCast(pending.deadline - f.c.time));
        }
        if (f.task_toggle) |change| {
            document.apply(a, change) catch {
                a.notice = "无法切换任务状态，内存不足";
                st.load = true;
            };
            f.c.changed = true;
            return;
        }
        if (a.mode != .split and f.pointerMove()) return;
        if (a.text().len == 0 and f.click == null and f.change == null and f.direction == .stay) {
            st.caret = 0;
            st.load = true;
        }
        if (f.formula_clicked) {
            f.c.changed = true;
            return;
        }
        if (f.click) |at| {
            if (st.composing) return;
            a.visible_offset = at;
            if (a.mode == .split) {
                document.navigate(a, at, at);
            } else st.activate(at);
            f.c.changed = true;
            return;
        }
        if (a.mode == .split) return;
        if (f.direction != .stay and f.destination == null and (if (f.direction == .backward) f.prev == null else f.next == null)) {
            f.destination = if (f.direction == .backward) 0 else a.text().len;
        }
        if (st.caret) |visible| a.visible_offset = visible;
        if (f.change) |ch| {
            document.apply(a, ch) catch |err| {
                a.notice = document.message(err);
                st.load = true;
            };
            f.c.changed = true;
        } else if (f.destination != null or f.direction != .stay) {
            const up = f.direction == .backward;
            const adjacent = if (up) f.prev else f.next;
            if (adjacent) |b| {
                if (f.destination == null) f.destination = if (f.vertical and st.selection.goal != null)
                    b.hit(f.c, .{ .x = st.selection.goal.?, .y = b.rect.y + (if (up) b.rect.h - 1 else 0) })
                else if (up) b.end() else b.start;
            }
            if (f.destination) |at| st.move(at, f.extend);
            f.c.changed = true;
        } else if (!f.active and st.caret != null and !st.preview_only and !a.formula_dialog.open) {
            if (f.nearest) |at| st.move(at, st.selection.anchor != null) else if (f.prev) |r| st.move(r.end(), st.selection.anchor != null) else st.caret = null;
            f.c.changed = true;
        }
    }
};
