//! Zig Ink adapter: locate the active table and commit one document edit.
const std = @import("std");
const Editor = @import("state.zig").Editor;
const ui = @import("zig_kit_design").native.ui;
const table = @import("zig_kit_note").markdown.table_actions;
const paragraph = @import("zig_kit_note").markdown.paragraph_actions;
const Range = @import("position.zig").Range;
const max_bytes = @import("zig_kit_note").Document.max_text_bytes;
const allocator = std.heap.c_allocator;

pub fn kindFor(cmd: @import("commands.zig").Command) ?table.Kind {
    return switch (cmd) {
        .row_above => .row_above,
        .row_below => .row_below,
        .column_before => .column_before,
        .column_after => .column_after,
        .row_up => .row_up,
        .row_down => .row_down,
        .column_left => .column_left,
        .column_right => .column_right,
        .transpose => .transpose,
        .align_left => .align_left,
        .align_center => .align_center,
        .align_right => .align_right,
        .delete_row => .delete_row,
        .delete_column => .delete_column,
        .copy_table => .copy,
        .delete_table => .delete_table,
        else => null,
    };
}

/// Borrowed target; invalidated by the next document edit or tab switch.
pub fn current(a: *const Editor) ?table.Table {
    if (!a.editing or a.mode != .preview or a.live.composing or a.live.selection.drag != null) return null;
    const caret = a.live.caret orelse return null;
    const doc = a.text();
    const target = table.locate(doc, caret) orelse return null;
    if (a.live.selection.range(caret)) |range| {
        if (range.start < target.from or range.end > target.to) return null;
    }
    return target;
}

pub fn enabled(a: *const Editor, kind: table.Kind) bool {
    return if (current(a)) |target| target.enabled(kind) else false;
}

pub fn execute(a: *Editor, c: *ui.Context, kind: table.Kind) void {
    if (a.inputComposing(c)) return;
    const target = current(a) orelse return;
    if (!target.enabled(kind)) return;
    if (kind == .copy) {
        @import("selection.zig").copy(c, a.text()[target.from..target.to]);
        return;
    }
    const edit = target.plan(allocator, kind) catch {
        a.notice = "无法修改表格：内存不足或表格超出限制";
        return;
    } orelse return;
    defer allocator.free(edit.text);
    apply(a, edit);
}

pub fn insert(a: *Editor, range: Range, columns: usize, rows: usize) void {
    const edit = paragraph.tablePlan(allocator, a.text(), range.start, range.end, a.stats.crlf, columns, rows -| 1) catch |err| {
        a.notice = switch (err) {
            error.InvalidRange => "文档已变化，请重新插入表格",
            error.InvalidTableSize => "表格行列数超出范围",
            else => "内存不足，无法插入表格",
        };
        return;
    } orelse return;
    defer allocator.free(edit.text);
    apply(a, edit);
}

fn apply(a: *Editor, edit: paragraph.Edit) void {
    if (a.text().len - (edit.to - edit.from) + edit.text.len > max_bytes) {
        a.notice = "超过 16 MiB，无法修改表格";
        return;
    }
    @import("document.zig").apply(a, .{ .from = edit.from, .to = edit.to, .text = edit.text, .caret = edit.end }) catch {
        a.notice = "内存不足，无法修改表格";
        return;
    };
    a.live.activate(edit.end);
    if (edit.start < edit.end) a.live.selection.anchor = edit.start;
}
