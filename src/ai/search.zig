//! Explicit web search and static page reading. The host owns credentials and rotation.
const std = @import("std");
const http = @import("zig_kit_http");
const policy = @import("search_policy.zig");
const request = @import("search_request.zig");
const response = @import("search_response.zig");
const Allocator = std.mem.Allocator;
const Timestamp = std.Io.Clock.Timestamp;

pub const search_providers = [_]Provider{
    .zhipu,  .tavily, .searxng,  .exa,         .exa_mcp,   .bocha,
    .querit, .brave,  .parallel, .jina_search, .firecrawl,
};
pub const fetch_providers = [_]Provider{ .jina, .querit_fetch, .firecrawl_fetch, .direct };

pub const Info = struct {
    id: []const u8,
    name: []const u8,
    endpoint: []const u8,
    website: []const u8,
    key_site: ?[]const u8,
    description: []const u8,
    fetch: bool,
    requires_key: bool,
};

pub const Provider = enum {
    tavily,
    brave,
    exa,
    direct,
    jina,
    zhipu,
    searxng,
    exa_mcp,
    bocha,
    querit,
    parallel,
    jina_search,
    firecrawl,
    querit_fetch,
    firecrawl_fetch,

    pub fn info(p: Provider) Info {
        const fields: struct { []const u8, []const u8, []const u8, ?[]const u8, []const u8 } = switch (p) {
            .tavily => .{
                "Tavily",                      "https://api.tavily.com", "https://tavily.com",
                "https://app.tavily.com/home",
                "面向 AI 应用的网页搜索，返回相关来源与正文摘要。",
            },
            .brave => .{
                "Brave Search",                                    "https://api.search.brave.com", "https://brave.com/search/api/",
                "https://api-dashboard.search.brave.com/app/keys",
                "独立搜索索引；单次最多返回 20 条结果。",
            },
            .exa => .{
                "Exa",                               "https://api.exa.ai", "https://exa.ai",
                "https://dashboard.exa.ai/api-keys",
                "面向 AI 的神经搜索 API，支持语义检索高质量网页。",
            },
            .direct => .{
                "直接获取",
                "",
                "https://developer.mozilla.org/zh-CN/docs/Web/HTTP",
                null,
                "直接读取静态网页，无需密钥，不运行脚本。",
            },
            .jina, .jina_search => .{
                "Jina",                   if (p == .jina) "https://r.jina.ai" else "https://s.jina.ai",
                "https://jina.ai/reader", "https://jina.ai",
                "Jina Reader 搜索与阅读接口。",
            },
            .zhipu => .{
                "智谱 Zhipu",
                "https://open.bigmodel.cn/api/paas/v4/web_search",
                "https://docs.bigmodel.cn/cn/guide/tools/web-search",
                "https://bigmodel.cn",
                "GLM 联网搜索服务。",
            },
            .searxng => .{
                "SearXNG", "http://localhost:8080", "https://docs.searxng.org", null,
                "自托管聚合搜索，可按需配置 Basic 认证。",
            },
            .exa_mcp => .{
                "Exa MCP",                           "https://mcp.exa.ai/mcp", "https://exa.ai",
                "https://dashboard.exa.ai/api-keys",
                "固定 MCP 网页搜索；匿名调用受供应商限额约束。",
            },
            .bocha => .{
                "博查 Bocha",
                "https://api.bochaai.com",
                "https://bochaai.com",
                "https://open.bochaai.com/overview",
                "中文网页搜索与内容摘要。",
            },
            .querit, .querit_fetch => .{
                "Querit",                                      "https://api.querit.ai", "https://querit.ai",
                "https://www.querit.ai/en/dashboard/api-keys",
                "网页搜索与正文提取服务。",
            },
            .parallel => .{
                "Parallel",                     "https://api.parallel.ai", "https://parallel.ai",
                "https://platform.parallel.ai",
                "网页搜索与相关内容片段。",
            },
            .firecrawl, .firecrawl_fetch => .{
                "Firecrawl",                          "https://api.firecrawl.dev", "https://firecrawl.dev",
                "https://firecrawl.dev/app/api-keys",
                "网页搜索与 Markdown 正文提取。",
            },
        };
        const name, const endpoint, const website, const key_site, const description = fields;
        return .{
            .id = switch (p) {
                .exa_mcp => "exa-mcp",
                .jina_search => "jina-search",
                .querit_fetch => "querit-fetch",
                .firecrawl_fetch => "firecrawl-fetch",
                else => @tagName(p),
            },
            .name = name,
            .endpoint = endpoint,
            .website = website,
            .key_site = key_site,
            .description = description,
            .fetch = switch (p) {
                .jina, .querit_fetch, .firecrawl_fetch, .direct => true,
                else => false,
            },
            .requires_key = switch (p) {
                .direct, .jina, .searxng, .exa_mcp, .firecrawl, .firecrawl_fetch => false,
                else => true,
            },
        };
    }
};

