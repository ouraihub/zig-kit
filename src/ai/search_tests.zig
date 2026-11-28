//! Golden request/response fixtures. No live providers, credentials, sockets or clock.
const std = @import("std");
const search = @import("search.zig");
const request = @import("search_request.zig");
const response = @import("search_response.zig");
const http = @import("zig_kit_http");
const testing = std.testing;
const eq = testing.expectEqualStrings;
const base = "http://localhost:8080";
const dest = "http://127.0.0.1:8080";
const target = "https://example.org/page";
const key = "fixture-key";
const query = "rust async+";
const until: std.Io.Clock.Timestamp = .{ .clock = .awake, .raw = .{ .nanoseconds = 1 } };
const row = "{\"title\":\"Found\",\"url\":\"https://example.org/page\",\"excerpts\":[\"body\",\"more\"]}";
const mcp_json =
    \\{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text",
    \\ "text":"Title: Found\nURL: https://example.org/page\nHighlights: body\n\nmore"}]}}
;

const SearchFixture = struct {
    p: search.Provider,
    path: []const u8,
    body: ?[]const u8,
    reply: []const u8,
    auth: std.meta.Tag(http.Auth) = .bearer,
};

test "all search request templates and normalized responses" {
    const fixtures = [_]SearchFixture{
        .{
            .p = .zhipu,
            .path = "/",
            .body =
            \\{"search_query":"rust async+","search_engine":"search_std","search_intent":false}
            ,
            .reply = "{\"search_result\":[" ++ row ++ "]}",
        },
        .{
            .p = .tavily,
            .path = "/search",
            .body = "{\"query\":\"rust async+\",\"max_results\":50}",
            .reply = "{\"results\":[" ++ row ++ "]}",
        },
        .{
            .p = .searxng,
            .path = "/search?q=rust+async%2B&format=json&language=auto",
            .body = null,
            .reply = "{\"results\":[" ++ row ++ "]}",
            .auth = .basic,
        },
        .{
            .p = .exa,
            .path = "/search",
            .body =
            \\{"query":"rust async+","numResults":50,"contents":{"text":true}}
            ,
            .reply = "{\"results\":[" ++ row ++ "]}",
            .auth = .api_key,
        },
        .{
            .p = .exa_mcp,
            .path = "/",
            .body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{" ++
                "\"name\":\"web_search_exa\",\"arguments\":{\"query\":\"rust async+\",\"type\":\"auto\"," ++
                "\"numResults\":50,\"livecrawl\":\"fallback\"}}}",
            .reply = mcp_json,
            .auth = .api_key,
        },
        .{
            .p = .bocha,
            .path = "/v1/web-search",
            .body =
            \\{"query":"rust async+","count":50,"exclude":"","summary":true}
            ,
            .reply = "{\"code\":200,\"data\":{\"webPages\":{\"value\":[" ++ row ++ "]}}}",
        },
        .{
            .p = .querit,
            .path = "/v1/search",
            .body = "{\"query\":\"rust async+\",\"count\":50}",
            .reply = "{\"error_code\":200,\"results\":{\"result\":[" ++ row ++ "]}}",
        },
        .{
            .p = .brave,
            .path = "/res/v1/web/search?q=rust+async%2B&count=20",
            .body = null,
            .reply = "{\"web\":{\"results\":[" ++ row ++ "]}}",
            .auth = .subscription_token,
        },
        .{
            .p = .parallel,
            .path = "/v1/search",
            .body = "{\"objective\":\"rust async+\",\"search_queries\":[\"rust async+\"]," ++
                "\"advanced_settings\":{\"max_results\":50}}",
            .reply = "{\"results\":[" ++ row ++ "]}",
            .auth = .api_key,
        },
        .{
            .p = .jina_search,
            .path = "/rust%20async%2B",
            .body = null,
            .reply = "{\"data\":[" ++ row ++ "]}",
        },
        .{
            .p = .firecrawl,
            .path = "/v2/search",
            .body =
            \\{"query":"rust async+","limit":50,"scrapeOptions":{"formats":["markdown"]}}
            ,
            .reply = "{\"success\":true,\"data\":{\"web\":[" ++ row ++ "]}}",
        },
    };
    try testing.expectEqual(search.search_providers.len, fixtures.len);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for (fixtures, search.search_providers) |f, provider| {
        try testing.expectEqual(provider, f.p);
        const input: search.Options = .{
            .provider = provider,
            .endpoint = base,
            .input = query,
            .key = key,
            .username = "fixture-user",
            .preferences = .{ .max_results = 50 },
        };
        const req = try request.prepare(arena.allocator(), input, until);
        try eq(try std.mem.concat(arena.allocator(), u8, &.{ dest, f.path }), req.url);
        try testing.expectEqual(f.auth, std.meta.activeTag(req.auth));
        switch (req.auth) {
            .api_key, .subscription_token, .bearer => |token| try eq(key, token),
            .basic => |b| {
                try eq("fixture-user", b.username);
                try eq(key, b.password.?);
            },
            else => return error.TestUnexpectedResult,
        }
        if (f.body) |expected| try eq(expected, req.body.?) else try testing.expect(req.body == null);
        const accept: http.Accept = switch (provider) {
            .exa_mcp => .json_sse,
            .jina_search => .json,
            else => .default,
        };
        try testing.expectEqual(accept, req.accept);
        try testing.expect(req.status_only_errors);
        try testing.expectEqual(@as(u32, 2 * 1024 * 1024), req.max_bytes);
        var result = try response.decode(testing.allocator, input, f.reply, .other);
        defer result.deinit();
        try testing.expectEqual(provider, result.search.provider);
        try eq(query, result.search.query);
        try testing.expectEqual(@as(usize, 1), result.search.hits.len);
        try eq("Found", result.search.hits[0].title);
        try eq(target, result.search.hits[0].url);
        try eq("body\n\nmore", result.search.hits[0].snippet);
    }
}

test "all reader request templates and normalized responses" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for (search.fetch_providers) |p| {
        const options: search.Options = .{
            .provider = p,
            .endpoint = if (p == .direct) null else base,
            .input = target,
            .key = if (p.info().requires_key) key else null,
        };
        const req = try request.prepare(arena.allocator(), options, until);
        const reply: []const u8 = switch (p) {
            .direct => blk: {
                try eq(target, req.url);
                try testing.expect(req.body == null and req.auth == .none and req.public_only);
                try testing.expectEqual(.reader, req.accept);
                break :blk "<TITLE>Found</TITLE><!--hidden--><p data-v='>'>body &amp; &#x6C34;" ++
                    "<SCRIPT src=x>hidden()</SCRIPT><template>secret<template>x</template></template>";
            },
            .jina => blk: {
                try eq(dest ++ "/" ++ target, req.url);
                try testing.expect(req.body == null and req.auth == .none);
                try testing.expectEqual(.jina_text, req.accept);
                break :blk "Title: Found\r\n\r\nbody";
            },
            .querit_fetch => blk: {
                try eq(dest ++ "/v1/contents", req.url);
                try eq("{\"urls\":[\"" ++ target ++ "\"],\"format\":\"markdown\",\"extrasMeta\":true}", req.body.?);
                try eq(key, req.auth.bearer);
                break :blk
                \\{"error_code":200,"results":[{"title":"Found","content":"body"}]}
                ;
            },
            .firecrawl_fetch => blk: {
                try eq(dest ++ "/v2/scrape", req.url);
                try eq("{\"url\":\"" ++ target ++ "\",\"formats\":[\"markdown\"]}", req.body.?);
                try testing.expect(req.auth == .none);
                break :blk
                \\{"success":true,"data":{"metadata":{"title":"Found"},"markdown":"body"}}
                ;
            },
            else => unreachable,
        };
        var result = try response.decode(testing.allocator, options, reply, if (p == .direct)
            .html
        else
            .text);
        defer result.deinit();
        try eq("Found", result.page.title);
        try eq(target, result.page.url);
        try eq(switch (p) {
            .direct => "Found body & 水",
            .jina => reply,
            else => "body",
        }, result.page.body);
    }
}

