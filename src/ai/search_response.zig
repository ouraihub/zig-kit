//! Bounded response normalization. Provider failures never carry upstream text.
const std = @import("std");
const http = @import("zig_kit_http");
const search = @import("search.zig");
const policy = @import("search_policy.zig");
const html = @import("search_html.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const eql = std.mem.eql;
const trim = std.mem.trim;
const whitespace = " \t\n\r\x0b\x0c";

pub fn decode(
    a: Allocator,
    options: search.Options,
    bytes: []const u8,
    content_type: http.ContentType,
) search.Error!search.Outcome {
    if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidResponse;
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    var owned = std.heap.ArenaAllocator.init(a);
    errdefer owned.deinit();
    const temp = scratch.allocator();
    const out = owned.allocator();
    const p = options.provider;
    if (p.info().fetch) {
        const title, const url, const text = try page(temp, options, bytes, content_type);
        const owned_title = try out.dupe(u8, if (title.len == 0) url else title);
        const owned_url = try out.dupe(u8, url);
        const owned_text = try out.dupe(u8, policy.truncate(text, options.preferences.cutoff));
        return .{ .page = .{
            .arena = owned,
            .title = owned_title,
            .url = owned_url,
            .body = owned_text,
        } };
    }
    var hits: Hits = .{ .a = temp, .out = out, .prefs = options.preferences };
    if (p == .exa_mcp) {
        try mcp(a, &hits, bytes);
    } else {
        const value = try parse(temp, bytes);
        if (providerError(p, value)) return error.ProviderError;
        const rows = switch (p) {
            .zhipu => get(value, "search_result"),
            .bocha => get(get(get(value, "data"), "webPages"), "value"),
            .querit => get(get(value, "results"), "result"),
            .brave => get(get(value, "web"), "results"),
            .jina_search => get(value, "data"),
            .firecrawl => get(get(value, "data"), "web"),
            else => get(value, "results"),
        };
        if (rows != .array) return error.InvalidResponse;
        for (rows.array.items) |row| {
            if (hits.full()) break;
            const url = try field(temp, row, &.{ "url", "link" });
            if (!try hits.accepts(url)) continue;
            try hits.add(url, try field(temp, row, &.{ "title", "name", "site_name" }), try field(temp, row, &.{
                "content", "text", "description", "summary", "snippet", "excerpts", "markdown",
            }));
        }
    }
    const query = try out.dupe(u8, options.input);
    return .{ .search = .{
        .arena = owned,
        .query = query,
        .provider = p,
        .hits = hits.items.items,
    } };
}

const Hits = struct {
    a: Allocator,
    out: Allocator,
    prefs: search.Preferences,
    items: std.ArrayList(search.Hit) = .empty,
    seen: std.StringHashMapUnmanaged(void) = .empty,

    fn full(h: *const Hits) bool {
        return h.items.items.len == h.prefs.max_results;
    }

    fn accepts(h: *Hits, url: []const u8) Allocator.Error!bool {
        if (h.full()) return false;
        const parsed = policy.parseUrl(url, .result) orelse return false;
        if (policy.blocked(parsed, h.prefs.blacklist)) return false;
        var buffer: [policy.max_url + 1]u8 = undefined;
        const canonical = parsed.canonical(&buffer, false);
        if (h.seen.contains(canonical)) return false;
        try h.seen.put(h.a, try h.a.dupe(u8, canonical), {});
        return true;
    }

    fn add(h: *Hits, url: []const u8, title: []const u8, snippet: []const u8) Allocator.Error!void {
        const owned_url = try h.out.dupe(u8, url);
        try h.items.append(h.out, .{
            .title = if (title.len == 0) owned_url else try h.out.dupe(u8, title),
            .url = owned_url,
            .snippet = try h.out.dupe(u8, policy.truncate(snippet, h.prefs.cutoff)),
        });
    }
};

fn parse(a: Allocator, bytes: []const u8) search.Error!Value {
    return std.json.parseFromSliceLeaky(Value, a, bytes, .{}) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidResponse,
    };
}

fn get(value: Value, name: []const u8) Value {
    return if (value == .object) value.object.get(name) orelse .null else .null;
}

fn providerError(p: search.Provider, value: Value) bool {
    switch (p) {
        .bocha, .querit, .querit_fetch => {
            const code = get(value, if (p == .bocha) "code" else "error_code");
            return code == .integer and code.integer != 200;
        },
        .firecrawl, .firecrawl_fetch => {
            const success = get(value, "success");
            return success == .bool and !success.bool;
        },
        else => return get(value, "error") != .null,
    }
}

fn field(a: Allocator, value: Value, names: []const []const u8) Allocator.Error![]const u8 {
    for (names) |name| switch (get(value, name)) {
        .string => |s| if (trim(u8, s, whitespace).len != 0) return s,
        .array => |raw| {
            var parts: std.ArrayList([]const u8) = .empty;
            defer parts.deinit(a);
            for (raw.items) |v| if (v == .string) try parts.append(a, v.string);
            if (parts.items.len == 1) return parts.items[0];
            return std.mem.join(a, "\n\n", parts.items);
        },
        else => {},
    };
    return "";
}

fn first(value: Value) Value {
    return if (value == .array and value.array.items.len != 0) value.array.items[0] else .null;
}