pub const Preferences = struct {
    max_results: usize = 5,
    /// Null keeps all text within the response byte limit.
    cutoff: ?usize = 2000,
    blacklist: []const []const u8 = &.{},
};

pub const Options = struct {
    provider: Provider,
    /// Search query or page target, according to the provider.
    input: []const u8,
    /// Null uses the catalog endpoint. Direct reads use only input.
    endpoint: ?[]const u8 = null,
    /// One live credential. A host with stored-but-disabled credentials must reject before calling.
    key: ?[]const u8 = null,
    /// Optional SearXNG Basic username; other providers don't use it.
    username: []const u8 = "",
    preferences: Preferences = .{},
    /// Pass the same absolute deadline to all attempts of a host-owned rotation.
    deadline: ?Timestamp = null,
};

pub const Hit = struct { title: []const u8, url: []const u8, snippet: []const u8 };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    query: []const u8,
    provider: Provider,
    hits: []const Hit,
};

pub const Page = struct {
    arena: std.heap.ArenaAllocator,
    title: []const u8,
    url: []const u8,
    body: []const u8,
};

pub const Outcome = union(enum) {
    search: Result,
    page: Page,
    http_status: u16,

    /// Frees this outcome's strings and hit list, if any. Do not copy owned outcomes.
    pub fn deinit(self: *Outcome) void {
        switch (self.*) {
            .search => |*result| result.arena.deinit(),
            .page => |*page| page.arena.deinit(),
            .http_status => {},
        }
        self.* = undefined;
    }
};

pub const Error = http.Error || error{
    InvalidInput,
    InvalidEndpoint,
    InvalidTarget,
    InvalidPreferences,
    InvalidBlacklist,
    TargetBlocked,
    KeyRequired,
    UnexpectedCredential,
    ProviderError,
    UnsupportedContent,
};

pub fn validateEndpoint(provider: Provider, raw: []const u8) error{InvalidEndpoint}!void {
    if (provider == .direct) {
        if (raw.len != 0) return error.InvalidEndpoint;
    } else if (policy.parseUrl(raw, .outbound) == null) return error.InvalidEndpoint;
}

pub fn validateTarget(raw: []const u8) error{InvalidTarget}!void {
    if (policy.parseUrl(raw, .outbound) == null) return error.InvalidTarget;
}

pub const validatePreferences = policy.validatePreferences;
/// Returns a normalized rule owned by the caller.
pub const normalizeRule = policy.normalizeRule;

pub fn deadline(io: std.Io, provider: Provider) Timestamp {
    const ms: i64 = if (provider.info().fetch) 20_000 else 15_000;
    return Timestamp.now(io, .awake).addDuration(.{ .raw = .fromMilliseconds(ms), .clock = .awake });
}

/// Execute exactly one request on a worker, borrowing options through the call.
/// Unsuccessful HTTP status codes omit the response body; redirects are rejected.
/// Only explicit 401/403/429 statuses are eligible for host credential rotation.
pub fn execute(
    a: Allocator,
    io: std.Io,
    cancel: *const std.atomic.Value(bool),
    options: Options,
) Error!Outcome {
    if (cancel.load(.acquire)) return error.Cancelled;
    const local = deadline(io, options.provider);
    const until = if (options.deadline) |value| blk: {
        if (value.clock != .awake) return error.InvalidRequest;
        break :blk if (value.raw.nanoseconds < local.raw.nanoseconds) value else local;
    } else local;
    try checkDeadline(io, cancel, until);

    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    const req = try request.prepare(scratch.allocator(), options, until);
    var body: Body = .{ .allocator = a };
    defer body.bytes.deinit(a);
    const received = http.execute(io, req, cancel, .{
        .context = &body,
        .head = Body.head,
        .chunk = Body.chunk,
    }) catch |err| return if (body.oom) error.OutOfMemory else err;
    if (received.status < 200 or received.status >= 300)
        return .{ .http_status = received.status };
    try checkDeadline(io, cancel, until);
    var result = try response.decode(a, options, body.bytes.items, received.content_type);
    errdefer result.deinit();
    try checkDeadline(io, cancel, until);
    return result;
}

fn checkDeadline(io: std.Io, cancel: *const std.atomic.Value(bool), until: Timestamp) Error!void {
    if (cancel.load(.acquire)) return error.Cancelled;
    if (Timestamp.now(io, .awake).raw.nanoseconds >= until.raw.nanoseconds) return error.TimedOut;
}

const Body = struct {
    allocator: Allocator,
    bytes: std.ArrayList(u8) = .empty,
    oom: bool = false,

    fn head(_: *anyopaque, _: http.Response) bool {
        return true;
    }

    fn chunk(ctx: *anyopaque, bytes: []const u8) bool {
        const body: *Body = @ptrCast(@alignCast(ctx));
        body.bytes.appendSlice(body.allocator, bytes) catch {
            body.oom = true;
            return false;
        };
        return true;
    }
};

test {
    _ = @import("search_tests.zig");
}
