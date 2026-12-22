//! Shared note editor commands and shortcuts.
const std = @import("std");
const note = @import("zig_kit_note");
const ui = @import("zig_kit_design").native.ui;
const native = @import("zig_kit_design").native;
const Editor = @import("state.zig").Editor;
const formatting = @import("toolbar.zig");
const paragraph_actions = note.markdown.paragraph_actions;
const live = @import("document.zig");
const Range = note.Range;
const tables = @import("table_commands.zig");
const picker = @import("table_picker.zig");

pub const Command = enum {
    undo,
    redo,
    cut,
    copy,
    paste,
    select_all,
    source,
    split,
    bold,
    italic,
    underline,
    math,
    subscript,
    superscript,
    comment,
    strike,
    code,
    highlight,
    clear,
    image,
    link,
    paragraph,
    heading1,
    heading2,
    heading3,
    heading4,
    heading5,
    heading6,
    promote,
    demote,
    table,
    row_above,
    row_below,
    column_before,
    column_after,
    row_up,
    row_down,
    column_left,
    column_right,
    transpose,
    align_left,
    align_center,
    align_right,
    delete_row,
    delete_column,
    copy_table,
    delete_table,
    fence,
    quote,
    ordered,
    bullet,
    task,
    toggle_task,
    rule,
    formula,
    mermaid,
    indent,
    outdent,
    above,
    below,
    footnote,
    toc,
    front_matter,
    html,
    note,
    tip,
    important,
    warning,
    caution,
};

pub fn shortcut(cmd: Command) []const u8 {
    return switch (cmd) {
        .undo => "Ctrl+Z",
        .redo => "Ctrl+Shift+Z",
        .cut => "Ctrl+X",
        .copy => "Ctrl+C",
        .paste => "Ctrl+V",
        .select_all => "Ctrl+A",
        .source => "Ctrl+/",
        .split => "Ctrl+Alt+/",
        .bold => "Ctrl+B",
        .italic => "Ctrl+I",
        .underline => "Ctrl+U",
        .math => "Ctrl+M",
        .strike => "Ctrl+Shift+`",
        .code => "Ctrl+`",
        .highlight => "Ctrl+Shift+H",
        .clear => "Ctrl+\\",
        .image => "Ctrl+Shift+I",
        .link => "Ctrl+K",
        .paragraph => "Ctrl+0",
        .heading1 => "Ctrl+1",
        .heading2 => "Ctrl+2",
        .heading3 => "Ctrl+3",
        .heading4 => "Ctrl+4",
        .heading5 => "Ctrl+5",
        .heading6 => "Ctrl+6",
        .promote => "Ctrl+=",
        .demote => "Ctrl+-",
        .table => "Ctrl+Alt+T",
        .fence => "Ctrl+Alt+C",
        .quote => "Ctrl+Alt+Q",
        .ordered => "Ctrl+Alt+O",
        .bullet => "Ctrl+Alt+U",
        .task => "Ctrl+Alt+X",
        .rule => "Ctrl+Alt+-",
        .formula => "Ctrl+Alt+B",
        .indent => "Ctrl+]",
        .outdent => "Ctrl+[",
        .subscript, .superscript, .comment => "",
        .toggle_task, .mermaid, .above, .below, .footnote, .toc, .front_matter, .html, .note, .tip, .important, .warning, .caution => "",
        .row_above, .row_below, .column_before, .column_after, .row_up, .row_down, .column_left, .column_right, .transpose, .align_left, .align_center, .align_right, .delete_row, .delete_column, .copy_table, .delete_table => "",
    };
}

fn formatKind(cmd: Command) ?formatting.Kind {
    return switch (cmd) {
        .bold => .bold,
        .italic => .italic,
        .underline => .underline,
        .subscript => .subscript,
        .superscript => .superscript,
        .comment => .comment,
        .strike => .strike,
        .code => .code,
        .highlight => .highlight,
        .clear => .clear,
        .image => .image,
        .link => .link,
        else => null,
    };
}

