//! Restricted inline HTML colors. Arbitrary attributes and CSS are not interpreted.
const std = @import("std");
const md = @import("zig_kit_note").markdown.inline_markup;
const Range = @import("zig_kit_note").position.Range;
const mem = std.mem;

pub const Edit = struct { range: Range, text: []const u8, start: usize, end: usize };

/// Apply or clear one channel without flattening links or other inline styles.
/// Ranges are byte offsets in one editable Markdown line.
pub fn plan(a: mem.Allocator, line: []const u8, selected: Range, channel: md.Channel, value: ?u24) !?Edit {
    if (value != null and selected.end - selected.start > 16 * 1024 - 7) return null;
    return planInner(a, line, selected, channel, value, 0);
}

fn planInner(a: mem.Allocator, line: []const u8, selected: Range, channel: md.Channel, value: ?u24, depth: usize) mem.Allocator.Error!?Edit {
    if (depth == md.max_nesting) return null;
    var i: usize = 0;
    while (i < selected.end) {
        if (md.escape(line, i)) {
            if (selected.start == i + 1 or selected.end == i + 1) return null;
            i += 2;
            continue;
        }
        const m = md.match(line, i) orelse {
            i = md.literalEnd(line, i);
            continue;
        };
        i = m.end;
        if (selected.start >= m.end) continue;
        const whole = selected.start <= m.start and selected.end >= m.end;
        const exact = (selected.start == m.start or selected.start == m.body_start) and
            (selected.end == m.end or selected.end == m.body_end);
        const body = line[m.body_start..m.body_end];
        const in_body = selected.start >= m.body_start and selected.end <= m.body_end;
        if (channel.matches(m.mark) and (exact or (in_body and selectsBody(body, .{
            .start = selected.start - m.body_start,
            .end = selected.end - m.body_start,
        })))) {
            return try replace(a, .{ .start = m.start, .end = m.end }, body, channel, value);
        }
        if (whole) continue;
        if (!m.nested() or !in_body) return null;
        const local: Range = .{ .start = selected.start - m.body_start, .end = selected.end - m.body_start };
        // When the selection is inside one color, split that wrapper and preserve its sides.
        // An edit cannot cut through a nested Markdown delimiter pair.
        if (channel.matches(m.mark)) {
            const inner = (try planInner(a, body, local, channel, value, depth + 1)) orelse blk: {
                if (value != null or !canSplit(body, local)) return null;
                break :blk try replace(a, local, body[local.start..local.end], channel, null);
            };
            if (!canSplit(body, inner.range)) return null;
            const open_tag = line[m.start..m.body_start];
            const close_tag = line[m.body_end..m.end];
            const before = body[0..inner.range.start];
            const after = body[inner.range.end..];
            const left: []const []const u8 = if (before.len == 0) &.{} else &.{ open_tag, before, close_tag };
            const right: []const []const u8 = if (after.len == 0) &.{} else &.{ open_tag, after, close_tag };
            const prefix = if (before.len == 0) 0 else open_tag.len + before.len + close_tag.len;
            var out: std.ArrayList(u8) = .empty;
            try out.ensureTotalCapacity(a, prefix + inner.text.len + if (after.len == 0) @as(usize, 0) else open_tag.len + after.len + close_tag.len);
            for (left) |part| out.appendSliceAssumeCapacity(part);
            out.appendSliceAssumeCapacity(inner.text);
            for (right) |part| out.appendSliceAssumeCapacity(part);
            return .{ .range = .{ .start = m.start, .end = m.end }, .text = out.items, .start = prefix + inner.start, .end = prefix + inner.end };
        }
        var inner = (try planInner(a, body, local, channel, value, depth + 1)) orelse return null;
        inner.range.start += m.body_start;
        inner.range.end += m.body_start;
        return inner;
    }
    const original = line[selected.start..selected.end];
    const edit = try replace(a, selected, original, channel, value);
    return if (mem.eql(u8, edit.text, original)) null else edit;
}

fn selectsBody(text: []const u8, selected: Range) bool {
    var body = text;
    var range = selected;
    for (0..md.max_nesting) |_| {
        if (range.start == 0 and range.end == body.len) return true;
        const m = md.match(body, 0) orelse return false;
        if (m.end != body.len or !m.nested() or range.start < m.body_start or range.end > m.body_end)
            return false;
        range.start -= m.body_start;
        range.end -= m.body_start;
        body = body[m.body_start..m.body_end];
    }
    return false;
}

