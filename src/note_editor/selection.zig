//! Document selection is independent of the one native field in the active block.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const pos = @import("position.zig");
const inline_md = @import("zig_kit_note").markdown.inline_markup;
const Range = pos.Range;
const C = ui.Context;

pub const Selection = struct {
    anchor: ?usize = null,
    drag: ?usize = null,
    goal: ?f32 = null,

    pub fn range(s: Selection, at: usize) ?Range {
        const anchor = s.anchor orelse return null;
        if (anchor == at) return null;
        return Range.between(anchor, at);
    }

    pub fn move(s: *Selection, old: usize, extend: bool) void {
        s.anchor = if (extend) s.anchor orelse old else null;
    }
};

pub fn doubleClickRange(text: []const u8, at: usize) Range {
    const hit = @min(at, text.len);
    var i: usize = 0;
    while (i < text.len) {
        if (inline_md.escape(text, i)) {
            i += 2;
            continue;
        }
        if (inline_md.match(text, i)) |m| {
            if (hit >= m.body_start and hit <= m.body_end and m.nested()) {
                const inner = doubleClickRange(text[m.body_start..m.body_end], hit - m.body_start);
                return .{ .start = m.body_start + inner.start, .end = m.body_start + inner.end };
            }
            i = m.end;
            continue;
        }
        i += inline_md.literalEnd(text, i);
    }
    if (text.len == 0) return .{ .start = 0, .end = 0 };
    var start = hit;
    var end = hit;
    while (start > 0 and !std.ascii.isWhitespace(text[start - 1])) start -= 1;
    while (end < text.len and !std.ascii.isWhitespace(text[end])) end += 1;
    if (start == end) end = @min(text.len, start + 1);
    return .{ .start = start, .end = end };
}

pub const Pointer = struct {
    at: ?usize = null,
    distance: f32 = std.math.inf(f32),

    pub fn visit(ptr: *Pointer, c: *C, b: pos.Block, press: bool, dragging: bool) void {
        if (!press and !dragging) return;
        const pt = c.input.mouse;
        const r = b.rect;
        const dx = @max(r.x - pt.x, pt.x - r.x - r.w, 0);
        const dy = @max(r.y - pt.y, pt.y - r.y - r.h, 0);
        const d = dy * dy + dx * dx;
        if (d >= ptr.distance) return;
        ptr.at = b.hit(c, pt);
        ptr.distance = d;
    }
};

pub fn copy(c: *C, text: []const u8) void {
    c.clipboard.write(c.clipboard.ctx, text);
    c.copy_done = true;
}

pub fn scrollDrag(c: *C, id: u64) void {
    const r = c.rects.get(id) orelse return;
    const y = c.input.mouse.y;
    const delta = std.math.clamp(if (y < r.y + 16) y - r.y - 16 else @max(0, y - r.y - r.h + 16), -24, 24);
    if (delta != 0) {
        ui.setScrollOffset(c, id, .y, @max(0, ui.scrollOffset(c, id, .y) + delta));
        c.frameIn(0);
    }
}

// A deletion at a block edge removes a single logical EOL, never half a CRLF.
// Joining prose consumes its next block marker, but not a fence or a cell delimiter.
pub fn join(text: []const u8, at: usize, backward: bool, literal: bool) ?Range {
    if (backward) {
        if (at == 0 or text[at - 1] != '\n') return null;
        const i = pos.previous(text, at);
        const start = if (std.mem.lastIndexOfScalar(u8, text[0..i], '\n')) |n| n + 1 else 0;
        if (protected(text[start..i], literal)) return null;
        return .{ .start = i, .end = at };
    }
    if (at == text.len or (text[at] != '\n' and text[at] != '\r')) return null;
    const i = pos.next(text, at);
    const line = text[i .. std.mem.indexOfScalarPos(u8, text, i, '\n') orelse text.len];
    if (protected(line, literal)) return null;
    var end = i;
    if (!literal) {
        const n = line.len - std.mem.trimStart(u8, line, "#").len;
        if (n >= 1 and n <= 6 and n < line.len and line[n] == ' ') end += n + 1;
        if (line.len >= 2 and line[1] == ' ' and std.mem.indexOfScalar(u8, "-+*>", line[0]) != null) end += 2;
    }
    return .{ .start = at, .end = end };
}

fn protected(raw: []const u8, literal: bool) bool {
    const s = std.mem.trim(u8, raw, " \t\r");
    return std.mem.startsWith(u8, s, "```") or std.mem.startsWith(u8, s, "~~~") or
        (!literal and (std.mem.startsWith(u8, s, "$$") or
            (s.len > 1 and s[0] == '|' and s[s.len - 1] == '|')));
}
