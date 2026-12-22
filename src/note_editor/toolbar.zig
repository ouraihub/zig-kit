//! Inline format commands and the selection toolbar.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Editor = @import("state.zig").Editor;
const Palette = @import("zig_kit_design").yoru.Palette;
const document = @import("document.zig");
const pos = @import("position.zig");
const Range = pos.Range;
const md = @import("zig_kit_note").markdown.inline_markup;
const mem = std.mem;
const link_dialog = @import("link_dialog.zig");
const icons = @import("icons.zig");

pub const Kind = enum { bold, italic, strike, code, highlight, underline, math, subscript, superscript, comment, clear, image, link };

fn markFor(kind: Kind) ?md.Mark {
    return switch (kind) {
        .bold => .bold,
        .italic => .italic,
        .strike => .strike,
        .code => .code,
        .highlight => .highlight,
        .underline => .underline,
        .math => .math,
        .subscript => .subscript,
        .superscript => .superscript,
        .comment => .comment,
        .image => .image,
        .link => .link,
        .clear => null,
    };
}

const SelectionEdit = struct { text: []const u8, start: usize, end: usize };
const Plan = struct {
    range: Range,
    unwrap: ?Range = null,
    keep_emphasis: usize = 0,
};

fn containsMark(m: md.Match, wanted: ?md.Mark) bool {
    return m.mark == wanted or (m.mark == .both and (wanted == .bold or wanted == .italic));
}

/// Allow expansion only over actual matching delimiters, not characters from
/// separate runs, escapes, URLs, or code literals next to the selection.
fn planLine(s: []const u8, r: Range, kind: Kind, depth: usize) ?Plan {
    var i: usize = 0;
    while (i < r.end or (r.start == r.end and i < s.len and i <= r.start)) {
        if (md.escape(s, i)) {
            if (r.start == i + 1 or r.end == i + 1) return null;
            i += 2;
            continue;
        }
        if (md.match(s, i)) |m| {
            if (r.start >= m.end or r.end <= m.start) {
                i = m.end;
                continue;
            }
            const whole = r.start <= m.start and r.end >= m.end;
            const in_body = r.start >= m.body_start and r.end <= m.body_end;
            const exact = (r.start == m.start or r.start == m.body_start) and
                (r.end == m.end or r.end == m.body_end);
            if (kind == .clear and m.mark.isStyle() and (exact or
                (in_body and clearsWholeBody(s, m, r, depth))))
            {
                return .{ .range = .{ .start = m.start, .end = m.end } };
            }
            if (exact and containsMark(m, markFor(kind)) and kind != .image and kind != .link) {
                return .{
                    .range = .{ .start = m.start, .end = m.end },
                    .unwrap = .{ .start = m.body_start, .end = m.body_end },
                    .keep_emphasis = if (m.mark != .both) 0 else if (kind == .italic) 2 else 1,
                };
            }
            if (!whole) {
                if (!in_body or !m.nested() or depth == md.max_nesting or
                    containsMark(m, markFor(kind)) or
                    (m.mark == .link and (kind == .image or kind == .link))) return null;
                var inner = planLine(s[m.body_start..m.body_end], .{
                    .start = r.start - m.body_start,
                    .end = r.end - m.body_start,
                }, kind, depth + 1) orelse return null;
                inner.range.start += m.body_start;
                inner.range.end += m.body_start;
                if (inner.unwrap) |*body| {
                    body.start += m.body_start;
                    body.end += m.body_start;
                }
                return inner;
            }
            i = m.end;
        } else i = md.literalEnd(s, i);
    }

    const selected = s[r.start..r.end];
    if (kind == .clear and !hasStyle(selected, 0)) return null;
    if (kind == .comment and (mem.indexOf(u8, selected, "--") != null or mem.startsWith(u8, selected, ">") or mem.endsWith(u8, selected, "-"))) return null;
    if (markFor(kind)) |mark| {
        // Adjacent recognized emphasis may merge into ***. Other repeated
        // punctuation can instead create a different mark or a literal run.
        const opener = md.pair(mark).open[0];
        if (mark == .math or mark == .subscript or mark == .superscript or mark == .code or mark == .strike or mark == .highlight) {
            if ((r.start > 0 and s[r.start - 1] == opener) or (r.end < s.len and s[r.end] == opener) or
                selected[0] == opener or selected[selected.len - 1] == opener) return null;
        }
        if (endsWithEscape(s[0..r.start])) return null;
        if (mark != .image and mark != .link and mark != .code and mark != .comment and endsWithEscape(selected)) return null;
        if (mark == .math or mark == .subscript or mark == .superscript or mark == .code) {
            if (mem.indexOfScalar(u8, selected, md.pair(mark).open[0]) != null) return null;
        }
        if (mark != .code and mark != .underline and mark != .comment and mark != .image and mark != .link) {
            if (mem.trim(u8, selected, " \t").len != selected.len) return null;
        }
    }
    return .{ .range = r };
}

