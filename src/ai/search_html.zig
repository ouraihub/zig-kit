//! Static HTML text extraction. Does not execute or load anything.
const std = @import("std");
const Allocator = std.mem.Allocator;
const eqlIgnoreCase = std.ascii.eqlIgnoreCase;

pub fn extract(a: Allocator, raw: []const u8) Allocator.Error!struct { []const u8, []const u8 } {
    var body: std.ArrayList(u8) = .empty;
    var title: std.ArrayList(u8) = .empty;
    var in_title = false;
    var saw_title = false;
    var rest = raw;
    while (rest.len != 0) {
        const tag_start = std.mem.findScalar(u8, rest, '<') orelse rest.len;
        try text(a, &body, rest[0..tag_start]);
        if (in_title) try text(a, &title, rest[0..tag_start]);
        rest = rest[tag_start..];
        if (rest.len == 0) break;
        if (std.mem.cutPrefix(u8, rest, "<!--")) |comment| {
            const end = std.mem.find(u8, comment, "-->") orelse break;
            rest = comment[end + 3 ..];
            continue;
        }
        if (rest.len == 1 or (!std.ascii.isAlphabetic(rest[1]) and
            std.mem.findScalar(u8, "/!?", rest[1]) == null))
        {
            try body.append(a, '<');
            if (in_title) try title.append(a, '<');
            rest = rest[1..];
            continue;
        }
        const tag = parseTag(rest) orelse break;
        rest = tag.rest;
        if (eqlIgnoreCase(tag.name, "title")) {
            if (tag.closing) {
                in_title = false;
            } else if (!saw_title) {
                in_title = true;
                saw_title = true;
            }
        }
        if (!tag.closing) for ([_][]const u8{ "script", "style", "noscript", "template" }) |name| {
            if (!eqlIgnoreCase(tag.name, name)) continue;
            rest = skipHidden(rest, name);
            break;
        };
        try space(a, &body);
    }
    return .{
        std.mem.trimEnd(u8, title.items, " "),
        std.mem.trimEnd(u8, body.items, " "),
    };
}

const Tag = struct { name: []const u8, closing: bool, rest: []const u8 };

fn parseTag(bytes: []const u8) ?Tag {
    const closing = std.mem.startsWith(u8, bytes, "</");
    const start: usize = if (closing) 2 else 1;
    var name_end = start;
    while (name_end < bytes.len and !std.ascii.isWhitespace(bytes[name_end]) and
        bytes[name_end] != '/' and bytes[name_end] != '>') : (name_end += 1)
    {}
    var quote: ?u8 = null;
    for (bytes[name_end..], name_end..) |byte, i| {
        if (quote) |q| {
            if (byte == q) quote = null;
        } else switch (byte) {
            '"', '\'' => quote = byte,
            '>' => return .{ .name = bytes[start..name_end], .closing = closing, .rest = bytes[i + 1 ..] },
            else => {},
        }
    }
    return null;
}

fn skipHidden(raw: []const u8, name: []const u8) []const u8 {
    const nested = eqlIgnoreCase(name, "template") or eqlIgnoreCase(name, "noscript");
    var depth: usize = 1;
    var rest = raw;
    while (std.mem.findScalar(u8, rest, '<')) |start| {
        const bytes = rest[start..];
        if (nested) if (std.mem.cutPrefix(u8, bytes, "<!--")) |comment| {
            const end = std.mem.find(u8, comment, "-->") orelse return "";
            rest = comment[end + 3 ..];
            continue;
        };
        rest = bytes[1..];
        const candidate = if (std.mem.cutPrefix(u8, rest, "/")) |tail| tail else if (nested) rest else continue;
        if (!std.ascii.startsWithIgnoreCase(candidate, name)) continue;
        if (candidate.len == name.len or
            std.mem.findScalar(u8, " \t\r\n\x0c/>", candidate[name.len]) == null) continue;
        const tag = parseTag(bytes) orelse return "";
        rest = tag.rest;
        if (tag.closing) {
            depth -= 1;
            if (depth == 0) return rest;
        } else depth += 1;
    }
    return "";
}

fn space(a: Allocator, out: *std.ArrayList(u8)) Allocator.Error!void {
    if (out.items.len != 0 and out.items[out.items.len - 1] != ' ') try out.append(a, ' ');
}

fn text(a: Allocator, out: *std.ArrayList(u8), raw: []const u8) Allocator.Error!void {
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        const byte = raw[i];
        if (std.ascii.isWhitespace(byte) or byte == 0x0b) {
            try space(a, out);
        } else if (byte == '&') {
            const tail = raw[i + 1 ..][0..@min(raw.len - i - 1, 12)];
            const cp, const len = blk: {
                if (std.mem.findScalar(u8, tail, ';')) |end| {
                    if (entity(tail[0..end])) |cp| break :blk .{ cp, end + 1 };
                }
                break :blk .{ @as(u21, '&'), @as(usize, 0) };
            };
            i += len;
            if (cp == 0xa0 or (cp < 128 and std.ascii.isWhitespace(@intCast(cp)))) {
                try space(a, out);
            } else {
                var buf: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &buf) catch continue;
                try out.appendSlice(a, buf[0..n]);
            }
        } else try out.append(a, byte);
    }
}

fn entity(raw: []const u8) ?u21 {
    const names = std.StaticStringMap(u21).initComptime(.{
        .{ "amp", '&' },  .{ "lt", '<' },    .{ "gt", '>' },
        .{ "quot", '"' }, .{ "apos", '\'' }, .{ "nbsp", 0xa0 },
    });
    if (names.get(raw)) |cp| return cp;
    const digits = std.mem.cutPrefix(u8, raw, "#") orelse return null;
    const hex = std.ascii.startsWithIgnoreCase(digits, "x");
    const number = if (hex) digits[1..] else digits;
    for (number) |byte| if (!(if (hex) std.ascii.isHex(byte) else std.ascii.isDigit(byte))) return null;
    const cp = std.fmt.parseInt(u21, number, if (hex) 16 else 10) catch return null;
    return if (cp > 0x10ffff or (cp >= 0xd800 and cp <= 0xdfff)) null else cp;
}
