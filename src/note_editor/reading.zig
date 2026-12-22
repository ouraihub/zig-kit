//! Single and split reading panes share block layout and byte offsets into the draft.
const std = @import("std");
const design = @import("zig_kit_design");
const ui = design.native.ui;
const Palette = @import("zig_kit_design").yoru.Palette;
const code = @import("code.zig");
const live = @import("live.zig");
const Frame = live.Frame;
const inline_layout = @import("inline_layout.zig");
const blocks = @import("zig_kit_note").markdown.blocks;
const tables = @import("zig_kit_note").markdown.table;
const icons = @import("icons.zig");
const Kind = enum { start, heading, paragraph, bullet, task, quote, fence, formula, table };

fn gap(prev: Kind, next: Kind, blank: bool) f32 {
    if (prev == .start) return 0;
    if (next == .heading) return 38;
    if (prev == .heading) return 10;
    if (next == .table) return 18;
    if (prev == .bullet and next == .bullet and !blank) return 5;
    if (prev == .quote and next == .quote and !blank) return 0;
    if (prev == .paragraph and next == .paragraph and !blank) return 0;
    return 16;
}

const TableBar = @import("table_toolbar.zig").State;
const Page = struct {
    c: *ui.Context,
    p: *const Palette,
    frame: *Frame,
    table_bar: ?*TableBar,
    width: f32,

    fn heading(self: *Page, s: []const u8, level: usize, first: bool) void {
        const sizes = [_]f32{ 31.5, 24, 21, 18, 16, 15 };
        const start = self.frame.offset(s);
        if (self.frame.a.reveal_offset) |at| if (at >= start and at <= start + s.len) {
            ui.setScrollOffset(self.c, self.frame.scroll_id, .y, @max(0, @as(f32, @floatFromInt(at - start)) * 24));
            self.frame.a.reveal_offset = null;
        };
        const size = sizes[level - 1];
        const h: f32 = if (level == 1) 42 else if (level == 2) 32 else 28;
        const box = ui.div(self.c).wFull().offset(0, if (level == 1) -1.5 else 0);
        defer box.end();
        if (first) {
            const badge = ui.div(self.c).absolute().offset(-25, (h - 16) / 2).h(16).justifyCenter();
            ui.text(self.c, self.c.print("H{d}", .{level}), .{ .size = 11, .color = self.p.ink_faint, .weight = .semibold });
            badge.end();
        }
        const style: ui.TextStyle = .{ .weight = .bold, .size = size, .color = self.p.ink, .line_height = h, .family = "Microsoft YaHei" };
        inline_layout.inlineText(self.frame, box, s, .heading, style, self.width);
    }

    fn prose(self: *Page, s: []const u8, kind: Kind, task: ?blocks.Task) void {
        const c = self.c;
        const p = self.p;
        const quote = kind == .quote;
        const bullet = kind == .bullet;
        const row = ui.div(c).row().wFull().itemsStretch();
        defer row.end();
        if (quote) {
            ui.div(c).w(3).bg(p.accent.mix(p.ink_soft, 0.27).alpha(0.52)).end();
            ui.div(c).w(18).end();
        } else if (bullet) {
            const marker = ui.div(c).w(25).pt(11).pl(7);
            ui.div(c).size(6, 6).rounded(3).bg(p.accent.alpha(0.85)).end();
            marker.end();
        } else if (task) |check| {
            const marker = ui.div(c).w(35).h(28).itemsCenter().pl(4);
            const checked = check.checked;
            const box = ui.div(c).size(17, 17).center().offset(0, 6).rounded(5).border(if (checked) p.accent else p.hairline_strong).control();
            const hit = box.interaction();
            ui.access.describe(c, box.index, .{ .role = .button, .label = if (checked) "已完成任务" else "标记任务完成", .selected = checked });
            if (hit.clicked and !self.frame.a.inputComposing(c)) {
                const at = check.marker;
                self.frame.task_toggle = .{
                    .from = at,
                    .to = at + 1,
                    .text = if (checked) " " else "x",
                    .caret = self.frame.a.live.caret orelse at + 1,
                };
            }
            if (checked) {
                _ = box.bg(p.accent);
                icons.draw(c, "ink-check", p.paper, 12);
            }
            box.end();
            marker.end();
        }
        const body = ui.div(c).grow();
        defer body.end();
        const serif = std.mem.eql(u8, p.id, "letter") or std.mem.eql(u8, p.id, "lamplight");
        const style: ui.TextStyle = .{
            .size = 16,
            .line_height = if (quote) 31 else 28,
            .color = if (quote) p.ink_soft else p.ink,
            .family = if (serif) "Georgia, SimSun" else "Microsoft YaHei",
        };
        const marker_width: f32 = if (quote) 21 else if (bullet) 25 else if (task != null) 35 else 0;
        const role: live.Role = if (quote) .quote else if (bullet or task != null) .bullet else .paragraph;
        inline_layout.inlineText(self.frame, body, s, role, style, self.width - marker_width);
    }

    fn fence(self: *Page, token: blocks.Fence) void {
        const frame = self.frame;
        const doc = frame.a.text();
        const c = self.c;
        const colors = frame.a.codeColors(frame.p);
        const box = ui.div(c).wFull().rounded(10).clip().bg(colors.bg);
        defer box.end();
        const opening = bytes(doc, token.opening);
        const lang = bytes(doc, token.language);
        {
            const header = ui.div(c).row().wFull().h(32).px(10).itemsCenter().gap(8);
            defer header.end();
            ui.spacer(c);
            ui.key(c, "code-language-button");
            const button = ui.div(c).row().size(112, 24).px(8).itemsCenter().rounded(6).control();
            defer button.end();
            const hit = button.interaction();
            ui.access.describe(c, button.index, .{ .role = .button, .label = "选择代码语言" });
            if (hit.hovered) _ = button.bg(self.p.chrome_hover);
            ui.text(c, if (lang.len == 0) "语言" else lang, .{ .size = 11, .color = colors.faint });
            if (hit.clicked) @import("language_menu.zig").open(frame.a, c, token.opening.start + 3, c.rects.get(button.id()) orelse .{});
            ui.key(c, "code-copy-button");
            const copy = ui.div(c).h(24).px(7).itemsCenter().rounded(5).control();
            defer copy.end();
            const copy_hit = copy.interaction();
            ui.access.describe(c, copy.index, .{ .role = .button, .label = "复制代码" });
            if (copy_hit.hovered) _ = copy.bg(self.p.chrome_hover);
            ui.text(c, "复制", .{ .size = 11, .color = colors.faint });
            if (copy_hit.clicked) if (token.copy) |range| {
                c.clipboard.write(c.clipboard.ctx, bytes(doc, range));
                c.copy_done = true;
            };
        }
        const content = ui.div(c).column().wFull().px(14).py(8);
        defer content.end();
        // Only a fence still being typed needs a field for the language suffix.
        if (frame.here(opening) and token.closing == null) {
            const label = ui.div(c).wFull();
            _ = frame.field(label, opening, .opening, .{
                .size = 14,
                .line_height = 23,
                .mono = true,
                .color = colors.faint,
            });
            label.end();
        }
        const closing = token.closing;
        const rows = token.rows orelse if (token.virtual_row) blocks.Range{
            .start = closing.?.start,
            .end = closing.?.start,
        } else return;
        if (token.virtual_row and frame.here(bytes(doc, closing.?))) frame.nearest = rows.start;
        var lines = blocks.Lines.init(doc, rows);
        var n: usize = 0;
        while (lines.next()) |range| {
            n += 1;
            const row = ui.div(c).wFull();
            defer row.end();
            code.line(c, &colors, n, lang, bytes(doc, range), frame);
        }
        if (token.virtual_row) {
            // Adjacent fences have a virtual first row. Materialize its EOL only on input.
            if (frame.change) |*edit| {
                if (edit.from == rows.end and edit.to == rows.end and edit.text.len != 0) {
                    const eol: []const u8 = if (frame.a.stats.crlf) "\r\n" else "\n";
                    edit.text = c.print("{s}{s}", .{ edit.text, eol });
                }
            }
        } else if (closing) |line| {
            if (frame.here(bytes(doc, line))) frame.nearest = rows.end;
        }
    }

    fn formula(self: *Page, block: blocks.Block, token: blocks.Formula) void {
        const frame = self.frame;
        const a = frame.a;
        const doc = a.text();
        const body = bytes(doc, block.content);
        const c = self.c;
        const tail = doc[doc.len..];
        defer if (token.closing != null and block.after == null and frame.here(tail)) self.blockTail(tail);
        const box = ui.div(c).wFull().h(58).rounded(9);
        defer box.end();
        if (token.closing != null and a.mode == .preview) {
            const hit = box.control().interaction();
            ui.access.describe(c, box.index, .{ .role = .button, .label = "编辑公式块" });
            if (hit.hovered) _ = box.bg(self.p.accent.alpha(0.06));
            if (hit.clicked and !a.formula_dialog.open and !a.inputComposing(c)) {
                @import("formula_dialog.zig").beginBlockEdit(a, box.id(), token.edit.start, token.edit.end);
                frame.formula_clicked = true;
            }
            if (a.formula_dialog.open and a.formula_dialog.block_id == box.id()) return;
        }
        if (body.len == 0) {
            ui.text(self.c, "空公式块", .{ .size = 13, .color = self.p.ink_faint });
            return;
        }
        var layout: @import("zig_kit_math").Layout = .{};
        design.math_native.layout(self.c, &layout, body) catch |err| {
            ui.text(self.c, @errorName(err), .{ .size = 12, .color = self.p.caution });
            return;
        };
        design.math_native.draw(&layout, self.c, self.p.ink, @max(0, self.width), 58);
    }

    // A final rendered block has no following line. Insert its EOL on first input.
    fn blockTail(self: *Page, tail: []const u8) void {
        const frame = self.frame;
        ui.div(self.c).h(gap(.formula, .paragraph, false)).end();
        self.prose(tail, .paragraph, null);
        const edit = if (frame.change) |*change| change else return;
        if (edit.from != frame.offset(tail) or edit.text.len == 0 or
            std.mem.startsWith(u8, edit.text, "\n") or std.mem.startsWith(u8, edit.text, "\r\n")) return;
        const eol: []const u8 = if (frame.a.stats.crlf) "\r\n" else "\n";
        edit.text = std.mem.concat(self.c.alloc(), u8, &.{ eol, edit.text }) catch {
            frame.change = null;
            frame.a.live.load = true;
            frame.a.notice = "内存不足，无法在此处输入";
            return;
        };
        edit.caret += eol.len;
        if (edit.anchor) |anchor| edit.anchor = anchor + eol.len;
    }

    fn table(self: *Page, doc: []const u8, block: blocks.Block, token: blocks.Table) void {
        const c = self.c;
        const p = self.p;
        const count = token.columns;
        const cols: f32 = @floatFromInt(count);
        const tw = @min(self.width, cols * 87 + 1);
        const pad = @min(13, tw / cols / 6);
        const grid = p.hairline_strong;
        const cell_width = (tw - (cols - 1)) / cols;
        const box = ui.div(c).column().w(tw);
        defer box.end();
        const from = token.header.start;
        if (self.table_bar) |bar| bar.attach(from, box.id());
        const content = ui.div(c).column().wFull().rounded(8).clip();
        const separator = bytes(doc, token.divider);
        var lines = blocks.Lines.init(doc, block.source);
        while (lines.next()) |range| {
            if (range.start == token.divider.start) continue;
            const first = range.start == from;
            if (!first) ui.div(c).wFull().h(1).bg(grid).end();
            const row = ui.div(c).row().wFull().itemsStretch();
            if (first) _ = row.bg(if (p.dark) p.paper.mix(p.paper_raised, 0.35) else p.paper.mix(p.hairline_strong, 0.22));
            var cells = tables.cells(bytes(doc, range));
            var alignments = tables.cells(separator);
            for (0..count) |i| {
                if (i != 0) ui.div(c).w(1).bg(grid).end();
                const cell = ui.div(c).w(cell_width).px(pad).py(9).justifyCenter();
                defer cell.end();
                const value = std.mem.trim(u8, cells.next().?, tables.padding);
                const style: ui.TextStyle = .{
                    .weight = if (first) .bold else .regular,
                    .size = 15,
                    .line_height = 24,
                    .color = p.ink,
                    .family = "Microsoft YaHei",
                    .text_align = switch (tables.alignment(alignments.next().?).?) {
                        .default, .left => .start,
                        .center => .center,
                        .right => .end,
                    },
                };
                if (self.table_bar) |bar| {
                    bar.doubleClick(self.frame, box, from, cell, value, style);
                }
                inline_layout.inlineText(self.frame, cell, value, .cell, style, cell_width - 2 * pad);
            }
            row.end();
        }
        content.end();
        // Paint the outline last so the header fill cannot cover the top edge.
        ui.div(c).absolute().sizeFull().rounded(8).border(grid).end();
    }
};