fn paragraphKind(cmd: Command) ?paragraph_actions.Kind {
    return switch (cmd) {
        .paragraph => .paragraph,
        .heading1 => .heading1,
        .heading2 => .heading2,
        .heading3 => .heading3,
        .heading4 => .heading4,
        .heading5 => .heading5,
        .heading6 => .heading6,
        .promote => .promote,
        .demote => .demote,
        .fence => .fence,
        .quote => .quote,
        .ordered => .ordered,
        .bullet => .bullet,
        .task => .task,
        .toggle_task => .toggle_task,
        .rule => .rule,
        .formula => .formula,
        .mermaid => .mermaid,
        .indent => .indent,
        .outdent => .outdent,
        .above => .above,
        .below => .below,
        .footnote => .footnote,
        .toc => .toc,
        .front_matter => .front_matter,
        .html => .html,
        .note => .note,
        .tip => .tip,
        .important => .important,
        .warning => .warning,
        .caution => .caution,
        else => null,
    };
}

fn paragraphRange(a: *const Editor) ?Range {
    if (!a.editing or a.mode != .preview or a.live.composing or a.live.selection.drag != null) return null;
    const at = @min(a.live.caret orelse 0, a.text().len);
    // The planner expands these offsets to the affected paragraph boundaries
    // and checks for fenced code without moving the original caret or selection.
    return a.live.selection.range(at) orelse .{ .start = at, .end = at };
}

fn applyParagraph(a: *Editor, kind: paragraph_actions.Kind) void {
    const range = paragraphRange(a) orelse return;
    const doc = a.text();
    const allocator = std.heap.c_allocator;
    const edit = paragraph_actions.plan(allocator, doc, range.start, range.end, kind, a.stats.crlf) catch |err| {
        a.notice = if (err == error.InvalidRange) "选区已变化，请重新选择" else "内存不足，无法修改段落";
        return;
    } orelse return;
    defer allocator.free(edit.text);
    if (doc.len - (edit.to - edit.from) + edit.text.len > note.Document.max_text_bytes) {
        a.notice = "超过 16 MiB，无法修改段落";
        return;
    }
    live.apply(a, .{ .from = edit.from, .to = edit.to, .text = edit.text, .caret = edit.end }) catch {
        a.notice = "内存不足，无法修改段落";
        return;
    };
    a.live.activate(edit.end);
    if (edit.start < edit.end) a.live.selection.anchor = edit.start;
}

pub fn enabled(a: *const Editor, cmd: Command) bool {
    if (cmd == .link or cmd == .image) return a.editing and a.mode == .preview;
    if (cmd == .math) {
        const range = formatting.editorRange(a) orelse return false;
        return !a.formula_dialog.open and (range.start == range.end or formatting.canFormat(a, .math));
    }
    if (formatKind(cmd)) |kind| return formatting.canFormat(a, kind);
    if (tables.kindFor(cmd)) |kind| return tables.enabled(a, kind);
    if (cmd == .table) {
        const range = paragraphRange(a) orelse return false;
        return paragraph_actions.enabled(a.text(), range.start, range.end, .table);
    }
    if (paragraphKind(cmd)) |kind| {
        const range = paragraphRange(a) orelse return false;
        return paragraph_actions.enabled(a.text(), range.start, range.end, kind);
    }
    return a.editing;
}

