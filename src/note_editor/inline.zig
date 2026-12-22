//! Project inline Markdown into NanoUI preview text, spans and hit-test offsets.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Palette = @import("zig_kit_design").yoru.Palette;
const md = @import("zig_kit_note").markdown.inline_markup;
const mem = std.mem;

const Segment = struct { source: usize, shown: usize, len: usize };

pub const Preview = struct {
    text: []const u8,
    spans: []const ui.Span = &.{},
    segments: []const Segment = &.{},
    source_len: usize,

    /// Interior display positions land on the actual source byte, not the
    /// first equal byte in the source (which might be in a tag or URL).
    pub fn toSource(p: Preview, at: usize) usize {
        if (at >= p.text.len) return p.source_len;
        if (p.segments.len == 0) return at;
        const seg = p.segments[lowerBound(p.segments, at, true)];
        return seg.source + at - seg.shown;
    }

    pub fn toShown(p: Preview, at: usize) usize {
        if (p.text.len == 0 or at >= p.source_len) return p.text.len;
        if (p.segments.len == 0) return at;
        const i = lowerBound(p.segments, at, false);
        if (i == p.segments.len) return p.text.len;
        const seg = p.segments[i];
        return seg.shown + (at -| seg.source);
    }
};

fn lowerBound(segments: []const Segment, at: usize, shown: bool) usize {
    var lo: usize = 0;
    var hi = segments.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const seg = segments[mid];
        const start = if (shown) seg.shown else seg.source;
        if (start + seg.len <= at) lo = mid + 1 else hi = mid;
    }
    return lo;
}

const Parser = struct {
    a: mem.Allocator,
    source: []const u8,
    palette: ?*const Palette,
    text: std.ArrayList(u8) = .empty,
    spans: std.ArrayList(ui.Span) = .empty,
    segments: std.ArrayList(Segment) = .empty,
    mapped: bool,
    raw: bool = false,

    fn emit(p: *Parser, from: usize, to: usize, style: ui.Span) !void {
        if (from == to) return;
        const at = if (p.raw) from else p.text.items.len;
        if (!p.raw) try p.text.appendSlice(p.a, p.source[from..to]);
        if (p.mapped) {
            if (p.segments.items.len > 0 and p.segments.items[p.segments.items.len - 1].source + p.segments.items[p.segments.items.len - 1].len == from) {
                p.segments.items[p.segments.items.len - 1].len += to - from;
            } else try p.segments.append(p.a, .{ .source = from, .shown = at, .len = to - from });
        }
        var span = style;
        span.start = @intCast(at);
        span.end = @intCast(at + to - from);
        if (span.styled() or span.background != null or span.color != null or span.strike or span.underline) {
            if (p.spans.items.len > 0) {
                const prev = &p.spans.items[p.spans.items.len - 1];
                var adjacent = span;
                adjacent.start = prev.start;
                adjacent.end = span.start;
                if (std.meta.eql(prev.*, adjacent)) {
                    prev.end = span.end;
                    return;
                }
            }
            try p.spans.append(p.a, span);
        }
    }

    fn styled(p: *const Parser, m: md.Match, parent: ui.Span) ui.Span {
        var style = parent;
        switch (m.mark) {
            .bold => style.weight = .bold,
            .italic => style.italic = true,
            .both => {
                style.weight = .bold;
                style.italic = true;
            },
            .strike => {
                style.strike = true;
                if (p.palette) |pal| style.color = style.color orelse pal.ink_faint;
            },
            .underline => style.underline = true,
            .highlight => if (p.palette) |pal| {
                style.background = pal.mark_bg;
                if (style.color == null) style.color = pal.mark_ink;
            },
            .text_color => style.color = .hex(m.rgb),
            .highlight_color => style.background = .hex(m.rgb),
            .code => {
                style.mono = true;
                if (p.palette) |pal| {
                    style.background = pal.code_bg;
                    style.color = pal.ink;
                }
            },
            .link => {
                style.underline = true;
                if (p.palette) |pal| style.color = pal.accent;
            },
            .image => if (p.palette) |pal| {
                style.color = pal.ink_soft;
            },
            else => {},
        }
        return style;
    }

    fn render(p: *Parser, from: usize, to: usize, style: ui.Span, depth: usize, alt: bool) mem.Allocator.Error!void {
        const s = p.source[0..to];
        var start = from;
        var i = from;
        while (i < to) {
            if (md.escape(s, i)) {
                if (!p.raw) {
                    try p.emit(start, i, style);
                    start = i + 1;
                }
                i += 2;
                continue;
            }
            // Bound nesting for malformed/untrusted input; show the rest literally.
            if (!alt and depth < md.max_nesting) if (md.match(s, i)) |m| {
                try p.emit(start, i, style);
                const inner = p.styled(m, style);
                if (p.raw) {
                    const marker: ui.Span = .{ .start = 0, .end = 0, .color = p.palette.?.ink_faint };
                    try p.emit(m.start, m.body_start, marker);
                    if (m.nested()) {
                        try p.render(m.body_start, m.body_end, inner, depth + 1, false);
                    } else try p.emit(m.body_start, m.body_end, inner);
                    try p.emit(m.body_end, m.end, marker);
                } else switch (m.mark) {
                    .comment => {},
                    .code => try p.emit(m.body_start, m.body_end, inner),
                    // NanoUI spans cannot shift the baseline or typeset TeX.
                    .math, .subscript, .superscript => try p.emit(m.start, m.end, style),
                    .image => if (m.body_start == m.body_end)
                        try p.emit(m.start, m.end, inner)
                    else
                        try p.render(m.body_start, m.body_end, inner, depth + 1, true),
                    else => try p.render(m.body_start, m.body_end, inner, depth + 1, false),
                }
                i = m.end;
                start = i;
                continue;
            };
            i = md.literalEnd(s, i);
        }
        try p.emit(start, to, style);
    }
};