fn canSplit(body: []const u8, selected: Range) bool {
    var i: usize = 0;
    while (i < selected.end) {
        if (md.escape(body, i)) {
            if (selected.start == i + 1 or selected.end == i + 1) return false;
            i += 2;
        } else if (md.match(body, i)) |m| {
            if (m.end > selected.start and (m.start < selected.start or m.end > selected.end)) return false;
            i = m.end;
        } else i = md.literalEnd(body, i);
    }
    return true;
}

fn replace(a: mem.Allocator, range: Range, body: []const u8, channel: md.Channel, value: ?u24) !Edit {
    var out: std.ArrayList(u8) = .empty;
    if (value) |rgb| {
        var digits: [6]u8 = undefined;
        _ = std.fmt.bufPrint(&digits, "{x:0>6}", .{rgb}) catch unreachable;
        try out.appendSlice(a, channel.prefix());
        try out.appendSlice(a, &digits);
        try out.appendSlice(a, "\">");
    }
    const start = out.items.len;
    try strip(a, &out, body, channel, 0);
    const end = out.items.len;
    if (value != null) try out.appendSlice(a, channel.close());
    return .{ .range = range, .text = out.items, .start = start, .end = end };
}

test "recoloring and clearing preserve other styles and unselected UTF-8 text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const prefix = "<span style=\"color:#b42318\">";
    const highlight = "<mark style=\"background-color:#c8def8\">";
    const stacked = prefix ++ highlight ++ "**春雨**</mark></span>";
    const selected: Range = .{ .start = (prefix ++ highlight ++ "**").len, .end = (prefix ++ highlight ++ "**春雨").len };
    const recolored = (try plan(a, stacked, selected, .foreground, 0x215ca4)).?;
    try std.testing.expectEqualStrings("<span style=\"color:#215ca4\">" ++ highlight ++ "**春雨**</mark></span>", recolored.text);
    const cleared = (try plan(a, stacked, selected, .foreground, null)).?;
    try std.testing.expectEqualStrings(highlight ++ "**春雨**</mark>", cleared.text);
    const ui = @import("zig_kit_design").native.ui;
    const palette = &@import("zig_kit_design").yoru.all[0];
    const preview = @import("inline.zig");
    const both = try preview.parse(a, recolored.text, palette);
    try std.testing.expectEqualStrings("春雨", both.text);
    try std.testing.expectEqual(@as(?ui.Color, .hex(0x215ca4)), both.spans[0].color);
    try std.testing.expectEqual(@as(?ui.Color, .hex(0xc8def8)), both.spans[0].background);
    const styled = try preview.parse(a, cleared.text, palette);
    try std.testing.expectEqualStrings("春雨", styled.text);
    try std.testing.expectEqual(@as(?ui.Color, .hex(0xc8def8)), styled.spans[0].background);
    try std.testing.expectEqual(@as(?ui.Weight, .bold), styled.spans[0].weight);
    const part = (try plan(a, prefix ++ "前春后</span>", .{
        .start = (prefix ++ "前").len,
        .end = (prefix ++ "前春").len,
    }, .foreground, null)).?;
    try std.testing.expectEqualStrings(prefix ++ "前</span>春" ++ prefix ++ "后</span>", part.text);
    const defaults = (try plan(a, "==春雨==", .{ .start = 2, .end = "==春雨".len }, .background, null)).?;
    try std.testing.expectEqualStrings("春雨", defaults.text);
}

fn strip(a: mem.Allocator, out: *std.ArrayList(u8), text: []const u8, channel: md.Channel, depth: usize) mem.Allocator.Error!void {
    var start: usize = 0;
    var i: usize = 0;
    while (i < text.len and depth < md.max_nesting) {
        if (md.escape(text, i)) {
            i += 2;
        } else if (md.match(text, i)) |m| {
            if (m.nested()) {
                const remove = channel.matches(m.mark);
                try out.appendSlice(a, text[start..if (remove) m.start else m.body_start]);
                try strip(a, out, text[m.body_start..m.body_end], channel, depth + 1);
                if (!remove) try out.appendSlice(a, text[m.body_end..m.end]);
                start = m.end;
            }
            i = m.end;
        } else i = md.literalEnd(text, i);
    }
    try out.appendSlice(a, text[start..]);
}
