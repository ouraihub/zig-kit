//! Native search metadata only. Never executes tools or fetches citation URLs.
const std = @import("std");
const Value = std.json.Value;
const eql = std.mem.eql;

/// A bounded, copyable list of citations, in first-seen order. URLs are deduplicated
/// by exact spelling. At most 32 entries and 16 KiB of URL/title bytes are kept;
/// oversized URLs are skipped and titles are UTF-8 truncated. No parser memory is borrowed.
pub const Sources = struct {
    const max_items = 32;
    const max_url = 4096;
    const max_title = 512;
    const capacity = 16 * 1024;
    const Span = struct { start: u16 = 0, len: u16 = 0 };
    const Entry = struct { url: Span, title: Span = .{} };

    entries: [max_items]Entry = undefined,
    bytes: [capacity]u8 = undefined,
    len: u8 = 0,
    used: u16 = 0,

    pub const Source = struct { url: []const u8, title: []const u8 };
    pub const Iterator = struct {
        list: *const Sources,
        index: u8 = 0,

        pub fn next(it: *Iterator) ?Source {
            if (it.index >= it.list.len) return null;
            const entry = it.list.entries[it.index];
            it.index += 1;
            return .{ .url = it.list.get(entry.url), .title = it.list.get(entry.title) };
        }
    };

    /// Items borrow this Sources value; keep it alive while consuming them.
    pub fn iterator(s: *const Sources) Iterator {
        return .{ .list = s };
    }

    pub fn merge(s: *Sources, other: *const Sources) void {
        var it = other.iterator();
        while (it.next()) |item| {
            for (s.entries[0..s.len]) |*entry| {
                if (!eql(u8, s.get(entry.url), item.url)) continue;
                if (entry.title.len == 0 and item.title.len <= capacity - s.used)
                    entry.title = s.store(item.title);
                break;
            } else if (s.len < max_items and item.url.len + item.title.len <= capacity - s.used) {
                const url = s.store(item.url);
                s.entries[s.len] = .{ .url = url, .title = s.store(item.title) };
                s.len += 1;
            }
        }
    }

    fn get(s: *const Sources, span: Span) []const u8 {
        return s.bytes[span.start..][0..span.len];
    }

    fn store(s: *Sources, bytes: []const u8) Span {
        const len: u16 = @intCast(bytes.len);
        const start = s.used;
        @memcpy(s.bytes[start..][0..len], bytes);
        s.used += len;
        return .{ .start = start, .len = len };
    }

    fn add(s: *Sources, item: Value) void {
        const url = string(field(item, "url"));
        if (!validUrl(url)) return;
        for (s.entries[0..s.len]) |*entry| {
            if (!eql(u8, s.get(entry.url), url)) continue;
            if (entry.title.len == 0) entry.title = s.storeTitle(item);
            return;
        }
        if (s.len == max_items or url.len > capacity - s.used) return;
        const span = s.store(url);
        s.entries[s.len] = .{ .url = span, .title = s.storeTitle(item) };
        s.len += 1;
    }

    fn storeTitle(s: *Sources, item: Value) Span {
        const title = string(field(item, "title"));
        var n = @min(title.len, max_title, capacity - s.used);
        if (n < title.len) {
            while (n != 0 and title[n] & 0xc0 == 0x80) : (n -= 1) {}
        }
        if (!std.unicode.utf8ValidateSlice(title[0..n]) or
            std.mem.indexOfScalar(u8, title[0..n], 0) != null) return .{};
        return s.store(title[0..n]);
    }

    pub fn responsesEvent(s: *Sources, kind: []const u8, value: Value) void {
        if (eql(u8, kind, "response.output_text.annotation.added")) {
            const annotation = field(value, "annotation");
            if (is(annotation, "url_citation")) s.add(annotation);
        } else if (eql(u8, kind, "response.content_part.done")) {
            s.responsesPart(field(value, "part"));
        } else if (eql(u8, kind, "response.output_item.done")) {
            s.responsesItem(field(value, "item"));
        } else if (eql(u8, kind, "response.completed")) {
            s.responses(field(value, "response"));
        }
    }

    fn responses(s: *Sources, value: Value) void {
        for (items(field(value, "output"))) |item| s.responsesItem(item);
    }

    pub fn responsesItem(s: *Sources, item: Value) void {
        if (is(item, "web_search_call")) {
            for (items(field(field(item, "action"), "sources"))) |source| {
                if (is(source, "url")) s.add(source);
            }
        } else if (is(item, "message")) {
            for (items(field(item, "content"))) |part| s.responsesPart(part);
        }
    }

    fn responsesPart(s: *Sources, part: Value) void {
        if (!is(part, "output_text")) return;
        for (items(field(part, "annotations"))) |annotation| {
            if (is(annotation, "url_citation")) s.add(annotation);
        }
    }

    pub fn anthropic(s: *Sources, value: Value) void {
        for (items(field(value, "content"))) |block| s.anthropicBlock(block);
    }

    pub fn anthropicBlock(s: *Sources, block: Value) void {
        if (is(block, "web_search_tool_result")) {
            for (items(field(block, "content"))) |result| {
                if (is(result, "web_search_result")) s.add(result);
            }
        } else if (is(block, "text")) {
            for (items(field(block, "citations"))) |citation| s.anthropicCitation(citation);
        }
    }

    pub fn anthropicCitation(s: *Sources, citation: Value) void {
        if (is(citation, "web_search_result_location")) s.add(citation);
    }
};

