const std = @import("std");
const design = @import("zig_kit_design");
const math = @import("zig_kit_math");
const ui = design.native.ui;
const Palette = @import("zig_kit_design").yoru.Palette;
const inline_md = @import("zig_kit_note").markdown.inline_markup;
const live = @import("live.zig");
const Frame = live.Frame;

fn richText(c: *ui.Context, p: *const Palette, s: []const u8, style: ui.TextStyle, frame: ?*Frame, wrap: bool) void {
    var fmt = style;
    fmt.wrap = wrap;
    fmt.span_box = .{ .pad_x = 4, .inset_y = 3, .radius = 4 };
    const rich = @import("inline.zig").parse(c.alloc(), s, p) catch return ui.text(c, s, fmt);
    if (frame) |f| {
        const text = f.a.text();
        if (s.len > 0 and @intFromPtr(s.ptr) >= @intFromPtr(text.ptr) and @intFromPtr(s.ptr) + s.len <= @intFromPtr(text.ptr) + text.len) {
            const base = @intFromPtr(s.ptr) - @intFromPtr(text.ptr);
            var spans: std.ArrayList(ui.Span) = .empty;
            spans.appendSlice(c.alloc(), rich.spans) catch return;
            for (f.a.search_hits) |hit| if (hit.end > base and hit.start < base + s.len) {
                spans.append(c.alloc(), .{ .start = @intCast(@max(hit.start, base) - base), .end = @intCast(@min(hit.end, base + s.len) - base), .background = p.mark_bg, .color = p.mark_ink }) catch return;
            };
            if (f.a.search_current) |hit| if (hit.end > base and hit.start < base + s.len) spans.append(c.alloc(), .{ .start = @intCast(@max(hit.start, base) - base), .end = @intCast(@min(hit.end, base + s.len) - base), .background = p.accent, .color = p.accent_ink }) catch {};
            drawRuns(c, rich.text, spans.items, fmt);
            return;
        }
    }
    ui.richText(c, rich.text, rich.spans, fmt);
}

// NanoUI's default strike uses the font ascent. For unshaped prose, align it
// to the pixel at the line centre. Keep native glyph positioning for mixed fonts.
fn drawRuns(c: *ui.Context, text: []const u8, spans: []ui.Span, style: ui.TextStyle) void {
    var struck = false;
    for (spans) |span| {
        if (span.styled()) return ui.richText(c, text, spans, style);
        struck = struck or span.strike;
    }
    if (!struck) return ui.richText(c, text, spans, style);
    const box = ui.div(c).wFull();
    defer box.end();
    const rect = c.rects.get(box.id()) orelse {
        c.changed = true;
        return ui.richText(c, text, spans, style);
    };
    const lines = c.text.wrapAttributed(text, style, spans, rect.w);
    const lh = c.text.lineHeight(style);
    // The spans already live in this frame. Draw the stroke above highlights.
    ui.text(c, text, style);
    c.node(c.node(box.index).last_child).content.text.spans = spans;
    var line_index: usize = 0;
    for (spans) |*span| {
        if (!span.strike) continue;
        span.strike = false;
        while (line_index < lines.len and lines[line_index].end <= span.start) line_index += 1;
        for (lines[line_index..], line_index..) |line, row| {
            if (line.start >= span.end) break;
            const s = text[line.start..line.end];
            const x0 = c.text.caretX(s, style, span.start -| line.start);
            const x1 = c.text.caretX(s, style, @min(span.end, line.end) - line.start);
            const space = @max(0, rect.w - line.width);
            const x = x0 + switch (style.text_align) {
                .start => @as(f32, 0),
                .center => space / 2,
                .end => space,
            };
            const y = (@as(f32, @floatFromInt(row)) + 0.5) * lh;
            ui.div(c).absolute().offset(x, @floor(y * c.scale) / c.scale)
                .size(x1 - x0, 1).bg(span.color orelse c.theme.text).end();
        }
    }
}