fn bytes(source: []const u8, range: blocks.Range) []const u8 {
    return source[range.start..range.end];
}

pub fn draw(frame: *Frame, width: f32, table_bar: ?*TableBar) void {
    const c = frame.c;
    const text = frame.a.text();
    var page = Page{ .c = c, .p = frame.p, .frame = frame, .table_bar = table_bar, .width = width };
    var scanner = blocks.Scanner.init(text);
    var prev: Kind = .start;
    var blank = false;
    if (text.len == 0) {
        const style: ui.TextStyle = .{ .size = 16, .line_height = 28, .color = frame.p.ink };
        const box = ui.div(c).wFull();
        defer box.end();
        _ = frame.field(box, "", .paragraph, style);
    }
    while (scanner.next()) |block| {
        const s = bytes(text, block.content);
        if (block.kind == .blank and !frame.here(s)) {
            // A leading newline must move the first editable line down, too.
            if (prev == .start and block.after != null) ui.div(c).h(28).end();
            blank = true;
            continue;
        }
        const kind: Kind = switch (block.kind) {
            .heading => .heading,
            .code, .mermaid => .fence,
            .formula => .formula,
            .table => |token| if (@as(f32, @floatFromInt(token.columns)) * 26 > width) .paragraph else .table,
            .quote => .quote,
            .task => .task,
            .bullet => .bullet,
            .paragraph, .blank => .paragraph,
        };
        const margin = gap(prev, kind, blank);
        if (margin != 0) ui.div(c).h(margin).end();
        switch (block.kind) {
            .heading => |level| page.heading(s, level, prev == .start),
            .code => |token| page.fence(token),
            .mermaid => |token| {
                @import("diagram_block.zig").draw(frame, block, token, width);
                const tail = text[text.len..];
                if (block.after == null and frame.here(tail)) page.blockTail(tail);
            },
            .formula => |token| page.formula(block, token),
            .table => |token| if (kind == .table) {
                page.table(text, block, token);
            } else {
                var lines = blocks.Lines.init(text, block.source);
                while (lines.next()) |range| page.prose(bytes(text, range), .paragraph, null);
            },
            .task => |token| page.prose(s, kind, token),
            .paragraph, .blank, .bullet, .quote => page.prose(s, kind, null),
        }
        prev = kind;
        blank = false;
    }
}