fn endsWithEscape(s: []const u8) bool {
    return (s.len - mem.trimEnd(u8, s, "\\").len) % 2 != 0;
}

// A selection can cover all text in a stack of wrappers without including
// its delimiters. Do not expand past unselected text or link destinations.
fn clearsWholeBody(s: []const u8, outer: md.Match, r: Range, depth: usize) bool {
    var m = outer;
    var remaining = md.max_nesting - depth;
    while (remaining > 0 and m.nested() and m.body_start < m.body_end) : (remaining -= 1) {
        const inner = md.match(s[0..m.body_end], m.body_start) orelse return false;
        if (!inner.mark.isStyle() or inner.end != m.body_end or r.start < inner.start or r.end > inner.end) return false;
        if ((r.start == inner.start and r.end == inner.end) or
            (r.start == inner.body_start and r.end == inner.body_end)) return true;
        m = inner;
    }
    return false;
}

fn hasStyle(s: []const u8, depth: usize) bool {
    if (depth == md.max_nesting) return false;
    var i: usize = 0;
    while (i < s.len) {
        if (md.escape(s, i)) {
            i += 2;
        } else if (md.match(s, i)) |m| {
            if (m.mark.isStyle() or (m.nested() and hasStyle(s[m.body_start..m.body_end], depth + 1))) return true;
            i = m.end;
        } else i = md.literalEnd(s, i);
    }
    return false;
}

fn clearStyles(a: mem.Allocator, out: *std.ArrayList(u8), s: []const u8, depth: usize) mem.Allocator.Error!void {
    var start: usize = 0;
    var i: usize = 0;
    while (i < s.len and depth < md.max_nesting) {
        if (md.escape(s, i)) {
            i += 2;
        } else if (md.match(s, i)) |m| {
            try out.appendSlice(a, s[start..if (m.mark.isStyle()) m.start else m.body_start]);
            const body = s[m.body_start..m.body_end];
            if (m.nested()) {
                try clearStyles(a, out, body, depth + 1);
            } else if (m.mark.isStyle()) {
                // Removing an opaque wrapper must not turn its literal text
                // into a new style, image, or link.
                for (body) |ch| {
                    if (mem.indexOfScalar(u8, "\\*_`~=<[$^!#>+-|", ch) != null) try out.append(a, '\\');
                    try out.append(a, ch);
                }
            } else try out.appendSlice(a, body);
            if (!m.mark.isStyle()) try out.appendSlice(a, s[m.body_end..m.end]);
            i = m.end;
            start = i;
        } else i = md.literalEnd(s, i);
    }
    try out.appendSlice(a, s[start..]);
}

fn replacement(a: mem.Allocator, doc: []const u8, plan: Plan, kind: Kind) !SelectionEdit {
    if (plan.unwrap) |body| {
        const keep = doc[plan.range.start..][0..plan.keep_emphasis];
        const inner = doc[body.start..body.end];
        // applyFormat may shift draft bytes before copying the replacement.
        const text = if (keep.len == 0) try a.dupe(u8, inner) else try std.fmt.allocPrint(a, "{s}{s}{s}", .{ keep, inner, keep });
        return .{ .text = text, .start = keep.len, .end = keep.len + inner.len };
    }
    const selected = doc[plan.range.start..plan.range.end];
    switch (kind) {
        .clear => {
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(a);
            try clearStyles(a, &out, selected, 0);
            return .{ .text = out.items, .start = 0, .end = out.items.len };
        },
        .image => {
            const label = if (selected.len == 0) "image" else selected;
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(a);
            try out.appendSlice(a, "![");
            for (label) |ch| {
                if (mem.indexOfScalar(u8, "\\[]", ch) != null) try out.append(a, '\\');
                try out.append(a, ch);
            }
            try out.appendSlice(a, "](path/to/image.png)");
            return .{ .text = out.items, .start = out.items.len - "path/to/image.png)".len, .end = out.items.len - 1 };
        },
        .link => {
            const label = if (selected.len == 0) "link text" else selected;
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(a);
            try out.appendSlice(a, "[");
            for (label) |ch| {
                if (mem.indexOfScalar(u8, "\\[]", ch) != null) try out.append(a, '\\');
                try out.append(a, ch);
            }
            try out.appendSlice(a, "](https://)");
            return .{ .text = out.items, .start = out.items.len - "https://)".len, .end = out.items.len - 1 };
        },
        else => {
            const p = md.pair(markFor(kind).?);
            const text = try std.fmt.allocPrint(a, "{s}{s}{s}", .{ p.open, selected, p.close });
            return .{ .text = text, .start = p.open.len, .end = p.open.len + selected.len };
        },
    }
}

