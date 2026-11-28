//! Outbound URL and display-link policy; never resolves DNS or performs I/O.
const std = @import("std");
const search = @import("search.zig");
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
pub const max_url = 4096;
const max_rule = 256;

pub const Url = struct {
    uri: std.Uri,
    authority: []const u8,

    fn host(self: Url) []const u8 {
        return self.uri.host.?.percent_encoded;
    }

    /// Canonical spelling for blacklist matching and fragment-free deduplication.
    pub fn canonical(self: Url, buf: *[max_url + 1]u8, fragment: bool) []const u8 {
        var w = std.Io.Writer.fixed(buf);
        const host_name = std.mem.trimEnd(u8, self.host(), ".");
        var lower: [std.Io.net.HostName.max_len]u8 = undefined;
        w.print("{s}://{s}", .{ self.uri.scheme, std.ascii.lowerString(&lower, host_name) }) catch
            unreachable; // At most one byte longer than the checked input (empty path).
        if (self.uri.port) |port| {
            const default: u16 = if (eql(u8, self.uri.scheme, "http")) 80 else 443;
            if (port != default) w.print(":{d}", .{port}) catch unreachable;
        }
        const path = self.uri.path.percent_encoded;
        w.writeAll(if (path.len == 0) "/" else path) catch unreachable;
        if (self.uri.query) |q| w.print("?{s}", .{q.percent_encoded}) catch unreachable;
        if (fragment) if (self.uri.fragment) |f| {
            w.print("#{s}", .{f.percent_encoded}) catch unreachable;
        };
        return w.buffered();
    }

    /// Use a literal loopback so HTTP never depends on a DNS answer for localhost.
    pub fn destination(self: Url, a: Allocator) Allocator.Error![]const u8 {
        if (eql(u8, self.uri.scheme, "https")) return self.authority;
        const host_name = self.host();
        const literal = if (host_name[0] == '[') "[::1]" else "127.0.0.1";
        return std.fmt.allocPrint(a, "http://{s}{s}", .{
            literal, self.authority["http://".len + host_name.len ..],
        });
    }
};

pub fn parseUrl(raw: []const u8, kind: enum { outbound, result }) ?Url {
    if (raw.len > max_url) return null;
    const plain = std.mem.startsWith(u8, raw, "http://");
    const prefix: usize = if (plain) "http://".len else "https://".len;
    if (!plain and !std.mem.startsWith(u8, raw, "https://")) return null;
    const end = std.mem.findAnyPos(u8, raw, prefix, "/?#") orelse raw.len;
    const authority = raw[prefix..end];
    if (authority.len == 0 or std.mem.findAny(u8, authority, "%@\\") != null) return null;
    const uri = std.Uri.parse(raw) catch return null;
    if (uri.user != null or uri.password != null or uri.port == 0) return null;
    if (kind == .outbound and (uri.query != null or uri.fragment != null)) return null;
    const host_name = (uri.host orelse return null).percent_encoded;
    const suffix = std.mem.cutPrefix(u8, authority, host_name) orelse return null;
    if (suffix.len != 0) {
        if (suffix[0] != ':' or uri.port == null) return null;
        for (suffix[1..]) |byte| if (!std.ascii.isDigit(byte)) return null;
    }
    if (host_name[0] == '[') {
        if (host_name[host_name.len - 1] != ']') return null;
        const ip = std.Io.net.Ip6Address.parse(host_name[1 .. host_name.len - 1], 0) catch return null;
        if (plain and !eql(u8, &ip.bytes, &std.Io.net.Ip6Address.loopback(0).bytes)) return null;
    } else {
        std.Io.net.HostName.validate(host_name) catch return null;
        if (plain and !std.ascii.eqlIgnoreCase(host_name, "localhost") and
            !eql(u8, host_name, "127.0.0.1")) return null;
    }
    const path = uri.path.percent_encoded;
    if (!validComponent(path, "")) return null;
    // Don't let URL parsers rewrite the path after it passed the blacklist.
    var segments = std.mem.splitScalar(u8, path, '/');
    while (segments.next()) |segment| if (isDotSegment(segment)) return null;
    if (uri.query) |q| if (!validComponent(q.percent_encoded, "?[]")) return null;
    if (uri.fragment) |f| if (!validComponent(f.percent_encoded, "?")) return null;
    return .{ .uri = uri, .authority = raw[0..end] };
}

fn validComponent(bytes: []const u8, extra: []const u8) bool {
    var i: usize = 0;
    while (i < bytes.len) : (i += 1) {
        const c = bytes[i];
        if (c == '%') {
            if (bytes.len - i < 3 or !std.ascii.isHex(bytes[i + 1]) or !std.ascii.isHex(bytes[i + 2]))
                return false;
            i += 2;
        } else if (!std.ascii.isAlphanumeric(c) and
            std.mem.indexOfScalar(u8, "/-._~!$&'()*+,;=:@", c) == null and
            std.mem.indexOfScalar(u8, extra, c) == null) return false;
    }
    return true;
}

fn isDotSegment(segment: []const u8) bool {
    var i: usize = 0;
    var n: usize = 0;
    while (i < segment.len and n < 2) : (n += 1) {
        if (segment[i] == '.') {
            i += 1;
        } else if (std.ascii.startsWithIgnoreCase(segment[i..], "%2e")) {
            i += 3;
        } else return false;
    }
    return n != 0 and i == segment.len;
}