fn validUrl(url: []const u8) bool {
    if (url.len > Sources.max_url) return false;
    const scheme, const tail = std.mem.cut(u8, url, "://") orelse return false;
    if (!std.ascii.eqlIgnoreCase(scheme, "http") and !std.ascii.eqlIgnoreCase(scheme, "https"))
        return false;
    const end = std.mem.findAny(u8, tail, "/?#") orelse tail.len;
    if (end == 0 or std.mem.findAny(u8, tail[0..end], "%@") != null) return false;
    for (url) |c| if (c <= ' ' or c >= 127 or c == '\\') return false;
    const uri = std.Uri.parse(url) catch return false;
    const host = uri.host orelse return false;
    if (uri.user != null or uri.password != null or uri.port == 0) return false;
    const name = host.percent_encoded;
    if (name.len == 0) return false;
    if (name[0] == '[' and name[name.len - 1] == ']') {
        _ = std.Io.net.Ip6Address.parse(name[1 .. name.len - 1], 0) catch return false;
    } else std.Io.net.HostName.validate(name) catch return false;
    return true;
}

fn field(value: Value, key: []const u8) Value {
    return if (value == .object) value.object.get(key) orelse .null else .null;
}

fn items(value: Value) []const Value {
    return if (value == .array) value.array.items else &.{};
}

fn string(value: Value) []const u8 {
    return if (value == .string) value.string else "";
}

fn is(value: Value, kind: []const u8) bool {
    return eql(u8, string(field(value, "type")), kind);
}

test "source storage caps entries and bytes and truncates titles at UTF-8 boundaries" {
    const testing = std.testing;
    var list: Sources = .{};
    // The title's final codepoint straddles the bound.
    const prefix = @as([Sources.max_title - 1]u8, @splat('x'));
    const doc = try std.json.parseFromSlice(Value, testing.allocator, "{\"url\":\"https://example.test\",\"title\":\"" ++ prefix ++ "界\"}", .{});
    defer doc.deinit();
    list.add(doc.value);
    var iterator = list.iterator();
    try testing.expectEqualStrings(&prefix, iterator.next().?.title);

    for (0..Sources.max_items + 1) |i| {
        var buf: [80]u8 = undefined;
        const body = try std.fmt.bufPrint(&buf, "{{\"url\":\"https://example.test/{d}\"}}", .{i});
        const row = try std.json.parseFromSlice(Value, testing.allocator, body, .{});
        defer row.deinit();
        list.add(row.value);
    }
    try testing.expectEqual(@as(u8, Sources.max_items), list.len);

    var packed_list: Sources = .{};
    const base = "https://example.test/";
    const tail: [Sources.max_url - base.len]u8 = @splat('a');
    var json = ("{\"url\":\"" ++ base ++ tail ++ "\"}").*;
    for (0..5) |i| {
        json["{\"url\":\"".len + base.len] = 'a' + @as(u8, @intCast(i));
        const row = try std.json.parseFromSlice(Value, testing.allocator, &json, .{});
        defer row.deinit();
        packed_list.add(row.value);
    }
    try testing.expectEqual(@as(u8, 4), packed_list.len);
    try testing.expectEqual(@as(u16, Sources.capacity), packed_list.used);
    try testing.expect(!validUrl(base ++ tail ++ "a"));
    try testing.expect(!validUrl("https://me:secret@example.test"));
    try testing.expect(!validUrl("javascript:alert(1)"));
}
