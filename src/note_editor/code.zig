//! Theme-aware, line-local highlighting for Markdown fences. Code stays literal.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Palette = @import("zig_kit_design").yoru.Palette;
const Colors = @import("zig_kit_design").code_themes.Colors;

/// Paint the active field's already-wrapped leaves using document-relative spans.
pub fn styleLive(f: *@import("live.zig").Frame, first: u32, block: @import("position.zig").Block, source: []const u8, literal: bool) void {
    const c = f.c;
    const a = c.alloc();
    const runs = if (literal) &.{} else @import("inline.zig").sourceSpans(a, source, f.p) catch &.{};
    var index = first;
    var relative: usize = 0;
    var run_index: usize = 0;
    while (index != std.math.maxInt(u32)) {
        const leaf = c.node(index);
        index = leaf.next;
        if (leaf.content != .text) continue;
        const tx = &leaf.content.text;
        tx.color = block.style.color orelse f.p.ink;
        if (literal) tx.spans = spans(c, &f.a.codeColors(f.p), tx.str, false) catch &.{};
        const at = std.mem.indexOfPos(u8, source, relative, tx.str) orelse continue;
        relative = at + tx.str.len;
        var row_spans: std.ArrayList(ui.Span) = .empty;
        row_spans.appendSlice(a, tx.spans) catch return;
        while (run_index < runs.len and runs[run_index].end <= at) run_index += 1;
        for (runs[run_index..]) |run| {
            if (run.start >= relative) break;
            var span = run;
            span.start = @intCast(@max(run.start, at) - at);
            span.end = @intCast(@min(run.end, relative) - at);
            row_spans.append(a, span) catch return;
        }
        const base = block.start + at;
        const end = block.start + relative;
        for (f.a.search_hits) |hit| {
            if (hit.end <= base or hit.start >= end) continue;
            row_spans.append(a, .{
                .start = @intCast(@max(hit.start, base) - base),
                .end = @intCast(@min(hit.end, end) - base),
                .background = f.p.mark_bg,
                .color = f.p.mark_ink,
            }) catch return;
        }
        if (f.a.search_current) |hit| if (hit.end > base and hit.start < end) {
            row_spans.append(a, .{
                .start = @intCast(@max(hit.start, base) - base),
                .end = @intCast(@min(hit.end, end) - base),
                .background = f.p.accent,
                .color = f.p.accent_ink,
            }) catch return;
        };
        std.mem.sort(ui.Span, row_spans.items, {}, struct {
            fn less(_: void, x: ui.Span, y: ui.Span) bool {
                return x.start < y.start;
            }
        }.less);
        tx.spans = row_spans.items;
    }
}

fn keyword(word: []const u8) bool {
    const words = "const let var fn function def class struct pub import from export if else for while in of return try catch throw async await new true false null None";
    var tokens = std.mem.tokenizeScalar(u8, words, ' ');
    while (tokens.next()) |token| if (std.mem.eql(u8, token, word)) return true;
    return false;
}

pub fn spans(c: *ui.Context, p: *const Colors, s: []const u8, hash_comment: bool) ![]const ui.Span {
    var runs: std.ArrayList(ui.Span) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const start = i;
        const ch = s[i];
        i += 1;
        const color = if ((ch == '#' and hash_comment) or (ch == '/' and i < s.len and s[i] == '/')) blk: {
            i = s.len;
            break :blk p.comment;
        } else if (ch == '"' or ch == '\'' or ch == '`') blk: {
            while (i < s.len) {
                const b = s[i];
                i += 1;
                if (b == ch) break;
                if (b == '\\' and i < s.len) i += 1;
            }
            break :blk p.string;
        } else if (std.ascii.isDigit(ch)) blk: {
            while (i < s.len and (std.ascii.isDigit(s[i]) or s[i] == '.')) i += 1;
            break :blk p.number;
        } else if (std.ascii.isAlphabetic(ch) or ch == '_') blk: {
            while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or s[i] == '_')) i += 1;
            const word = s[start..i];
            if (std.mem.eql(u8, word, "true") or std.mem.eql(u8, word, "false") or std.mem.eql(u8, word, "null")) break :blk p.literal;
            if (keyword(word)) break :blk p.keyword;
            if (std.mem.eql(u8, word, "console") or std.mem.eql(u8, word, "std")) break :blk p.builtin;
            if (i < s.len and s[i] == '(') break :blk p.func;
            if (start > 0 and s[start - 1] == '.') break :blk p.property;
            if (start > 0 and s[start - 1] == '<') break :blk p.tag;
            if (i < s.len and s[i] == '=') break :blk p.attr;
            if (std.ascii.isUpper(ch)) break :blk p.typ;
            break :blk p.variable;
        } else if (std.mem.indexOfScalar(u8, "()[]{},.;:", ch) != null) p.punct else continue;
        try runs.append(c.alloc(), .{ .start = @intCast(start), .end = @intCast(i), .color = color });
    }
    return runs.items;
}