pub fn validatePreferences(prefs: search.Preferences) error{ InvalidPreferences, InvalidBlacklist }!void {
    if (prefs.max_results < 1 or prefs.max_results > 50) return error.InvalidPreferences;
    if (prefs.cutoff) |limit| if (limit < 100 or limit > 20_000) return error.InvalidPreferences;
    if (prefs.blacklist.len > 32) return error.InvalidBlacklist;
    for (prefs.blacklist) |rule| _ = try validateRule(rule);
}

pub fn normalizeRule(a: Allocator, raw: []const u8) (Allocator.Error || error{InvalidBlacklist})![]u8 {
    const end = try validateRule(raw);
    const out = try a.dupe(u8, raw);
    _ = std.ascii.lowerString(out[0..end], out[0..end]);
    return out;
}

/// Returns the end of the portion whose case is normalized.
fn validateRule(raw: []const u8) error{InvalidBlacklist}!usize {
    if (raw.len == 0 or raw.len > max_rule) return error.InvalidBlacklist;
    for (raw) |byte| if (byte <= ' ' or byte >= 127) return error.InvalidBlacklist;
    if (std.mem.cut(u8, raw, "://")) |parts| {
        const scheme, const rest = parts;
        if ((!eql(u8, scheme, "http") and !eql(u8, scheme, "https") and !eql(u8, scheme, "*")) or
            std.mem.findAny(u8, rest, "@#\\") != null) return error.InvalidBlacklist;
        const authority, const path = std.mem.cutScalar(u8, rest, '/') orelse
            return error.InvalidBlacklist;
        if (std.mem.findAny(u8, path, ":\"<>") != null) return error.InvalidBlacklist;
        if (std.mem.cutScalar(u8, authority, ':')) |host_port| {
            try validateHostPattern(host_port[0]);
            for (host_port[1]) |byte| if (!std.ascii.isDigit(byte)) return error.InvalidBlacklist;
            const port = std.fmt.parseInt(u16, host_port[1], 10) catch return error.InvalidBlacklist;
            if (port == 0) return error.InvalidBlacklist;
        } else try validateHostPattern(authority);
        return scheme.len + "://".len + authority.len;
    }
    try validateHostPattern(raw);
    return raw.len;
}

fn validateHostPattern(host: []const u8) error{InvalidBlacklist}!void {
    if (host.len == 0 or host.len > 253 or (std.mem.indexOfScalar(u8, host, '.') == null and
        !std.ascii.eqlIgnoreCase(host, "localhost"))) return error.InvalidBlacklist;
    var labels = std.mem.splitScalar(u8, host, '.');
    while (labels.next()) |label| {
        if (label.len == 0 or label.len > 63 or label[0] == '-' or label[label.len - 1] == '-')
            return error.InvalidBlacklist;
        for (label) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '*' and byte != '?')
                return error.InvalidBlacklist;
        }
    }
}

/// Rules must have passed validatePreferences. URL path matching is case-sensitive.
pub fn blocked(url: Url, rules: []const []const u8) bool {
    const host_name = std.mem.trimEnd(u8, url.host(), ".");
    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const lower_host = std.ascii.lowerString(&host_buf, host_name);
    var full_buffer: [max_url + 1]u8 = undefined;
    var canonical_url: ?[]const u8 = null;
    for (rules) |raw| {
        var buf: [max_rule]u8 = undefined;
        if (std.mem.find(u8, raw, "://")) |scheme_end| {
            const end = std.mem.indexOfScalarPos(u8, raw, scheme_end + 3, '/').?;
            @memcpy(buf[0..raw.len], raw);
            _ = std.ascii.lowerString(buf[0..end], raw[0..end]);
            if (canonical_url == null) canonical_url = url.canonical(&full_buffer, true);
            if (glob(buf[0..raw.len], canonical_url.?)) return true;
        } else {
            const rule = std.ascii.lowerString(&buf, raw);
            if (std.mem.findAny(u8, rule, "*?") != null) {
                if (glob(rule, lower_host)) return true;
            } else if (std.mem.endsWith(u8, lower_host, rule)) {
                if (lower_host.len == rule.len or lower_host[lower_host.len - rule.len - 1] == '.')
                    return true;
            }
        }
    }
    return false;
}

fn glob(pattern: []const u8, text: []const u8) bool {
    var p: usize = 0;
    var t: usize = 0;
    var star: ?usize = null;
    var retry: usize = 0;
    while (t < text.len) {
        if (p < pattern.len and pattern[p] == '*') {
            p += 1;
            star = p;
            retry = t;
        } else if (p < pattern.len and (pattern[p] == '?' or pattern[p] == text[t])) {
            p += 1;
            t += 1;
        } else if (star) |resume_at| {
            retry += 1;
            t = retry;
            p = resume_at;
        } else return false;
    }
    return std.mem.trimStart(u8, pattern[p..], "*").len == 0;
}

/// Input is already verified UTF-8 by the response boundary.
pub fn truncate(bytes: []const u8, cutoff: ?usize) []const u8 {
    const limit = cutoff orelse return bytes;
    if (bytes.len <= limit) return bytes;
    var it = (std.unicode.Utf8View{ .bytes = bytes }).iterator();
    for (0..limit) |_| _ = it.nextCodepointSlice() orelse return bytes;
    return bytes[0..it.i];
}