fn render(a: mem.Allocator, source: []const u8, palette: ?*const Palette, mapped: bool) !Preview {
    if (mem.indexOfAny(u8, source, "*_`\\~=[<$^") == null and mem.indexOfScalar(u8, source, '$') == null)
        return .{ .text = source, .source_len = source.len };
    var p: Parser = .{ .a = a, .source = source, .palette = palette, .mapped = mapped };
    errdefer p.text.deinit(a);
    errdefer p.spans.deinit(a);
    errdefer p.segments.deinit(a);
    var from: usize = 0;
    while (true) {
        const end = mem.indexOfScalarPos(u8, source, from, '\n') orelse source.len;
        const default: ui.Span = .{ .start = 0, .end = 0 };
        try p.render(from, end, default, 0, false);
        if (end == source.len) break;
        try p.emit(end, end + 1, default);
        from = end + 1;
    }
    return .{ .text = p.text.items, .spans = p.spans.items, .segments = p.segments.items, .source_len = source.len };
}

/// Preview bytes and spans borrow the source or the caller's frame allocator.
pub fn parse(a: mem.Allocator, source: []const u8, palette: ?*const Palette) !ui.markdown.Rich {
    const r = try render(a, source, palette, false);
    return .{ .text = r.text, .spans = r.spans };
}

pub fn mappedPreview(a: mem.Allocator, source: []const u8) !Preview {
    return render(a, source, null, true);
}

/// Style source bytes without stripping delimiters; offsets stay in the input line.
pub fn sourceSpans(a: mem.Allocator, source: []const u8, palette: *const Palette) ![]const ui.Span {
    if (mem.indexOfAny(u8, source, "*_`~=[<$^") == null) return &.{};
    var p: Parser = .{ .a = a, .source = source, .palette = palette, .mapped = false, .raw = true };
    errdefer p.spans.deinit(a);
    try p.render(0, source.len, .{ .start = 0, .end = 0 }, 0, false);
    return p.spans.items;
}

test "inline preview composes UTF-8 styles and keeps opaque marks literal" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const r = try parse(arena.allocator(), "**<u>先</u>** ==春== ~~雨~~ [江边](https://example.org) `==原文==` <!--**hidden**--> ![图\\]](path/to/image.png) $x_1$ ~甲~ ^乙^", &@import("zig_kit_design").yoru.all[0]);
    try std.testing.expectEqualStrings("先 春 雨 江边 ==原文==  图] $x_1$ ~甲~ ^乙^", r.text);
    try std.testing.expect(r.spans[0].weight == .bold and r.spans[0].underline);
    try std.testing.expect(r.spans[1].background != null and r.spans[2].strike and r.spans[3].underline and r.spans[4].mono);
}

test "strikethrough follows the theme in reading and editing without overriding explicit ink" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (&@import("zig_kit_design").yoru.all) |*pal| {
        const preview = try parse(a, "~~删除线~~", pal);
        const editing = try sourceSpans(a, "~~删除线~~", pal);
        for ([_]ui.Span{ preview.spans[0], editing[1] }) |span| {
            try std.testing.expect(span.strike);
            try std.testing.expectEqual(pal.ink_faint, span.color.?);
        }
        const tinted = try parse(a, "<span style=\"color:#b42318\">~~红~~</span>", pal);
        try std.testing.expectEqual(ui.Color.hex(0xb42318), tinted.spans[0].color.?);
    }
}

test "inline preview parses a formula in an otherwise plain paragraph" {
    const matched = md.match("A $x^2$ B", 2) orelse return error.FormulaNotMatched;
    try std.testing.expectEqual(md.Mark.math, matched.mark);
    try std.testing.expectEqualStrings("x^2", "A $x^2$ B"[matched.body_start..matched.body_end]);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const r = try parse(arena.allocator(), "A $x^2$ B", null);
    try std.testing.expectEqualStrings("A $x^2$ B", r.text);
    try std.testing.expectEqual(@as(usize, 0), r.spans.len);
    const mapped = try mappedPreview(arena.allocator(), "A $x^2$ B");
    try std.testing.expectEqualStrings("A $x^2$ B", mapped.text);
    try std.testing.expectEqual(@as(usize, 2), mapped.toSource(2));
}

test "inline preview handles adjacent closing emphasis delimiters" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const r = try parse(arena.allocator(), "**甲 *乙*** *丙 **丁*** **$a**b$**", null);
    try std.testing.expectEqualStrings("甲 乙 丙 丁 $a**b$", r.text);
    try std.testing.expect(r.spans[0].weight == .bold and !r.spans[0].italic);
    try std.testing.expect(r.spans[1].weight == .bold and r.spans[1].italic);
    try std.testing.expect(r.spans[2].weight == null and r.spans[2].italic);
    try std.testing.expect(r.spans[3].weight == .bold and r.spans[3].italic);
}

test "inline preview leaves escaped and unfinished markers visible" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const r = try parse(arena.allocator(), "\\<u>字</u> \\*literal* and <u>unfinished\nend</u> $$e^2$$", null);
    try std.testing.expectEqualStrings("<u>字</u> *literal* and <u>unfinished\nend</u> $$e^2$$", r.text);
    try std.testing.expectEqual(@as(usize, 0), r.spans.len);
}