fn inlineMath(frame: *Frame, s: []const u8, m: inline_md.Match, style: ui.TextStyle, max_width: f32) void {
    const c = frame.c;
    const p = frame.p;
    const latex = s[m.body_start..m.body_end];
    var layout: math.Layout = .{};
    const valid = if (design.math_native.layout(c, &layout, latex)) |_| true else |_| false;
    const width = @min(if (valid) layout.box.width + 6 else 84, @max(0, max_width));
    const height = @max(style.line_height, style.size * 1.5, if (valid) layout.height + 4 else 0);
    const box = ui.div(c).size(width, height).itemsCenter().control();
    defer box.end();
    const hit = box.interaction();
    ui.access.describe(c, box.index, .{ .role = .button, .label = "编辑内联公式" });
    const base = frame.offset(s);
    const range = .{ .start = base + m.start, .end = base + m.end };
    const st = &frame.a.live;
    if (hit.hovered) _ = box.bg(p.accent.alpha(0.08)).rounded(4);
    if (st.selection.range(st.caret orelse 0)) |r| {
        if (r.start <= range.start and r.end >= range.end) _ = box.bg(p.selection);
    }
    if (hit.clicked and frame.a.mode == .preview and !frame.a.inputComposing(c)) {
        @import("formula_dialog.zig").beginInlineRange(
            frame.a,
            .{ .start = range.start, .end = range.end },
            latex,
            c.rects.get(box.id()) orelse .{},
        );
        frame.formula_clicked = true;
    }
    if (!valid) return ui.text(c, "公式错误", .{ .size = 12, .color = p.caution });
    const inset = ui.div(c).absolute().offset(3, 2);
    defer inset.end();
    design.math_native.draw(&layout, c, p.ink, width - 6, height - 4);
}

pub fn inlineText(frame: *Frame, box: ui.Div, s: []const u8, role: live.Role, style: ui.TextStyle, width: f32) void {
    const c = frame.c;
    const base = frame.offset(s);
    const dialog = &frame.a.formula_dialog;
    const hidden = dialog.open and dialog.kind == .inline_formula and
        dialog.range.start < base + s.len and dialog.range.end > base;
    var next = if (std.mem.indexOfScalar(u8, s, '$') != null) inline_md.nextMath(s, 0) else null;
    if (next == null and frame.field(box, s, role, style)) return;
    if (s.len == 0 and role == .cell) return ui.div(c).h(24).end();
    const row = ui.div(c).row().wFull().wrapRows(0).itemsCenter();
    defer row.end();
    if (hidden) {
        const from = @max(dialog.range.start, base) - base;
        const to = @min(dialog.range.end, base + s.len) - base;
        if (from > 0) previewPart(frame, s[0..from], style, width);
        if (to < s.len) previewPart(frame, s[to..], style, width);
        return;
    }
    if (next == null) return richText(c, frame.p, s, style, frame, true);

    // Only the prose between formulas enters a native field, including empty edge positions.
    var start: usize = 0;
    var previous: ?usize = null;
    defer frame.inline_run = null;
    while (true) {
        const end = if (next) |m| m.start else s.len;
        const part = s[start..end];
        const run = ui.div(c).w(@min(width, c.text.width(part, style) + 2));
        if (next == null) _ = run.grow();
        frame.inline_run = .{
            .line = .{ .start = base, .end = base + s.len },
            .before = previous,
            .after = if (next) |m| base + m.end else null,
        };
        if (!frame.field(run, part, role, style)) {
            if (part.len == 0)
                ui.div(c).h(style.line_height).end()
            else
                richText(c, frame.p, part, style, frame, true);
        }
        run.end();
        const m = next orelse break;
        inlineMath(frame, s, m, style, width);
        previous = base + m.start;
        start = m.end;
        next = inline_md.nextMath(s, start);
    }
}

fn previewPart(frame: *Frame, s: []const u8, style: ui.TextStyle, width: f32) void {
    var start: usize = 0;
    while (inline_md.nextMath(s, start)) |m| {
        if (start < m.start) richText(frame.c, frame.p, s[start..m.start], style, frame, true);
        inlineMath(frame, s, m, style, width);
        start = m.end;
    }
    if (start < s.len) richText(frame.c, frame.p, s[start..], style, frame, true);
}