pub fn editorRange(a: *const Editor) ?Range {
    if (!a.editing or a.mode != .preview or a.live.composing or a.live.selection.drag != null) return null;
    const caret = a.live.caret orelse return null;
    const range = Range.between(a.live.selection.anchor orelse caret, caret);
    const doc = a.text();
    if (!pos.isBoundary(doc, range.start) or !pos.isBoundary(doc, range.end) or
        mem.indexOfAny(u8, doc[range.start..range.end], "\r\n") != null) return null;
    if (!@import("zig_kit_note").markdown.paragraph_actions.canEditLines(doc, range.start, range.end)) return null;
    return range;
}

pub fn selectedRange(a: *const Editor) ?Range {
    const r = editorRange(a) orelse return null;
    return if (r.start < r.end) r else null;
}

fn planDocument(doc: []const u8, r: Range, kind: Kind) ?Plan {
    if (r.start == r.end and kind != .image) return null;
    const from = if (mem.lastIndexOfAny(u8, doc[0..r.start], "\r\n")) |i| i + 1 else 0;
    const to = r.end + (mem.indexOfAny(u8, doc[r.end..], "\r\n") orelse doc.len - r.end);
    const line = doc[from..to];
    const content = proseStart(line);
    if (r.start - from < content) return null;
    var plan = planLine(line[content..], .{ .start = r.start - from - content, .end = r.end - from - content }, kind, 0) orelse return null;
    const base = from + content;
    plan.range.start += base;
    plan.range.end += base;
    if (plan.unwrap) |*body| {
        body.start += base;
        body.end += base;
    }
    return plan;
}

// Match the prefixes the reading pane removes from its inline text blocks.
fn proseStart(line: []const u8) usize {
    if (line.len >= 2 and line[1] == ' ' and mem.indexOfScalar(u8, "-+*>", line[0]) != null) return 2;
    const headings = line.len - mem.trimStart(u8, line, "#").len;
    return if (headings > 0 and headings <= 6 and headings < line.len and line[headings] == ' ') headings + 1 else 0;
}

/// Selection-only styles, plus image insertion at a real document caret. An
/// invalid selection is not a caret. Native marked text is checked at dispatch.
pub fn canFormat(a: *const Editor, kind: Kind) bool {
    if (kind == .link or kind == .image) return editorRange(a) != null;
    const r = editorRange(a) orelse return false;
    return planDocument(a.text(), r, kind) != null;
}

pub fn formatLink(a: *Editor, c: *ui.Context, range: Range, value: []const u8) void {
    if (a.inputComposing(c) or !a.editing or a.mode != .preview or range.start > range.end or range.end > a.text().len) return;
    const doc = a.text();
    if (!pos.isBoundary(doc, range.start) or !pos.isBoundary(doc, range.end) or
        (range.start != range.end and mem.indexOfAny(u8, doc[range.start..range.end], "\\r\\n") != null)) return;
    if (doc.len - (range.end - range.start) + value.len > @import("zig_kit_note").Document.max_text_bytes) {
        a.notice = "超过 16 MiB，无法插入";
        c.changed = true;
        return;
    }
    document.insertRange(a, range.start, range.end, value);
    c.changed = true;
}

pub fn formatSelection(a: *Editor, c: *ui.Context, kind: Kind) void {
    if (a.inputComposing(c)) return;
    if (kind == .image) {
        link_dialog.begin(a, .image);
        return;
    }
    const range = editorRange(a) orelse return;
    const doc = a.text();
    const plan = planDocument(doc, range, kind) orelse return;
    const result = replacement(c.alloc(), doc, plan, kind) catch {
        a.notice = "无法修改格式，内存不足";
        c.changed = true;
        return;
    };
    const r = plan.range;
    if (doc.len - (r.end - r.start) + result.text.len > @import("zig_kit_note").Document.max_text_bytes) {
        a.notice = "超过 16 MiB，无法修改格式";
    } else {
        document.applyFormat(a, r.start, r.end, result.text, r.start + result.start, r.start + result.end);
    }
    c.changed = true;
}

