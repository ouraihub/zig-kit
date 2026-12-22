//! Edit a transient diagram buffer; commit one Markdown change to the active tab.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Editor = @import("state.zig").Editor;
const Palette = @import("zig_kit_design").yoru.Palette;
const Range = @import("zig_kit_note").position.Range;
const edit = @import("zig_kit_note").markdown.diagram_edit;
const view = @import("diagram_view.zig");
const mermaid = @import("zig_kit_diagram").mermaid;
const document = @import("document.zig");

pub const State = struct {
    source: ui.TextBuffer = .{},
    range: Range = .{ .start = 0, .end = 0 },
    tab: u64 = 0,
    revision: u64 = 0,
    // Existing blocks capture the closing fence and the caret after its line.
    closing: ?Closing = null,
    open: bool = false,
    focus_pending: bool = false,
    problem: []const u8 = "",

    pub fn deinit(s: *State) void {
        s.source.deinit();
    }
};

pub const Closing = struct { marker: u8, count: usize, after: usize };

pub fn begin(a: *Editor, range: Range, closing: ?Closing) bool {
    const s = &a.diagram_dialog;
    const doc = a.text();
    if (!a.editing or a.mode != .preview or s.open or a.formula_dialog.open or
        a.link_dialog.open or !range.valid(doc)) return false;
    const initial = if (closing != null) doc[range.start..range.end] else "flowchart TD\n    A[开始] --> B[结束]";
    s.source.set(initial);
    if (!std.mem.eql(u8, s.source.text(), initial)) {
        a.notice = "内存不足，无法打开图表";
        return false;
    }
    s.range = range;
    s.tab = a.key();
    s.revision = a.target().revision;
    s.closing = closing;
    s.open = true;
    s.focus_pending = true;
    s.problem = "";
    return true;
}

fn close(a: *Editor, c: *ui.Context) void {
    a.diagram_dialog.open = false;
    c.focus = 0;
    if (a.editing and a.mode == .preview and a.live.caret != null) a.live.field.focus();
    c.changed = true;
}

fn commit(a: *Editor, c: *ui.Context, s: *State) void {
    const doc = a.text();
    const body = edit.normalize(c.alloc(), s.source.text(), a.stats.crlf) catch {
        s.problem = "内存不足，无法保存图表";
        return;
    };
    const plan = if (s.closing) |closing| blk: {
        if (std.mem.eql(u8, s.source.text(), doc[s.range.start..s.range.end])) return close(a, c);
        if (containsClosing(body, closing.marker, closing.count)) {
            s.problem = "请输入围栏内的内容，不含结束围栏";
            return;
        }
        const suffix = if (body.len != 0 and !std.mem.endsWith(u8, body, "\n")) edit.lineEnding(a.stats.crlf) else "";
        const replacement = std.mem.concat(c.alloc(), u8, &.{ body, suffix }) catch {
            s.problem = "内存不足，无法保存图表";
            return;
        };
        break :blk @import("zig_kit_note").markdown.paragraph_actions.Edit{
            .from = s.range.start,
            .to = s.range.end,
            .text = replacement,
            .start = closing.after - (s.range.end - s.range.start) + replacement.len,
            .end = closing.after - (s.range.end - s.range.start) + replacement.len,
        };
    } else blk: {
        if (containsClosing(body, '`', 3)) {
            s.problem = "请输入围栏内的内容，不含结束围栏";
            return;
        }
        break :blk (edit.insert(c.alloc(), doc, s.range, a.stats.crlf, body) catch {
            s.problem = "无法插入图表，请检查选区";
            return;
        }) orelse {
            s.problem = "无法在此位置插入图表";
            return;
        };
    };
    if (doc.len - (plan.to - plan.from) + plan.text.len > @import("zig_kit_note").Document.max_text_bytes) {
        s.problem = "超过 16 MiB，无法保存图表";
        return;
    }
    document.applySource(a, plan.from, plan.to, plan.text, plan.start) catch {
        s.problem = "内存不足，无法保存图表";
        return;
    };
    a.live.activate(plan.start);
    close(a, c);
}

fn containsClosing(body: []const u8, marker: u8, count: usize) bool {
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len >= count and std.mem.allEqual(u8, line, marker)) return true;
    }
    return false;
}