test "MCP consumes multiline SSE but never promotes provider errors to credential failures" {
    const options: search.Options = .{ .provider = .exa_mcp, .input = "q" };
    const body =
        \\:comment
        \\event: message
        \\data: {"id":999,"result":{"content":[{"text":"ignored"}]}}
        \\
        \\data: {"jsonrpc":"2.0","id":1,
        \\data: "result":{"content":[{"text":"Title: Found\nURL: https://example.org/page\nText: body"}]}}
    ;
    var result = try response.decode(testing.allocator, options, body, .other);
    defer result.deinit();
    try eq("body", result.search.hits[0].snippet);
    for ([_][]const u8{
        "{\"id\":1,\"error\":{\"code\":401,\"message\":\"private\"}}",
        "{\"id\":1,\"result\":{\"isError\":true,\"content\":[]}}",
    }) |reply| try testing.expectError(error.ProviderError, response.decode(testing.allocator, options, reply, .other));
}

test "bounds, URL policy, key requirements and stable first-occurrence ordering" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var options: search.Options = .{ .provider = .brave, .input = "query", .endpoint = base };
    try testing.expectError(error.KeyRequired, request.prepare(a, options, until));
    options.key = key;
    options.endpoint = "https://example.org/gateway";
    const req = try request.prepare(a, options, until);
    try eq("https://example.org/gateway?q=query&count=5", req.url);
    options.provider = .direct;
    options.input = target;
    options.endpoint = null;
    try testing.expectError(error.UnexpectedCredential, request.prepare(a, options, until));
    options.key = null;
    options.preferences.blacklist = &.{"Example.org"};
    try testing.expectError(error.TargetBlocked, request.prepare(a, options, until));
    try testing.expectError(error.UnsupportedContent, response.decode(testing.allocator, options, "<b>not text/html</b>", .other));
    var direct = try response.decode(testing.allocator, options, "a < b\r\n", .text);
    defer direct.deinit();
    try eq("a < b\r\n", direct.page.body);
    try testing.expectError(error.InvalidPreferences, search.validatePreferences(.{ .cutoff = 99 }));
    try testing.expectError(error.InvalidBlacklist, search.validatePreferences(.{
        .blacklist = &.{"https://example.org"},
    }));
    try eq("*://*.example.org/Path*", try search.normalizeRule(a, "*://*.Example.org/Path*"));
    for ([_][]const u8{
        "http://example.org/path",   "https://user:pass@example.org/", "https://@example.org/",
        "https://example.org/?q=x",  "https://example.org/#",          "https://example.org/a/%2E./b",
        "https://example.org/\\bad", "https://example.org:0/",         "https://example.org/%xx",
    }) |url| try testing.expectError(error.InvalidTarget, search.validateTarget(url));
    try search.validateTarget("http://[::1]:8080/");

    const repeated: [101]["水".len]u8 = @splat("水".*);
    const unicode = @as(*const [101 * "水".len]u8, @ptrCast(&repeated)).*;
    const data = "{\"results\":[" ++
        "{\"url\":\"https://blocked.example/1\"}," ++
        "{\"url\":\"https://a.example.org/Private/hit\"}," ++
        "{\"url\":\"https://u:p@example.org/\"}," ++
        "{\"url\":\"https://EXAMPLE.org:443/page?q=1#one\",\"snippet\":\"" ++ unicode ++ "\"}," ++
        "{\"url\":\"https://example.org/page?q=1#two\"}," ++
        "{\"url\":\"https://a.example.org/private/hit\"}," ++
        "{\"url\":\"https://example.net/last\"}]}";
    options.provider = .exa;
    options.preferences = .{
        .cutoff = 100,
        .max_results = 2,
        .blacklist = &.{ "blocked.example", "https://*.example.org/Private/*" },
    };
    var parsed = try response.decode(testing.allocator, options, data, .other);
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 2), parsed.search.hits.len);
    try eq("https://EXAMPLE.org:443/page?q=1#one", parsed.search.hits[0].url);
    try eq(unicode[0 .. 100 * "水".len], parsed.search.hits[0].snippet);
    try eq("https://a.example.org/private/hit", parsed.search.hits[1].url);
}

test "pre-cancel and expired rotation deadline do not start a transfer" {
    const options: search.Options = .{ .provider = .tavily, .input = query, .key = key };
    var cancel = std.atomic.Value(bool).init(true);
    try testing.expectError(error.Cancelled, search.execute(testing.allocator, testing.io, &cancel, options));
    cancel.store(false, .release);
    var expired = options;
    const now = std.Io.Clock.Timestamp.now(testing.io, .awake);
    expired.deadline = now.addDuration(.{ .raw = .fromMilliseconds(-1), .clock = .awake });
    try testing.expectError(error.TimedOut, search.execute(testing.allocator, testing.io, &cancel, expired));
}
