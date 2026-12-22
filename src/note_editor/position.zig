//! Coordinates of one rendered block. Document positions are always UTF-8 byte
//! offsets; only hit testing and painting see the marker-free display string.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const C = ui.Context;
const inline_md = @import("inline.zig");
const position = @import("zig_kit_note").position;

pub const Range = position.Range;
pub const isBoundary = position.isBoundary;
pub const previous = position.previous;
pub const next = position.next;

pub const Block = struct {
    start: usize,
    raw: []const u8,
    rect: ui.Rect,
    style: ui.TextStyle,
    plain: bool,

    pub fn end(b: Block) usize {
        return b.start + b.raw.len;
    }

    fn display(b: Block, c: *C) inline_md.Preview {
        const plain: inline_md.Preview = .{ .text = b.raw, .source_len = b.raw.len };
        if (b.plain) return plain;
        return inline_md.mappedPreview(c.alloc(), b.raw) catch plain;
    }

    pub fn hit(b: Block, c: *C, pt: ui.Point) usize {
        const rich = b.display(c);
        const lines = c.text.wrapAttributed(rich.text, b.style, rich.spans, @max(1, b.rect.w));
        if (lines.len == 0) return b.start;
        const row: usize = @intFromFloat(@max(0, @floor((pt.y - b.rect.y) / b.style.line_height)));
        const line = lines[@min(row, lines.len - 1)];
        const x = pt.x - b.rect.x;
        if (x <= 0 and line.start == 0) return b.start;
        if (x >= line.width and line.end == rich.text.len) return b.end();
        const at = line.start + c.text.indexAt(rich.text[line.start..line.end], b.style, x);
        return b.start + rich.toSource(at);
    }

    pub fn vertical(b: Block, c: *C, at: usize, up: bool, goal: *?f32) ?usize {
        const lines = c.text.wrap(b.raw, b.style, @max(1, b.rect.w));
        if (lines.len == 0) return null;
        const local = at - b.start;
        var i: usize = 0;
        while (i + 1 < lines.len and lines[i + 1].start <= local) i += 1;
        const line = lines[i];
        if (goal.* == null) goal.* = b.rect.x + c.text.caretX(b.raw[line.start..local], b.style, local - line.start);
        if (if (up) i == 0 else i + 1 == lines.len) return null;
        const target = lines[if (up) i - 1 else i + 1];
        return b.start + target.start + c.text.indexAt(b.raw[target.start..target.end], b.style, goal.*.? - b.rect.x);
    }

    pub fn paint(b: Block, c: *C, range: Range, color: ui.Color) void {
        if (range.end <= b.start or range.start > b.end()) return;
        const rich = b.display(c);
        const lo = rich.toShown(range.start -| b.start);
        const hi = rich.toShown(@min(range.end, b.end()) - b.start);
        const lh = b.style.line_height;
        const lines = c.text.wrapAttributed(rich.text, b.style, rich.spans, @max(1, b.rect.w));
        for (lines, 0..) |line, i| {
            if (hi < line.start or lo > line.end) continue;
            const text = rich.text[line.start..line.end];
            const left = c.text.caretX(text, b.style, lo -| line.start);
            const right = if (hi >= line.end) line.width else c.text.caretX(text, b.style, hi - line.start);
            const extra: f32 = if (range.end > b.end() and i + 1 == lines.len) 5 else 0;
            if (right + extra > left) ui.div(c).absolute().offset(left, @as(f32, @floatFromInt(i)) * lh).size(right + extra - left, lh).rounded(2).bg(color).end();
        }
    }
};

test "inline preview positions skip repeated bytes in delimiters and destinations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const raw = "<u>u甲</u><!--乙-->![乙](乙.png)丙";
    const shown = try inline_md.mappedPreview(arena.allocator(), raw);
    try std.testing.expectEqualStrings("u甲乙丙", shown.text);
    try std.testing.expectEqual(@as(usize, "<u>".len), shown.toSource(0));
    try std.testing.expectEqual(@as(usize, "<u>u".len), shown.toSource(1));
    try std.testing.expectEqual(@as(usize, "<u>u甲</u><!--乙-->![".len), shown.toSource("u甲".len));
    try std.testing.expectEqual(@as(usize, "u甲乙".len), shown.toShown("<u>u甲</u><!--乙-->![乙](乙".len));
    try std.testing.expectEqual(raw.len, shown.toSource(shown.text.len));
    const hidden = try inline_md.mappedPreview(arena.allocator(), "<!--甲-->");
    try std.testing.expectEqualStrings("", hidden.text);
    try std.testing.expectEqual(@as(usize, 0), hidden.toShown(5));
}
