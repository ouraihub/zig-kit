//! Adapt editor positions and edit plans to the active document transaction.
const ui = @import("zig_kit_design").native.ui;
const Editor = @import("state.zig").Editor;
const core = @import("zig_kit_note");
const mem = @import("std").mem;
const sel = @import("selection.zig");

pub const Change = struct {
    from: usize,
    to: usize,
    text: []const u8,
    caret: usize,
    anchor: ?usize = null,
};

pub const State = struct {
    field: ui.TextBuffer = .{},
    caret: ?usize = null,
    load: bool = false,
    selection: sel.Selection = .{},
    /// Keep formatted selections rendered until the user explicitly clicks the document.
    preview_only: bool = false,
    pending_preview_click: ?struct { at: usize, deadline: f64 } = null,
    composing: bool = false,
    reveal: bool = false,

    pub fn reset(s: *State) void {
        s.field.deinit();
        s.* = .{};
    }

    pub fn activate(s: *State, at: usize) void {
        s.selection = .{};
        s.preview_only = false;
        s.pending_preview_click = null;
        s.move(at, false);
    }

    pub fn move(s: *State, at: usize, extend: bool) void {
        s.selection.move(s.caret orelse at, extend);
        s.caret = at;
        s.composing = false;
        s.reveal = true;
        s.load = true;
    }
};

pub fn syncPreviewSelection(a: *Editor) void {
    const caret = a.live.caret orelse return;
    const anchor = a.live.selection.anchor orelse caret;
    a.select(.{ .caret = caret, .anchor = anchor }) catch return;
}

pub fn restoreSelection(a: *Editor, selection: core.Selection) void {
    a.live.activate(selection.caret);
    if (selection.anchor != selection.caret) a.live.selection.anchor = selection.anchor;
    if (a.mode != .preview) {
        a.source_field.want_selection = .{ selection.anchor, selection.caret };
    }
}

pub fn historyKey(a: *Editor, c: *ui.Context) void {
    if (a.inputBlocked() or a.formula_dialog.open or a.link_dialog.open or a.diagram_dialog.open) return;
    const field = if (a.mode == .preview) &a.live.field else &a.source_field;
    if (c.focus != 0 and c.focus != field.last_id and !field.want_focus) return;
    const native_op = c.undo_op;
    const redo = c.shortcut(.{ .ctrl = true, .shift = true, .key = 'z' }) or
        c.shortcut(.{ .ctrl = true, .key = 'y' }) or
        c.shortcut(.{ .cmd = true, .shift = true, .key = 'z' }) or
        c.shortcut(.{ .cmd = true, .key = 'y' });
    const undo = !redo and (c.shortcut(.{ .ctrl = true, .key = 'z' }) or
        c.shortcut(.{ .cmd = true, .key = 'z' }));
    if (native_op == .none and !redo and !undo) return;
    c.undo_op = .none;
    if (a.inputComposing(c)) return;
    const doc = a.doc orelse return;
    const selection = (if (redo or native_op == .redo) doc.redo() else doc.undo()) orelse return;
    restoreSelection(a, selection);
    c.changed = true;
    a.changed();
}

pub fn navigate(a: *Editor, start: usize, end: usize) void {
    if (!a.editing or a.live.composing or start > end) return;
    const selection: core.Selection = .{ .anchor = start, .caret = end };
    a.select(selection) catch return;
    restoreSelection(a, selection);
    a.search_current = if (start < end) .{ .start = start, .end = end } else null;
    a.reveal_offset = start;
    if (a.mode != .preview) a.source_field.focus();
}

pub fn insertRange(a: *Editor, from: usize, to: usize, text: []const u8) void {
    if (a.live.composing or !a.editing or from > to or to > a.text().len) return;
    const at = from +| text.len;
    apply(a, .{ .from = from, .to = to, .text = text, .caret = at }) catch |err| {
        a.notice = message(err);
        return;
    };
    navigate(a, at, at);
}

pub fn applyFormat(a: *Editor, from: usize, to: usize, replacement: []const u8, selection_start: usize, selection_end: usize) void {
    if (a.live.composing or !a.editing or a.mode != .preview) return;
    apply(a, .{ .from = from, .to = to, .text = replacement, .caret = selection_end, .anchor = selection_start }) catch |err| {
        a.notice = message(err);
        return;
    };
    a.live.activate(selection_end);
    a.live.selection.anchor = selection_start;
}

pub fn applySource(a: *Editor, from: usize, to: usize, replacement: []const u8, caret: usize) !void {
    try apply(a, .{ .from = from, .to = to, .text = replacement, .caret = caret });
}

pub fn apply(a: *Editor, ch: Change) !void {
    const reload = mem.indexOfScalar(u8, ch.text, '\n') != null or
        (ch.text.len == 0 and ch.to > ch.from and a.live.field.text().len == 0);
    if (a.mode == .preview) syncPreviewSelection(a);
    const after = try replace(a, ch) orelse return;
    a.live.caret = after.caret;
    a.live.selection = .{ .anchor = if (after.anchor != after.caret) after.anchor else null };
    a.live.reveal = true;
    if (a.mode != .preview) restoreSelection(a, after);
    if (reload) a.live.load = true;
}

pub fn replace(a: *Editor, ch: Change) !?core.Selection {
    const doc = a.doc orelse return error.NoDocument;
    const after = try doc.replace(doc.target(), .{ .start = ch.from, .end = ch.to }, ch.text, .{
        .caret = ch.caret,
        .anchor = ch.anchor orelse ch.caret,
    });
    if (after != null) a.changed();
    return after;
}

pub fn delta(old: []const u8, now: []const u8, offset: usize, selection: core.Selection) ?Change {
    const change = core.delta(old, now, selection) orelse return null;
    return .{
        .from = offset + change.range.start,
        .to = offset + change.range.end,
        .text = change.text,
        .caret = offset + change.selection.caret,
        .anchor = offset + change.selection.anchor,
    };
}

pub fn message(err: anyerror) []const u8 {
    return switch (err) {
        error.DocumentTooLarge => "超过 16 MiB，无法修改文档",
        error.InvalidUtf8 => "输入不是有效的 UTF-8",
        error.InvalidRange, error.StaleTarget => "编辑位置已变化，请重试",
        else => "内存不足，无法修改文档",
    };
}