fn action(a: *Editor, c: *ui.Context, p: *const Palette, kind: Kind, icon: []const u8, tip: []const u8, range: Range, width: f32) bool {
    const plan = planDocument(a.text(), range, kind);
    const outer = if (plan) |fmt| fmt.unwrap else null;
    const tooltip = if (kind == .math) "内联公式  Ctrl+M" else tip;
    const b = ui.div(c).size(width, 32).center().rounded(6).control().tooltip(tooltip, .{});
    defer b.end();
    const it = c.interact(b.index, .{});
    ui.access.describe(c, b.index, .{ .role = .button, .label = tip });
    if (it.pressed) c.focus = a.live.field.last_id;
    if (it.hovered or outer != null) _ = b.bg(if (outer != null) p.accent_soft else p.chrome_hover);
    const color = if (plan == null) p.ink_faint else if (it.hovered or outer != null) p.accent else p.ink;
    icons.draw(c, icon, color, 18);
    if (!it.clicked or plan == null) return false;
    if (kind == .link or kind == .image) {
        link_dialog.begin(a, if (kind == .link) .link else .image);
    } else if (kind == .math) {
        @import("formula_dialog.zig").beginInline(a, c, range);
    } else {
        formatSelection(a, c, kind);
    }
    return true;
}

pub fn draw(a: *Editor, c: *ui.Context, p: *const Palette) void {
    if (a.inputBlocked()) return;
    const range = selectedRange(a) orelse return;
    const anchor = c.state(ui.Rect, "toolbar-anchor");
    if (c.focused_text) |ft| {
        if (ft.id != a.live.field.last_id) return;
        if (ft.ends) |ends| {
            anchor.* = ends[0];
            if (@abs(ends[0].y - ends[1].y) < 1) anchor.x = (ends[0].x + ends[1].x) / 2;
        } else if (!c.input.down and !c.input.released) return;
    } else if (!c.input.down and !c.input.released) return;
    if (anchor.h == 0 or anchor.y < 43 or anchor.y > c.size.h - 40) return;
    const padding: f32 = 8;
    const separator: f32 = 10;
    const button_count = 10;
    const button_size: f32 = 32;
    const width = 2 * padding + separator + button_size * button_count;
    const paper_left = a.paper_rect.x;
    const paper_right = paper_left + a.paper_rect.w;
    const available = paper_right - paper_left;
    const actual_width = @min(width, @max(0, available - 24));
    const right = @max(paper_left + 12, paper_right - actual_width - 12);
    const left = @min(right, paper_left + 12);
    const x = std.math.clamp(anchor.x - actual_width / 2, left, right);
    const height: f32 = 48;
    const y = if (anchor.y >= 96) anchor.y - height - 6 else anchor.y + anchor.h + 6;
    const button_width = @max(0, actual_width - 2 * padding - separator) / button_count;
    ui.key(c, "selection-formatting-toolbar");
    const panel = ui.div(c).fixed().offset(x, y).layer(7).row().size(actual_width, height)
        .p(padding).itemsCenter()
        .rounded(10).bg(p.paper_raised).border(p.hairline_strong)
        .shadow(.{ .color = p.shadow.alpha(if (p.dark) 0.55 else 0.20), .y = 5, .blur = 15 });
    defer panel.end();
    _ = panel.interaction();
    ui.access.describe(c, panel.index, .{ .role = .list, .label = "选区格式工具栏" });
    const entries = .{
        .{ Kind.bold, "ink-bold", "加粗" },
        .{ Kind.italic, "ink-italic", "斜体" },
        .{ Kind.underline, "ink-underline", "下划线" },
        .{ Kind.strike, "ink-strikethrough", "删除线" },
        .{ Kind.code, "ink-code-xml", "行内代码" },
        .{ Kind.highlight, "ink-highlighter", "高亮" },
        .{ Kind.link, "ink-link", "插入链接" },
        .{ Kind.math, "ink-sigma", "内联公式  Ctrl+M" },
        .{ Kind.clear, "ink-eraser", "清除样式" },
    };
    inline for (entries) |entry| {
        if (entry[0] == .link) {
            @import("color_menu.zig").button(a, c, p, .selection, button_width);
            const divider = ui.div(c).size(separator, 24).center();
            ui.div(c).size(1, 18).bg(p.hairline_strong).end();
            divider.end();
        }
        if (action(a, c, p, entry[0], entry[1], entry[2], range, button_width)) return;
    }
}

