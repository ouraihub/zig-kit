//! Provider base-address validation and model-list URL projection. No I/O.
const std = @import("std");
const Protocol = @import("provider_presets.zig").Protocol;
const max_url_bytes = 4096;

/// A root-only base URL defaults to /v1. Any explicit path remains authoritative.
pub fn needsDefaultVersion(uri: std.Uri) bool {
    return std.mem.trimEnd(u8, uri.path.percent_encoded, "/").len == 0;
}

/// Projects the model-list request path shared by preview and transport.
pub fn modelListParts(base: []const u8, protocol: Protocol) ?struct { []const u8, []const u8 } {
    const uri = parse(base) orelse return null;
    const trimmed = std.mem.trimEnd(u8, base, "/");
    if (needsDefaultVersion(uri)) return .{ trimmed, "/v1/models" };
    if (protocol != .anthropic_messages) return .{ trimmed, "/models" };
    var parts = std.mem.splitScalar(u8, uri.path.percent_encoded, '/');
    const has_version = while (parts.next()) |part| {
        if (std.mem.eql(u8, part, "v1")) break true;
    } else false;
    return .{ trimmed, if (has_version) "/models" else "/v1/models" };
}

pub fn valid(url: []const u8) bool {
    return parse(url) != null;
}

fn parse(url: []const u8) ?std.Uri {
    if (url.len > max_url_bytes) return null;
    const http = std.mem.startsWith(u8, url, "http://");
    const prefix_len: usize = if (http) "http://".len else "https://".len;
    if (!http and !std.mem.startsWith(u8, url, "https://")) return null;
    const uri = std.Uri.parse(url) catch return null;
    if (uri.user != null or uri.query != null or uri.fragment != null or uri.port == 0) return null;
    const host = (uri.host orelse return null).percent_encoded;
    const authority = url[prefix_len .. url.len - uri.path.percent_encoded.len];
    const suffix = std.mem.cutPrefix(u8, authority, host) orelse return null;
    if (suffix.len > 0) {
        if (suffix[0] != ':' or uri.port == null) return null;
        for (suffix[1..]) |c| if (!std.ascii.isDigit(c)) return null;
    }
    const net = std.Io.net;
    if (host[0] == '[') {
        const address = net.Ip6Address.parse(host[1 .. host.len - 1], 0) catch return null;
        if (http and !std.mem.eql(u8, &address.bytes, &net.Ip6Address.loopback(0).bytes)) return null;
    } else {
        net.HostName.validate(host) catch return null;
        if (http and !std.ascii.eqlIgnoreCase(host, "localhost") and
            !std.mem.eql(u8, host, "127.0.0.1")) return null;
    }
    const path = uri.path.percent_encoded;
    var i: usize = 0;
    while (i < path.len) : (i += 1) {
        const c = path[i];
        if (c == '%') {
            if (path.len - i < 3 or !std.ascii.isHex(path[i + 1]) or !std.ascii.isHex(path[i + 2]))
                return null;
            i += 2;
        } else if (!std.ascii.isAlphanumeric(c) and
            std.mem.indexOfScalar(u8, "/-._~!$&'()*+,;=:@", c) == null) return null;
    }
    return uri;
}

pub const max_id_bytes = 512;

pub fn isSpace(cp: u21) bool {
    return switch (cp) {
        0x09...0x0d,
        0x20,
        0x85,
        0xa0,
        0x1680,
        0x2000...0x200a,
        0x2028,
        0x2029,
        0x202f,
        0x205f,
        0x3000,
        => true,
        else => false,
    };
}

pub fn checkedText(bytes: []const u8, max: usize) ?std.unicode.Utf8View {
    if (bytes.len > max) return null;
    const view = std.unicode.Utf8View.init(bytes) catch return null;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| if (cp < 0x20 or (cp >= 0x7f and cp <= 0x9f)) return null;
    return view;
}

pub fn validId(bytes: []const u8, max: usize) bool {
    const view = checkedText(bytes, max) orelse return false;
    var it = view.iterator();
    if (isSpace(it.nextCodepoint() orelse return false)) return false;
    while (it.nextCodepoint()) |cp| {
        if (it.i == bytes.len) return !isSpace(cp);
    }
    return true;
}

test "model list defaults bare origins without rewriting explicit route paths" {
    const cases = [_]struct { []const u8, Protocol, []const u8, []const u8 }{
        .{ "https://api.easyclaude.com", .openai_responses, "https://api.easyclaude.com", "/v1/models" },
        .{ "https://example.test///", .openai_chat, "https://example.test", "/v1/models" },
        .{ "http://localhost:1234/", .openai_responses, "http://localhost:1234", "/v1/models" },
        .{ "https://example.test/v1/", .openai_responses, "https://example.test/v1", "/models" },
        .{ "https://example.test/gateway/v2/", .openai_chat, "https://example.test/gateway/v2", "/models" },
        .{ "https://example.test/gateway", .openai_responses, "https://example.test/gateway", "/models" },
        .{ "https://example.test/gateway", .anthropic_messages, "https://example.test/gateway", "/v1/models" },
        .{ "https://example.test/gateway/v1", .anthropic_messages, "https://example.test/gateway/v1", "/models" },
    };
    for (cases) |case| {
        const base, const suffix = modelListParts(case[0], case[1]) orelse return error.InvalidFixture;
        try std.testing.expectEqualStrings(case[2], base);
        try std.testing.expectEqualStrings(case[3], suffix);
    }
    try std.testing.expect(modelListParts("https://example.test?query=1", .openai_responses) == null);
}
