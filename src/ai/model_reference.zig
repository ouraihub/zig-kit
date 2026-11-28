//! Offline public model metadata, the same projection of the MIT-licensed OMP catalog that
//! LumaKit `model_reference.rs` embeds (`model_reference.json`, license in
//! `LICENSE-OMP-model-reference`). Only exact, case-sensitive IDs and bundled `provider/id`
//! keys match: no fuzzy matching, suffix removal, discovery or network I/O. A null entry is an
//! ambiguous identity and resolves to nothing. Prices are public estimates, never a bill.
const std = @import("std");
const Protocol = @import("zig_kit_provider_presets").Protocol;

/// Saved and request vocabulary, in LumaKit's lowercase spelling.
pub const Effort = enum { none, auto, minimal, low, medium, high, xhigh, max };

/// Dialects the bundled projection contains; other source dialects are not representable.
pub const Dialect = enum {
    open_ai,
    anthropic_adaptive,

    pub fn jsonParse(a: std.mem.Allocator, source: anytype, opts: std.json.ParseOptions) !Dialect {
        const text = try std.json.innerParse([]const u8, a, source, opts);
        if (std.mem.eql(u8, text, "OpenAi")) return .open_ai;
        if (std.mem.eql(u8, text, "AnthropicAdaptive")) return .anthropic_adaptive;
        return error.InvalidEnumTag;
    }

    /// Whether `protocol` can encode this dialect (LumaKit `ReasoningDialect::fits`).
    pub fn fits(d: Dialect, protocol: Protocol) bool {
        return (d == .anthropic_adaptive) == (protocol == .anthropic_messages);
    }
};

pub const Reasoning = struct { dialect: Dialect, efforts: []const Effort };

pub const Tier = struct {
    min_input_tokens: u32,
    input: f64,
    output: f64,
    /// Null means the input price applies.
    cache_read: ?f64 = null,
    cache_write: ?f64 = null,
};

/// Per million tokens, in `currency` (USD in the bundled data); one to eight ascending tiers.
pub const Pricing = struct { currency: []const u8, tiers: []const Tier };

pub const Model = struct {
    context_window: ?u32 = null,
    /// Advertised maximum output, not the requested output reservation.
    max_output: ?u32 = null,
    pricing: ?Pricing = null,
    reasoning: ?Reasoning = null,
    supports_vision: ?bool = null,
    supports_tools: ?bool = null,
};

const Catalog = struct {
    models: std.json.ArrayHashMap(?Model),
    // Matching reasoning stays usable when limits or prices conflict.
    ambiguous_reasoning: std.json.ArrayHashMap(Reasoning),
};

var lock: std.atomic.Mutex = .unlocked;
var loaded: bool = false;
var catalog: ?Catalog = null;

/// Decodes once per process on first use, from any thread; the result is never freed.
/// Unreadable bundled data leaves every ID unknown.
fn get() ?*const Catalog {
    if (!@atomicLoad(bool, &loaded, .acquire)) {
        while (!lock.tryLock()) std.Thread.yield() catch {};
        defer lock.unlock();
        if (!loaded) {
            catalog = decode() catch null;
            @atomicStore(bool, &loaded, true, .release);
        }
    }
    return if (catalog) |*c| c else null;
}

fn decode() !Catalog {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    errdefer arena.deinit();
    return std.json.parseFromSliceLeaky(Catalog, arena.allocator(), @embedFile("model_reference.json"), .{
        .ignore_unknown_fields = true,
    });
}

/// The unique exact bundled identity, or null when unknown or ambiguous.
pub fn resolve(id: []const u8) ?*const Model {
    const entry = (get() orelse return null).models.map.getPtr(id) orelse return null;
    return if (entry.*) |*model| model else null;
}

/// Source reasoning a chat model inherits on `protocol`, as LumaKit `effective_settings`.
pub fn reasoning(id: []const u8, protocol: Protocol) ?Reasoning {
    const c = get() orelse return null;
    const source = blk: {
        if (resolve(id)) |model| if (model.reasoning) |r| break :blk r;
        break :blk c.ambiguous_reasoning.map.get(id) orelse return null;
    };
    if (!source.dialect.fits(protocol)) return null;
    // ThinkRail and Cherry expose this relay model as off, minimal, low, medium, high.
    if (std.mem.eql(u8, id, "gpt-6.1-sol"))
        return .{ .dialect = source.dialect, .efforts = &.{ .none, .minimal, .low, .medium, .high } };
    return source;
}

test "exact identities resolve, ambiguous and near-miss IDs stay unknown" {
    const sol = resolve("gpt-6.1-sol").?;
    try std.testing.expectEqual(@as(?u32, 1_050_000), sol.context_window);
    try std.testing.expectEqualStrings("USD", sol.pricing.?.currency);
    try std.testing.expectEqual(@as(f64, 2), sol.pricing.?.tiers[0].input);
    try std.testing.expectEqual(sol.context_window, resolve("openai/gpt-6.1-sol").?.context_window);
    const terra = resolve("gpt-6.1-terra").?;
    try std.testing.expectEqual(@as(u32, 272_001), terra.pricing.?.tiers[1].min_input_tokens);
    for ([_][]const u8{ "GPT-6.1-SOL", "relay/gpt-6.1-sol", "gpt-6.2-sol", "Gryphe/MythoMax-L2-13b" }) |id|
        try std.testing.expect(resolve(id) == null);
    const mythomax = reasoning("Gryphe/MythoMax-L2-13b", .openai_chat).?;
    try std.testing.expectEqual(Effort.minimal, mythomax.efforts[0]);
}

test "reasoning follows the protocol and the five-step relay vocabulary" {
    const sol = reasoning("gpt-6.1-sol", .openai_responses).?;
    try std.testing.expectEqualSlices(Effort, &.{ .none, .minimal, .low, .medium, .high }, sol.efforts);
    try std.testing.expectEqualSlices(Effort, &.{ .low, .medium, .high, .xhigh, .max }, reasoning("gpt-6.1-terra", .openai_chat).?.efforts);
    try std.testing.expect(reasoning("gpt-6.1-sol", .anthropic_messages) == null);
    try std.testing.expectEqual(Dialect.anthropic_adaptive, reasoning("MiniMax-M2", .anthropic_messages).?.dialect);
    try std.testing.expect(reasoning("MiniMax-M2", .openai_chat) == null);
}