pub fn execute(a: *Editor, c: *ui.Context, cmd: Command) void {
    if (a.inputComposing(c) or !enabled(a, cmd)) return;
    c.changed = true;
    if (cmd == .math) {
        const range = formatting.editorRange(a) orelse return;
        @import("formula_dialog.zig").beginInline(a, c, range);
        return;
    }
    if (cmd == .link or cmd == .image) {
        @import("link_dialog.zig").begin(a, if (cmd == .image) .image else .link);
        return;
    }
    if (formatKind(cmd)) |kind| {
        formatting.formatSelection(a, c, kind);
        a.focus(c);
        return;
    }
    if (cmd == .formula) {
        @import("formula_dialog.zig").begin(a);
        c.focus = 0;
        c.changed = true;
        return;
    }
    if (cmd == .mermaid) {
        const range = paragraphRange(a) orelse return;
        if (@import("diagram_dialog.zig").begin(a, range, null)) c.focus = 0;
        return;
    }
    if (paragraphKind(cmd)) |kind| {
        applyParagraph(a, kind);
        a.focus(c);
        return;
    }
    if (tables.kindFor(cmd)) |kind| {
        tables.execute(a, c, kind);
        a.focus(c);
        return;
    }
    switch (cmd) {
        .table => {
            a.table_result = .none;
            picker.reset(&a.table_picker);
            c.focus = 0;
            a.table_at = .{
                .range = paragraphRange(a).?,
                .target = a.target(),
            };
        },
        .source => a.toggle(.preview),
        .split => a.toggle(.split),
        .undo, .redo => {
            a.focus(c);
            c.undo_op = if (cmd == .undo) .undo else .redo;
        },
        .cut, .copy, .select_all => {
            a.focus(c);
            c.input.ops_field = 0;
            c.input.ops = switch (cmd) {
                .cut => &.{.{ .command = .cut }},
                .copy => &.{.{ .command = .copy }},
                .select_all => &.{.{ .command = .select_all }},
                else => unreachable,
            };
        },
        .paste => {
            const text = (native.clipboard.readText(c.alloc()) catch {
                a.notice = "无法读取剪贴板";
                return;
            }) orelse return;
            if (text.len == 0) return;
            a.focus(c);
            const op = c.alloc().create([1]ui.TextOp) catch {
                a.notice = "内存不足，无法粘贴";
                return;
            };
            op[0] = .{ .insert = text };
            c.input.ops_field = 0;
            c.input.ops = op;
            c.paste_op = true;
        },
        .link, .image, .bold, .italic, .underline, .math, .subscript, .superscript, .comment, .strike, .code, .highlight, .clear => unreachable,
        .paragraph, .heading1, .heading2, .heading3, .heading4, .heading5, .heading6, .promote, .demote, .fence, .quote, .ordered, .bullet, .task, .toggle_task, .rule, .formula, .mermaid, .indent, .outdent, .above, .below, .footnote, .toc, .front_matter, .html, .note, .tip, .important, .warning, .caution => unreachable,
        .row_above, .row_below, .column_before, .column_after, .row_up, .row_down, .column_left, .column_right, .transpose, .align_left, .align_center, .align_right, .delete_row, .delete_column, .copy_table, .delete_table => unreachable,
    }
}

pub fn drawTablePicker(a: *Editor, c: *ui.Context, p: *const @import("zig_kit_design").yoru.Palette) void {
    if (a.table_at == null) return;
    a.table_result = picker.draw(&a.table_picker, c, p);
    if (a.table_result != .none) c.changed = true;
}

pub fn finishTablePicker(a: *Editor, c: *ui.Context) void {
    if (a.table_at == null) return;
    switch (a.table_result) {
        .none => {},
        .cancel => {
            a.table_at = null;
            a.table_result = .none;
            a.focus(c);
            c.changed = true;
        },
        .insert => |size| {
            const target = a.table_at.?;
            a.table_at = null;
            a.table_result = .none;
            c.changed = true;
            if (!a.editing or a.mode != .preview or !std.meta.eql(a.target().identity, target.target.identity) or a.target().revision != target.target.revision) {
                a.notice = "文档已变化，请重新插入表格";
                return;
            }
            tables.insert(a, target.range, size.columns, size.rows);
            a.focus(c);
        },
    }
}

pub fn handleShortcut(a: *Editor, c: *ui.Context) void {
    if (a.inputComposing(c) or a.popupOpen() or c.input.shortcut == null) return;
    for (std.enums.values(Command)) |cmd| {
        switch (cmd) {
            .undo, .redo, .cut, .copy, .paste, .select_all => continue,
            else => {},
        }
        const key = shortcut(cmd);
        if (key.len == 0) continue;
        if (cmd != .source and cmd != .split and (c.focus == 0 or c.focus != a.live.field.last_id)) continue;
        if (c.shortcut(ui.Shortcut.parse(key).?)) {
            execute(a, c, cmd);
            return;
        }
    }
}