// NanoUI emits a leaf per visible visual line. Style only these leaves, keeping
// the field's original bytes, caret positions, selection and IME composition.
pub fn styleSource(c: *ui.Context, p: *const Palette, field: u32, colors: *const Colors, custom: bool) void {
    const node = c.node(field);
    var child = node.first_child;
    var fence: ?[]const u8 = null;
    for (0..node.child_count) |_| {
        const leaf = c.node(child);
        child = leaf.next;
        if (leaf.content != .text) continue;
        const text = &leaf.content.text;
        const s = text.str;
        if (s.len == 0) continue;
        if (std.mem.startsWith(u8, s, "```") or std.mem.startsWith(u8, s, "~~~")) {
            if (fence == null) {
                fence = s[0..3];
            } else if (std.mem.startsWith(u8, s, fence.?)) fence = null;
            text.color = p.ink_faint;
            continue;
        }
        if (fence != null) {
            if (custom) {
                text.color = colors.fg;
                leaf.style.background = colors.bg;
            }
            text.spans = spans(c, colors, s, false) catch continue;
            continue;
        }
        const n = s.len - std.mem.trimStart(u8, s, "#").len;
        const heading = n > 0 and n <= 6 and n < s.len and s[n] == ' ';
        const marker = s.len > 1 and s[1] == ' ' and std.mem.indexOfScalar(u8, ">-*+", s[0]) != null;
        if (heading or marker) {
            const runs = c.alloc().alloc(ui.Span, if (heading and n + 1 < s.len) 2 else 1) catch continue;
            runs[0] = .{ .start = 0, .end = @intCast(if (heading) n else 1), .color = p.ink_faint };
            if (runs.len == 2) runs[1] = .{ .start = @intCast(n + 1), .end = @intCast(s.len), .weight = .bold };
            text.spans = runs;
        }
    }
}

pub fn line(c: *ui.Context, p: *const Colors, number: usize, lang: []const u8, s: []const u8, frame: *@import("live.zig").Frame) void {
    const row = ui.div(c).row().wFull().gap(16);
    defer row.end();
    const style: ui.TextStyle = .{ .size = 14, .line_height = 23, .mono = true, .wrap = true, .color = p.fg };
    const gutter = ui.div(c).row().w(if (number < 1000) 24 else 40).justifyEnd();
    ui.text(c, c.print("{d}", .{number}), .{ .size = 14, .line_height = 23, .mono = true, .color = p.faint });
    gutter.end();
    const body = ui.div(c).grow();
    defer body.end();
    if (frame.field(body, s, .literal, style)) return;
    const hash = std.mem.eql(u8, lang, "py") or std.mem.eql(u8, lang, "python") or std.mem.eql(u8, lang, "sh") or std.mem.eql(u8, lang, "bash");
    if (lang.len == 0 or std.mem.eql(u8, lang, "text")) return ui.text(c, s, style);
    const tokens = spans(c, p, s, hash) catch return ui.text(c, s, style);
    ui.richText(c, s, tokens, style);
}