pub fn draw(a: *Editor, c: *ui.Context, p: *const Palette) void {
    const s = &a.diagram_dialog;
    if (!s.open) return;
    if (!a.editing or a.mode != .preview or a.key() != s.tab or a.target().revision != s.revision) {
        a.notice = "文档已变化，请重新打开图表";
        return close(a, c);
    }
    const composing = a.inputComposing(c);
    const cancel_op = c.input.ops.len == 1 and c.input.ops[0] == .command and
        c.input.ops[0].command == .cancel;
    if (!composing and (c.shortcut(.{ .key = ui.Shortcut.escape }) or
        c.input.key == .escape or cancel_op))
    {
        c.input.key = null;
        c.input.ops = &.{};
        return close(a, c);
    }
    const confirm = !composing and c.shortcut(.{ .ctrl = true, .key = ui.Shortcut.enter });
    const backdrop = ui.div(c).fixed().size(c.size.w, c.size.h).layer(20).occlude().bg(p.ink.alpha(0.20));
    backdrop.end();
    const width = @max(0, @min(720, c.size.w - 32));
    const height = @max(0, @min(530, c.size.h - 32));
    const panel = ui.div(c).fixed().offset((c.size.w - width) / 2, (c.size.h - height) / 2)
        .size(width, height).column().p(14).gap(8).rounded(12).border(p.hairline)
        .bg(p.paper_raised).layer(22).occlude().clip();
    defer panel.end();
    ui.text(c, "Mermaid 流程图", .{ .size = 15, .weight = .bold, .color = p.ink });
    {
        const field = ui.div(c).wFull().h(140).clip().scrollY();
        defer field.end();
        ui.key(c, "diagram-source");
        // In a diagram, plain Return inserts a newline rather than submitting.
        const shift = c.input.shift;
        if (confirm) {
            c.input.key = null;
            c.input.ops = &.{};
        } else if (!composing and (c.input.key == .enter or
            (c.input.ops.len == 1 and c.input.ops[0] == .command and
                c.input.ops[0].command == .insert_newline))) c.input.shift = true;
        defer c.input.shift = shift;
        if (s.focus_pending) {
            s.source.focus();
            s.focus_pending = false;
        }
        const result = ui.textField(c, &s.source, .{
            .label = "Mermaid 源码",
            .placeholder = "flowchart TD",
            .width = .fill,
            .multiline = true,
            .mono = true,
            .size = 14,
            .max_lines = 7,
        });
        if (result.changed) s.problem = "";
    }
    {
        const preview = ui.div(c).wFull().grow().center().rounded(8).bg(p.paper).clip();
        defer preview.end();
        if (mermaid.parse(c.alloc(), s.source.text())) |graph| {
            view.draw(c, p, graph, width - 44, height - 253) catch {
                ui.text(c, "内存不足，无法预览图表", .{ .color = p.caution });
            };
        } else {
            ui.text(c, "无法预览：仅支持 Mermaid 流程图子集，仍可保留源码", .{
                .size = 12,
                .color = p.caution,
                .wrap = true,
            });
        }
    }
    const footer = ui.div(c).row().wFull().h(34).gap(8).itemsCenter();
    defer footer.end();
    ui.text(c, if (s.problem.len != 0) s.problem else "Ctrl+Enter 确认 · Esc 取消", .{
        .size = 12,
        .color = if (s.problem.len != 0) p.caution else p.ink_soft,
    });
    ui.spacer(c);
    if (button(c, p, "取消图表", false) and !a.inputComposing(c)) return close(a, c);
    if ((button(c, p, if (s.closing != null) "保存图表" else "确认插入图表", true) or confirm) and
        !a.inputComposing(c)) commit(a, c, s);
}

fn button(c: *ui.Context, p: *const Palette, label: []const u8, primary: bool) bool {
    ui.key(c, label);
    const box = ui.div(c).h(30).px(10).center().rounded(6).border(p.hairline).control();
    defer box.end();
    const hit = box.interaction();
    ui.access.describe(c, box.index, .{ .role = .button, .label = label });
    if (primary or hit.hovered) _ = box.bg(if (primary) p.accent else p.chrome_hover);
    ui.text(c, label, .{ .size = 13, .color = if (primary) p.accent_ink else p.ink });
    return hit.clicked;
}
