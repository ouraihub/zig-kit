//! Fixed provider request templates: no discovery, arbitrary tool names or actions.
const std = @import("std");
const http = @import("zig_kit_http");
const search = @import("search.zig");
const policy = @import("search_policy.zig");
const Allocator = std.mem.Allocator;
const writeJson = std.json.Stringify.valueAlloc;

const max_body = 2 * 1024 * 1024;
pub fn prepare(
    a: Allocator,
    options: search.Options,
    until: std.Io.Clock.Timestamp,
) search.Error!http.Request {
    const provider = options.provider;
    const info = provider.info();
    try search.validatePreferences(options.preferences);
    const input = options.input;
    const target = if (info.fetch) blk: {
        const url = policy.parseUrl(input, .outbound) orelse return error.InvalidTarget;
        if (policy.blocked(url, options.preferences.blacklist)) return error.TargetBlocked;
        break :blk url;
    } else blk: {
        if (input.len > policy.max_url or std.mem.trim(u8, input, " \r\n\t").len == 0 or
            !std.unicode.utf8ValidateSlice(input) or
            std.mem.indexOfScalar(u8, input, 0) != null) return error.InvalidInput;
        break :blk null;
    };

    if (provider == .direct and options.key != null) return error.UnexpectedCredential;
    if (info.requires_key and options.key == null) return error.KeyRequired;
    const auth = credential(options);
    const raw_endpoint = options.endpoint orelse info.endpoint;
    if (provider == .direct) {
        try search.validateEndpoint(provider, raw_endpoint);
        const url = target.?;
        return .{
            .url = try urlWithSuffix(a, url, url.uri.path.percent_encoded, ""),
            .deadline = until,
            .max_bytes = max_body,
            .accept = .reader,
            .status_only_errors = true,
            .public_only = std.mem.eql(u8, url.uri.scheme, "https"),
        };
    }

    const endpoint = policy.parseUrl(raw_endpoint, .outbound) orelse return error.InvalidEndpoint;
    const endpoint_path = endpoint.uri.path.percent_encoded;
    const root = endpoint_path.len == 0 or std.mem.eql(u8, endpoint_path, "/");
    const default_path: []const u8 = switch (provider) {
        .tavily, .exa, .searxng => "/search",
        .bocha => "/v1/web-search",
        .querit, .parallel => "/v1/search",
        .brave => "/res/v1/web/search",
        .firecrawl => "/v2/search",
        .querit_fetch => "/v1/contents",
        .firecrawl_fetch => "/v2/scrape",
        else => "/",
    };
    const path = if (root) default_path else endpoint_path;
    var req: http.Request = .{
        .url = undefined,
        .deadline = until,
        .max_bytes = max_body,
        .auth = auth,
        .status_only_errors = true,
    };
    const max = options.preferences.max_results;
    switch (provider) {
        .searxng => {
            const query = try encode(a, input, true);
            const suffix = try std.fmt.allocPrint(a, "?q={s}&format=json&language=auto", .{query});
            req.url = try urlWithSuffix(a, endpoint, path, suffix);
        },
        .brave => {
            const query = try encode(a, input, true);
            const suffix = try std.fmt.allocPrint(a, "?q={s}&count={d}", .{ query, @min(max, 20) });
            req.url = try urlWithSuffix(a, endpoint, path, suffix);
        },
        .jina_search => {
            const query = if (root) try encode(a, input, false) else "";
            req.url = try urlWithSuffix(a, endpoint, path, query);
            req.accept = .json;
        },
        .jina => {
            const prefix = std.mem.trimEnd(u8, path, "/");
            const target_path = try std.fmt.allocPrint(a, "/{s}", .{input});
            req.url = try urlWithSuffix(a, endpoint, prefix, target_path);
            req.accept = .jina_text;
        },
        else => {
            req.url = try urlWithSuffix(a, endpoint, path, "");
            if (provider == .exa_mcp) req.accept = .json_sse;
            req.body = switch (provider) {
                .zhipu => try writeJson(a, .{
                    .search_query = input,
                    .search_engine = "search_std",
                    .search_intent = false,
                }, .{}),
                .tavily => try writeJson(a, .{ .query = input, .max_results = 50 }, .{}),
                .exa => try writeJson(a, .{
                    .query = input,
                    .numResults = 50,
                    .contents = .{ .text = true },
                }, .{}),
                .exa_mcp => try writeJson(a, .{
                    .jsonrpc = "2.0",
                    .id = 1,
                    .method = "tools/call",
                    .params = .{
                        .name = "web_search_exa",
                        .arguments = .{
                            .query = input,
                            .type = "auto",
                            .numResults = max,
                            .livecrawl = "fallback",
                        },
                    },
                }, .{}),
                .bocha => try writeJson(a, .{
                    .query = input,
                    .count = max,
                    .exclude = "",
                    .summary = true,
                }, .{}),
                .querit => try writeJson(a, .{ .query = input, .count = max }, .{}),
                .parallel => try writeJson(a, .{
                    .objective = input,
                    .search_queries = .{input},
                    .advanced_settings = .{ .max_results = max },
                }, .{}),
                .firecrawl => try writeJson(a, .{
                    .query = input,
                    .limit = max,
                    .scrapeOptions = .{ .formats = .{"markdown"} },
                }, .{}),
                .querit_fetch => try writeJson(a, .{
                    .urls = .{input},
                    .format = "markdown",
                    .extrasMeta = true,
                }, .{}),
                .firecrawl_fetch => try writeJson(a, .{
                    .url = input,
                    .formats = .{"markdown"},
                }, .{}),
                .searxng, .brave, .jina_search, .jina, .direct => unreachable,
            };
        },
    }
    return req;
}

fn credential(options: search.Options) http.Auth {
    if (options.provider == .searxng) {
        return if (options.username.len == 0 and options.key == null) .none else .{ .basic = .{ .username = options.username, .password = options.key } };
    }
    const key = options.key orelse return .none;
    return switch (options.provider) {
        .brave => .{ .subscription_token = key },
        .exa, .exa_mcp, .parallel => .{ .api_key = key },
        else => .{ .bearer = key },
    };
}

fn urlWithSuffix(
    a: Allocator,
    url: policy.Url,
    path: []const u8,
    suffix: []const u8,
) search.Error![:0]const u8 {
    const host = try url.destination(a);
    if (host.len + path.len + suffix.len > policy.max_url) return error.InvalidInput;
    return std.fmt.allocPrintSentinel(a, "{s}{s}{s}", .{ host, path, suffix }, 0);
}

fn encode(a: Allocator, input: []const u8, plus: bool) Allocator.Error![]const u8 {
    const is_dot = std.mem.eql(u8, input, ".") or std.mem.eql(u8, input, "..");
    const len = blk: {
        var count: usize = 0;
        for (input) |byte| count += if (unreserved(byte) or (plus and byte == ' '))
            1
        else
            @as(usize, 3);
        break :blk count;
    };
    if (len == input.len and !is_dot and (!plus or std.mem.indexOfScalar(u8, input, ' ') == null))
        return input;
    const out = try a.alloc(u8, if (is_dot) input.len * 3 else len);
    var n: usize = 0;
    for (input) |byte| {
        if (unreserved(byte) and !is_dot) {
            out[n] = byte;
            n += 1;
        } else if (plus and byte == ' ') {
            out[n] = '+';
            n += 1;
        } else {
            out[n] = '%';
            out[n + 1 ..][0..2].* = std.fmt.bytesToHex([1]u8{byte}, .upper);
            n += 3;
        }
    }
    return out;
}

fn unreserved(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "-._~", byte) != null;
}