fn page(
    a: Allocator,
    options: search.Options,
    bytes: []const u8,
    content_type: http.ContentType,
) search.Error!struct { []const u8, []const u8, []const u8 } {
    const p = options.provider;
    const target = options.input;
    if (p == .direct) {
        return switch (content_type) {
            .html => blk: {
                const title, const text = try html.extract(a, bytes);
                break :blk .{ title, target, text };
            },
            .text => .{ "", target, bytes },
            else => error.UnsupportedContent,
        };
    }
    if (p == .jina) {
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        const title = while (lines.next()) |raw| {
            if (std.mem.cutPrefix(u8, std.mem.trimEnd(u8, raw, "\r"), "Title: ")) |s| break s;
        } else "";
        return .{ title, target, bytes };
    }
    const value = try parse(a, bytes);
    if (providerError(p, value)) return error.ProviderError;
    const data = if (p == .querit_fetch)
        otherwise(first(get(value, "results")), otherwise(first(get(value, "data")), value))
    else
        otherwise(get(value, "data"), value);
    const metadata = otherwise(get(data, "metadata"), data);
    var title = try field(a, metadata, &.{"title"});
    if (title.len == 0) title = try field(a, data, &.{"title"});
    const text = try field(a, data, &.{ "markdown", "content", "text" });
    if (trim(u8, text, whitespace).len == 0) return error.InvalidResponse;
    var url = try field(a, metadata, &.{ "sourceURL", "sourceUrl", "url", "link" });
    if (url.len == 0) url = try field(a, data, &.{ "url", "link" });
    // Provider metadata is never a new fetch target. Do not expose unsafe source links.
    if (policy.parseUrl(url, .result)) |source| {
        if (policy.blocked(source, options.preferences.blacklist)) return error.TargetBlocked;
    } else url = target;
    return .{ title, url, text };
}

fn otherwise(value: Value, fallback: Value) Value {
    return if (value == .null) fallback else value;
}

fn mcp(backing: Allocator, hits: *Hits, bytes: []const u8) search.Error!void {
    var texts: std.ArrayList(u8) = .empty;
    const a = hits.a;
    if (std.mem.startsWith(u8, std.mem.trimStart(u8, bytes, whitespace), "{")) {
        try mcpContent(a, &texts, try parse(a, bytes));
    } else {
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        var event: std.ArrayList(u8) = .empty;
        while (lines.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (line.len == 0) {
                try mcpEvent(backing, a, &texts, &event);
            } else if (std.mem.cutPrefix(u8, line, "data:")) |data| {
                try event.appendSlice(a, std.mem.trimStart(u8, data, " "));
                try event.append(a, '\n');
            }
        }
        try mcpEvent(backing, a, &texts, &event);
    }
    if (texts.items.len == 0) return error.InvalidResponse;
    var lines = std.mem.splitScalar(u8, texts.items, '\n');
    var title: []const u8 = "";
    var url: []const u8 = "";
    var snippet: std.ArrayList(u8) = .empty;
    var reading = false;
    while (lines.next()) |raw| {
        if (hits.full()) break;
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.cutPrefix(u8, line, "Title:")) |new_title| {
            if (try hits.accepts(url)) try hits.add(url, title, trim(u8, snippet.items, whitespace));
            title = trim(u8, new_title, whitespace);
            url = "";
            snippet.clearRetainingCapacity();
            reading = false;
        } else if (std.mem.cutPrefix(u8, line, "URL:")) |link| {
            url = trim(u8, link, whitespace);
        } else if (std.mem.cutPrefix(u8, line, "Text:") orelse
            std.mem.cutPrefix(u8, line, "Highlights:")) |text|
        {
            reading = true;
            try snippet.appendSlice(a, std.mem.trimStart(u8, text, whitespace));
            try snippet.append(a, '\n');
        } else if (reading) {
            try snippet.appendSlice(a, line);
            try snippet.append(a, '\n');
        }
    }
    if (try hits.accepts(url)) try hits.add(url, title, trim(u8, snippet.items, whitespace));
}

fn mcpEvent(
    backing: Allocator,
    a: Allocator,
    texts: *std.ArrayList(u8),
    event: *std.ArrayList(u8),
) search.Error!void {
    if (event.items.len == 0) return;
    // `parseFromSliceLeaky` may borrow strings, so consume them before reusing event.
    var frame = std.heap.ArenaAllocator.init(backing);
    defer frame.deinit();
    try mcpContent(a, texts, try parse(frame.allocator(), event.items));
    event.clearRetainingCapacity();
}

fn mcpContent(a: Allocator, texts: *std.ArrayList(u8), value: Value) search.Error!void {
    const id = get(value, "id");
    if (id != .null and (id != .integer or id.integer != 1)) return;
    const result = get(value, "result");
    const is_error = get(result, "isError");
    if (get(value, "error") != .null or (is_error == .bool and is_error.bool))
        return error.ProviderError;
    const content = get(result, "content");
    if (content != .array) return;
    for (content.array.items) |part| {
        const kind = get(part, "type");
        if (kind != .null and (kind != .string or !eql(u8, kind.string, "text"))) continue;
        const text = get(part, "text");
        if (text != .string or text.string.len == 0) continue;
        if (texts.items.len != 0) try texts.appendSlice(a, "\n\n");
        try texts.appendSlice(a, text.string);
    }
}
