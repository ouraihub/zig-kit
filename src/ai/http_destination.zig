//! Gate libcurl's actual connection addresses, not a separate DNS lookup.
const std = @import("std");
const curl = @import("curl");
const SockAddr = std.os.windows.ws2_32.sockaddr;

pub fn openPublicSocket(
    _: ?*anyopaque,
    purpose: curl.curlsocktype,
    address: [*c]curl.struct_curl_sockaddr,
) callconv(.c) curl.curl_socket_t {
    if (purpose != curl.CURLSOCKTYPE_IPCXN or address == null) return curl.CURL_SOCKET_BAD;
    if (address.*.socktype != curl.SOCK_STREAM or address.*.protocol != curl.IPPROTO_TCP)
        return curl.CURL_SOCKET_BAD;

    // libcurl backs addr with storage large enough for sockaddr_in6 and passes its actual length.
    const allowed = switch (address.*.family) {
        curl.AF_INET => blk: {
            if (address.*.addrlen != @sizeOf(SockAddr.in)) break :blk false;
            const addr: *align(1) const SockAddr.in = @ptrCast(&address.*.addr);
            break :blk addr.family == curl.AF_INET and publicV4(@bitCast(addr.addr));
        },
        curl.AF_INET6 => blk: {
            if (address.*.addrlen != @sizeOf(SockAddr.in6)) break :blk false;
            const addr: *align(1) const SockAddr.in6 = @ptrCast(&address.*.addr);
            break :blk addr.family == curl.AF_INET6 and addr.scope_id == 0 and publicV6(addr.addr);
        },
        else => false,
    };
    if (!allowed) return curl.CURL_SOCKET_BAD;
    return curl.socket(address.*.family, address.*.socktype, address.*.protocol);
}

// IANA special-purpose IPv4 blocks (including globally reachable special-use ranges),
// multicast, and reserved space. Address bytes are in network order.
fn publicV4(b: [4]u8) bool {
    return switch (b[0]) {
        0, 10, 127, 224...255 => false,
        100 => b[1] < 64 or b[1] > 127,
        169 => b[1] != 254,
        172 => b[1] < 16 or b[1] > 31,
        192 => switch (b[1]) {
            0 => b[2] != 0 and b[2] != 2,
            31 => b[2] != 196,
            52 => b[2] != 193,
            88 => b[2] != 99,
            168 => false,
            175 => b[2] != 48,
            else => true,
        },
        198 => b[1] != 18 and b[1] != 19 and (b[1] != 51 or b[2] != 100),
        203 => b[1] != 0 or b[2] != 113,
        else => true,
    };
}

fn publicV6(b: [16]u8) bool {
    // Only global unicast 2000::/3; excludes mapped IPv4, well-known NAT64, ULA, etc.
    if (b[0] & 0xe0 != 0x20) return false;
    if (b[0] == 0x20) switch (b[1]) {
        1 => if (b[2] < 2 or (b[2] == 0x0d and b[3] == 0xb8)) return false, // IETF/doc
        2 => return false, // 6to4
        else => {},
    };
    if (b[0] == 0x3f and b[1] == 0xff and b[2] < 0x10) return false; // documentation
    const as112 = [_]u8{ 0x26, 0x20, 0x00, 0x4f, 0x80, 0x00 };
    return !std.mem.eql(u8, b[0..as112.len], &as112);
}

test "public policy rejects private, special-use, and translated destinations" {
    const blocked = [_][]const u8{
        "0.0.0.0",      "10.0.0.1",    "100.64.0.1",    "127.0.0.2",       "169.254.1.1",
        "172.31.0.1",   "192.0.0.9",   "192.0.2.1",     "192.168.1.1",     "198.19.0.1",
        "198.51.100.1", "203.0.113.1", "224.0.0.1",     "240.0.0.1",       "255.255.255.255",
        "::",           "::1",         "::ffff:7f00:1", "64:ff9b::1",      "100::1",
        "2001:1ff::1",  "2001:db8::1", "2002::1",       "2620:4f:8000::1", "3fff:fff::1",
        "fc00::1",      "fe80::1",     "fec0::1",       "ff02::1",
    };
    for (blocked) |literal| try std.testing.expect(!publicLiteral(literal));
    const allowed = [_][]const u8{
        "1.1.1.1", "100.63.255.255", "100.128.0.1", "172.32.0.1", "2606:4700::1111",
    };
    for (allowed) |literal| try std.testing.expect(publicLiteral(literal));
}

fn publicLiteral(literal: []const u8) bool {
    return switch (std.Io.net.IpAddress.parse(literal, 443) catch unreachable) {
        .ip4 => |ip| publicV4(ip.bytes),
        .ip6 => |ip| publicV6(ip.bytes),
    };
}