fn expectEdit(doc: []const u8, selected: Range, kind: Kind, expected: []const u8, focus: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plan = planDocument(doc, selected, kind) orelse return error.NoEdit;
    const edit = try replacement(a, doc, plan, kind);
    const actual = try std.fmt.allocPrint(a, "{s}{s}{s}", .{ doc[0..plan.range.start], edit.text, doc[plan.range.end..] });
    try std.testing.expectEqualStrings(expected, actual);
    try std.testing.expectEqualStrings(focus, edit.text[edit.start..edit.end]);
}

test "inline edits toggle recognized delimiters and preserve UTF-8 neighbors" {
    const body = Range{ .start = "前 ".len, .end = "前 Sample".len };
    try expectEdit("前 Sample 后", body, .underline, "前 <u>Sample</u> 后", "Sample");
    try expectEdit("前 Sample 后", body, .math, "前 $Sample$ 后", "Sample");
    try expectEdit("前 Sample 后", body, .subscript, "前 ~Sample~ 后", "Sample");
    try expectEdit("前 Sample 后", body, .superscript, "前 ^Sample^ 后", "Sample");
    try expectEdit("前 Sample 后", body, .comment, "前 <!--Sample--> 后", "Sample");
    try expectEdit("前 **<u>春雨</u>** 后", .{ .start = "前 **<u>".len, .end = "前 **<u>春雨".len }, .underline, "前 **春雨** 后", "春雨");
    try expectEdit("前 <u>春雨</u> 后", .{ .start = "前 <u>".len, .end = "前 <u>春雨</u>".len }, .underline, "前 春雨 后", "春雨");
    try expectEdit("前 ***春雨*** 后", .{ .start = "前 ***".len, .end = "前 ***春雨".len }, .bold, "前 *春雨* 后", "春雨");
    try expectEdit("前 ~~春雨~~ 后", .{ .start = "前 ~~".len, .end = "前 ~~春雨".len }, .strike, "前 春雨 后", "春雨");
    try std.testing.expect(planDocument("前 `~~春雨~~` 后", .{ .start = "前 `~~".len, .end = "前 `~~春雨".len }, .strike) == null);
    try std.testing.expect(planDocument("前 **春** **雨** 后", .{ .start = "前 **春**".len, .end = "前 **春** **雨".len }, .bold) == null);
    try std.testing.expect(planDocument("# 题", .{ .start = 0, .end = "# 题".len }, .underline) == null);
    try expectEdit("# 题", .{ .start = 2, .end = "# 题".len }, .underline, "# <u>题</u>", "题");
}

test "inline clear removes only complete selected styles, not code literal bytes or destinations" {
    const text = "前 **<u>甲</u> ~~乙~~** [==丙==](a_**b**) `**丁**` <!--^戊^--> 后";
    try expectEdit(text, .{ .start = "前 ".len, .end = text.len - " 后".len }, .clear, "前 甲 乙 [丙](a_**b**) \\*\\*丁\\*\\* <!--^戊^--> 后", "甲 乙 [丙](a_**b**) \\*\\*丁\\*\\* <!--^戊^-->");
    try expectEdit("前 **<u>甲</u>** 后", .{ .start = "前 **<u>".len, .end = "前 **<u>甲".len }, .clear, "前 甲 后", "甲");
    try expectEdit("前 **甲<u>乙</u>丙** 后", .{ .start = "前 **甲<u>".len, .end = "前 **甲<u>乙".len }, .clear, "前 **甲乙丙** 后", "乙");
    try std.testing.expect(planDocument("春雨", .{ .start = 0, .end = "春雨".len }, .clear) == null);
}

test "inline image writes an editable local path and escapes a selected label" {
    try expectEdit("前后", .{ .start = "前".len, .end = "前".len }, .image, "前![image](path/to/image.png)后", "path/to/image.png");
    try expectEdit("前 图[甲] 后", .{ .start = "前 ".len, .end = "前 图[甲]".len }, .image, "前 ![图\\[甲\\]](path/to/image.png) 后", "path/to/image.png");
    try expectEdit("read", .{ .start = 0, .end = 4 }, .link, "[read](https://)", "https://");
    try std.testing.expect(planDocument("\\甲", .{ .start = 1, .end = 1 }, .image) == null);
    try expectEdit("", .{ .start = 0, .end = 0 }, .image, "![image](path/to/image.png)", "path/to/image.png");
}
