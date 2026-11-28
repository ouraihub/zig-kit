//! Stable UI locale identifiers. Product strings remain in the host package.
const std = @import("std");

pub const Locale = enum { zh_cn, en_us };

pub fn tag(value: Locale) []const u8 {
    return switch (value) {
        .zh_cn => "zh_cn",
        .en_us => "en_us",
    };
}

pub fn externalTag(value: Locale) []const u8 {
    return switch (value) {
        .zh_cn => "zh-CN",
        .en_us => "en-US",
    };
}

pub fn parse(value: []const u8) ?Locale {
    if (std.mem.eql(u8, value, "zh_cn") or std.mem.eql(u8, value, "zh-CN")) return .zh_cn;
    if (std.mem.eql(u8, value, "en_us") or std.mem.eql(u8, value, "en-US")) return .en_us;
    return null;
}

test "locale tags parse stable internal and external forms" {
    const testing = std.testing;
    try testing.expectEqualStrings("zh_cn", tag(.zh_cn));
    try testing.expectEqualStrings("en_us", tag(.en_us));
    try testing.expectEqualStrings("zh-CN", externalTag(.zh_cn));
    try testing.expectEqualStrings("en-US", externalTag(.en_us));
    try testing.expectEqual(.zh_cn, parse("zh_cn").?);
    try testing.expectEqual(.zh_cn, parse("zh-CN").?);
    try testing.expectEqual(.en_us, parse("en_us").?);
    try testing.expectEqual(.en_us, parse("en-US").?);
    try testing.expect(parse("") == null);
    try testing.expect(parse("fr-FR") == null);
}
