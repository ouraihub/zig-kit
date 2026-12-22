//! The source field is a view cache, including any uncommitted IME text.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Editor = @import("state.zig").Editor;
const document = @import("document.zig");
const Selection = @import("zig_kit_note").Selection;

pub fn load(a: *Editor) bool {
    const target = a.target();
    if (a.source_revision == target.revision) return true;
    const field = &a.source_field;
    const text = a.text();
    field.set(text);
    if (!std.mem.eql(u8, field.text(), text)) {
        a.notice = "内存不足，无法显示源码";
        return false;
    }
    field.want_selection = .{ target.selection.anchor, target.selection.caret };
    a.source_revision = target.revision;
    a.live.composing = false;
    return true;
}

const Input = struct { was_composing: bool, commit: bool };

pub fn prepare(a: *Editor, c: *ui.Context) Input {
    const field = &a.source_field;
    const ops = c.input.opsFor(field.last_id);
    const enter = c.input.key == .enter or (ops.len == 1 and ops[0] == .command and
        (ops[0].command == .insert_newline or ops[0].command == .insert_line_break));
    if (enter and (c.focus == field.last_id or field.want_focus)) {
        // Return belongs to the IME while choosing a candidate.
        if (a.inputComposing(c)) {
            c.input.key = null;
            if (ops.len == 1 and ops[0] == .command) c.input.ops = &.{};
        } else if (a.stats.crlf and (ops.len == 0 or (ops.len == 1 and ops[0] == .command))) {
            c.input.key = null;
            c.input.ops_field = 0;
            c.input.ops = &.{.{ .insert = "\r\n" }};
        } else c.input.shift = true;
    }
    for (ops) |op| if (op == .insert) return .{ .was_composing = a.live.composing, .commit = true };
    return .{ .was_composing = a.live.composing, .commit = false };
}

pub fn accept(a: *Editor, c: *ui.Context, result: ui.TextFieldResult, input: Input) void {
    const field = &a.source_field;
    const edit = c.edits.getPtr(field.last_id) orelse return;
    // Document undo is authoritative; never keep a second history in this field.
    edit.undo.deinit(c.gpa);
    if (!result.focused or c.focus != field.last_id) {
        if (input.was_composing or edit.marked != null) {
            edit.marked = null;
            return reload(a, c);
        }
        return;
    }
    const mark = edit.marked;
    a.live.composing = mark != null;
    if (!input.commit) {
        if (mark != null) return;
        if (input.was_composing) return reload(a, c);
    }
    const bytes = field.text();
    var committed = bytes;
    var caret = edit.caret;
    var anchor = edit.anchor;
    if (mark) |range| {
        // Windows can commit one candidate and start marking the next in one event.
        committed = std.mem.concat(c.alloc(), u8, &.{ bytes[0..range[0]], bytes[range[1]..] }) catch {
            a.notice = "内存不足，无法提交输入";
            return reload(a, c);
        };
        caret = range[0];
        anchor = caret;
    }
    if (result.changed) {
        if (document.delta(a.text(), committed, 0, .{ .caret = caret, .anchor = anchor })) |change| {
            _ = document.replace(a, change) catch |err| {
                a.notice = document.message(err);
                return reload(a, c);
            };
            a.source_revision = a.target().revision;
        }
    }
    const selection: Selection = .{
        .anchor = @import("zig_kit_note").position.floor(committed, anchor),
        .caret = @import("zig_kit_note").position.floor(committed, caret),
    };
    a.select(selection) catch return reload(a, c);
    a.live.caret = selection.caret;
    a.live.selection.anchor = if (selection.caret == selection.anchor) null else selection.anchor;
    if (mark == null and (caret != selection.caret or anchor != selection.anchor)) {
        field.want_selection = .{ selection.anchor, selection.caret };
        c.changed = true;
    }
}

fn reload(a: *Editor, c: *ui.Context) void {
    a.source_revision = null;
    a.live.composing = false;
    c.changed = true;
}
