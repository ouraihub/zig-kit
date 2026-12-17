//! Yoru code themes in menu order. Missing light variants use the dark palette.
const std = @import("std");
const Color = @import("nanoui").ui.Color;
const Palette = @import("yoru.zig").Palette;

/// Ordinals match resolve/index. Keep persisted names and menu order stable.
pub const Id = enum {
    follow,
    cinnabar,
    github,
    xcode,
    one,
    vitesse,
    catppuccin,
    tokyo_night,
    rose_pine,
    kanagawa,
    everforest,
    gruvbox,
    solarized,
    nord,
    dracula,
    monokai,
};

pub const Colors = struct {
    bg: Color,
    fg: Color,
    faint: Color,
    selection: Color,
    comment: Color,
    keyword: Color,
    string: Color,
    number: Color,
    func: Color,
    typ: Color,
    className: Color,
    builtin: Color,
    variable: Color,
    property: Color,
    params: Color,
    tag: Color,
    attr: Color,
    literal: Color,
    meta: Color,
    regexp: Color,
    section: Color,
    punct: Color,
};
pub const Entry = struct {
    id: []const u8,
    name: []const u8,
    light: ?Colors = null,
    dark: Colors,
};

pub fn index(id: []const u8) ?usize {
    if (std.mem.eql(u8, id, "follow")) return 0;
    for (&all, 1..) |*entry, i| if (std.mem.eql(u8, entry.id, id)) return i;
    return null;
}
pub fn idFor(i: usize) []const u8 {
    return if (i == 0) "follow" else all[i - 1].id;
}

pub fn resolve(i: usize, p: *const Palette) Colors {
    if (i != 0) {
        const row = &all[i - 1];
        return if (p.dark) row.dark else row.light orelse row.dark;
    }
    return .{
        .bg = p.code_block_bg,
        .fg = p.ink,
        .faint = p.ink_faint,
        .selection = p.selection,
        .comment = p.syn_comment,
        .keyword = p.syn_keyword,
        .string = p.syn_string,
        .number = p.syn_number,
        .func = p.syn_function,
        .typ = p.syn_type,
        .className = p.syn_type,
        .builtin = p.syn_type,
        .variable = p.syn_variable,
        .property = p.syn_variable,
        .params = p.syn_variable,
        .tag = p.syn_tag,
        .attr = p.syn_attr,
        .literal = p.syn_keyword,
        .meta = p.syn_comment,
        .regexp = p.syn_string,
        .section = p.syn_keyword,
        .punct = p.ink,
    };
}

fn colors(rgb: [22]u24, selection_alpha: f32) Colors {
    @setEvalBranchQuota(3000);
    var result: Colors = undefined;
    inline for (@typeInfo(Colors).@"struct".field_names, rgb) |field, hex| {
        @field(result, field) = Color.hex(hex);
    }
    result.selection = result.selection.alpha(selection_alpha);
    return result;
}

pub const all = [_]Entry{
    .{
        .id = "cinnabar",
        .name = "朱墨 Cinnabar",
        .light = colors(.{
            0xf5f3ee, 0x2b2a27, 0xa09b90, 0xb0412e,
            0x8b877d, 0xb0412e, 0x5a6e46, 0x8f5a26,
            0x24477a, 0x3b6a70, 0x3b6a70, 0x3b6a70,
            0x2b2a27, 0x4f4b45, 0x2b2a27, 0xb0412e,
            0x8f5a26, 0xb0412e, 0x8a857b, 0x5a6e46,
            0xb0412e, 0x8a857b,
        }, 0.14),
        .dark = colors(.{
            0x1c1b19, 0xe2ded5, 0x6b675f, 0xe8735b,
            0x757067, 0xe8735b, 0xa9b98e, 0xd6a06a,
            0x8fb0dc, 0x86b9b4, 0x86b9b4, 0x86b9b4,
            0xe2ded5, 0xc9c3b8, 0xe2ded5, 0xe8735b,
            0xd6a06a, 0xe8735b, 0x8a857b, 0xa9b98e,
            0xe8735b, 0x8a857b,
        }, 0.22),
    },
    .{
        .id = "github",
        .name = "GitHub",
        .light = colors(.{
            0xf6f8fa, 0x1f2328, 0x8c959f, 0x0969da,
            0x6e7781, 0xcf222e, 0x0a3069, 0x0550ae,
            0x8250df, 0xcf222e, 0x8250df, 0x953800,
            0x953800, 0x0550ae, 0x1f2328, 0x116329,
            0x0550ae, 0x0550ae, 0x0550ae, 0x116329,
            0x0550ae, 0x1f2328,
        }, 0.16),
        .dark = colors(.{
            0x161b22, 0xe6edf3, 0x6e7681, 0x388bfd,
            0x8b949e, 0xff7b72, 0xa5d6ff, 0x79c0ff,
            0xd2a8ff, 0xff7b72, 0xd2a8ff, 0xffa657,
            0xffa657, 0x79c0ff, 0xe6edf3, 0x7ee787,
            0x79c0ff, 0x79c0ff, 0x79c0ff, 0x7ee787,
            0x79c0ff, 0xe6edf3,
        }, 0.3),
    },
    .{
        .id = "xcode",
        .name = "Xcode",
        .light = colors(.{
            0xf7f7f9, 0x262626, 0x8e8e96, 0x0063e1,
            0x5d6c79, 0x9b2393, 0xc41a16, 0x1c00cf,
            0x326d74, 0x0b4f79, 0x0b4f79, 0x3900a0,
            0x262626, 0x6c36a9, 0x262626, 0x9b2393,
            0x815f03, 0x9b2393, 0x643820, 0xc41a16,
            0x9b2393, 0x262626,
        }, 0.16),
        .dark = colors(.{
            0x1f1f24, 0xdfdfe0, 0x747478, 0x648cdc,
            0x7f8c98, 0xfc5fa3, 0xfc6a5d, 0xd0bf69,
            0x67b7a4, 0x5dd8ff, 0x5dd8ff, 0xd0a8ff,
            0xdfdfe0, 0xa167e6, 0xdfdfe0, 0xfc5fa3,
            0xbf8555, 0xfc5fa3, 0xfd8f3f, 0xfc6a5d,
            0xfc5fa3, 0xdfdfe0,
        }, 0.3),
    },
    .{
        .id = "one",
        .name = "Atom One",
        .light = colors(.{
            0xfafafa, 0x383a42, 0x8e8f96, 0x4078f2,
            0xa0a1a7, 0xa626a4, 0x50a14f, 0x986801,
            0x4078f2, 0xc18401, 0xc18401, 0xc18401,
            0xe45649, 0xe45649, 0x383a42, 0xe45649,
            0x986801, 0x0184bb, 0x4078f2, 0x0184bb,
            0xe45649, 0x383a42,
        }, 0.16),
        .dark = colors(.{
            0x282c34, 0xabb2bf, 0x6b7387, 0x3e4451,
            0x5c6370, 0xc678dd, 0x98c379, 0xd19a66,
            0x61afef, 0xe5c07b, 0xe5c07b, 0xe5c07b,
            0xe06c75, 0xe06c75, 0xabb2bf, 0xe06c75,
            0xd19a66, 0x56b6c2, 0x61afef, 0x56b6c2,
            0xe06c75, 0xabb2bf,
        }, 1),
    },
    .{
        .id = "vitesse",
        .name = "Vitesse",
        .light = colors(.{
            0xf8f8f7, 0x393a34, 0x949e94, 0x1e754f,
            0xa0ada0, 0x1e754f, 0xb56959, 0x2f798a,
            0x59873a, 0x2e8f82, 0x2e8f82, 0xab5959,
            0xb07d48, 0x998418, 0xb07d48, 0x1e754f,
            0xb07d48, 0x1e754f, 0xa65e2b, 0xab5e3f,
            0x1e754f, 0x999999,
        }, 0.14),
        .dark = colors(.{
            0x121212, 0xdbd7ca, 0x6a6a6a, 0x4d9375,
            0x758575, 0x4d9375, 0xc98a7d, 0x4c9a91,
            0x80a665, 0x5da994, 0x5da994, 0xcb7676,
            0xbd976a, 0xb8a965, 0xbd976a, 0x4d9375,
            0xbd976a, 0x4d9375, 0xe6cc77, 0xc4704f,
            0x4d9375, 0x666666,
        }, 0.25),
    },
    .{
        .id = "catppuccin",
        .name = "Catppuccin",
        .light = colors(.{
            0xeff1f5, 0x4c4f69, 0x8c8fa1, 0x7c7f93,
            0x7c7f93, 0x8839ef, 0x40a02b, 0xfe640b,
            0x1e66f5, 0xdf8e1d, 0xdf8e1d, 0xd20f39,
            0x4c4f69, 0x7287fd, 0xe64553, 0x1e66f5,
            0xdf8e1d, 0xfe640b, 0xfe640b, 0xea76cb,
            0xd20f39, 0x7c7f93,
        }, 0.22),
        .dark = colors(.{
            0x1e1e2e, 0xcdd6f4, 0x6c7086, 0x9399b2,
            0x9399b2, 0xcba6f7, 0xa6e3a1, 0xfab387,
            0x89b4fa, 0xf9e2af, 0xf9e2af, 0xf38ba8,
            0xcdd6f4, 0xb4befe, 0xeba0ac, 0x89b4fa,
            0xf9e2af, 0xfab387, 0xfab387, 0xf5c2e7,
            0xf38ba8, 0x9399b2,
        }, 0.25),
    },
    .{
        .id = "tokyo-night",
        .name = "Tokyo Night",
        .light = colors(.{
            0xe6e7ed, 0x3760bf, 0x8990b3, 0x2e7de9,
            0x848cb5, 0x9854f1, 0x587539, 0xb15c00,
            0x2e7de9, 0x188092, 0x188092, 0x188092,
            0x3760bf, 0x387068, 0x8c6c3e, 0xf52a65,
            0x9854f1, 0xb15c00, 0x006a83, 0x2e5857,
            0x2e7de9, 0x006a83,
        }, 0.18),
        .dark = colors(.{
            0x1a1b26, 0xc0caf5, 0x5b6490, 0x2e3c64,
            0x565f89, 0xbb9af7, 0x9ece6a, 0xff9e64,
            0x7aa2f7, 0x2ac3de, 0x2ac3de, 0x2ac3de,
            0xc0caf5, 0x73daca, 0xe0af68, 0xf7768e,
            0xbb9af7, 0xff9e64, 0x7dcfff, 0xb4f9f8,
            0x7aa2f7, 0x89ddff,
        }, 1),
    },
    .{
        .id = "rose-pine",
        .name = "Rosé Pine",
        .light = colors(.{
            0xfffaf3, 0x575279, 0x9893a5, 0x575279,
            0x9893a5, 0x286983, 0xea9d34, 0xd7827e,
            0xd7827e, 0x56949f, 0x56949f, 0xb4637a,
            0x575279, 0x56949f, 0x907aa9, 0x56949f,
            0x907aa9, 0xd7827e, 0x907aa9, 0xb4637a,
            0xb4637a, 0x797593,
        }, 0.12),
        .dark = colors(.{
            0x1f1d2e, 0xe0def4, 0x6e6a86, 0x403d52,
            0x6e6a86, 0x3e8fb0, 0xf6c177, 0xebbcba,
            0xebbcba, 0x9ccfd8, 0x9ccfd8, 0xeb6f92,
            0xe0def4, 0x9ccfd8, 0xc4a7e7, 0x9ccfd8,
            0xc4a7e7, 0xebbcba, 0xc4a7e7, 0xeb6f92,
            0xeb6f92, 0x908caa,
        }, 1),
    },
    .{
        .id = "kanagawa",
        .name = "Kanagawa",
        .light = colors(.{
            0xf2ecbc, 0x545464, 0x8a8980, 0x4d699b,
            0x8a8980, 0x624c83, 0x6f894e, 0xb35b79,
            0x4d699b, 0x597b75, 0x597b75, 0x6693bf,
            0x545464, 0x77713f, 0x5d57a3, 0x4d699b,
            0x77713f, 0xcc6d00, 0xc84053, 0x836f4a,
            0x4d699b, 0x4e8ca2,
        }, 0.18),
        .dark = colors(.{
            0x1f1f28, 0xdcd7ba, 0x727169, 0x2d4f67,
            0x727169, 0x957fb8, 0x98bb6c, 0xd27e99,
            0x7e9cd8, 0x7aa89f, 0x7aa89f, 0x7fb4ca,
            0xdcd7ba, 0xe6c384, 0xb8b4d0, 0x7e9cd8,
            0xe6c384, 0xffa066, 0xe46876, 0xc0a36e,
            0x7e9cd8, 0x9cabca,
        }, 1),
    },
    .{
        .id = "everforest",
        .name = "Everforest",
        .light = colors(.{
            0xfdf6e3, 0x5c6a72, 0x939f91, 0x8da101,
            0x939f91, 0xf85552, 0x8da101, 0xdf69ba,
            0x35a77c, 0xdfa000, 0xdfa000, 0x3a94c5,
            0x5c6a72, 0x3a94c5, 0x5c6a72, 0xf57d26,
            0xdfa000, 0xdf69ba, 0x35a77c, 0x35a77c,
            0xf57d26, 0x829181,
        }, 0.18),
        .dark = colors(.{
            0x2d353b, 0xd3c6aa, 0x7a8478, 0x475258,
            0x859289, 0xe67e80, 0xa7c080, 0xd699b6,
            0x83c092, 0xdbbc7f, 0xdbbc7f, 0x7fbbb3,
            0xd3c6aa, 0x7fbbb3, 0xd3c6aa, 0xe69875,
            0xdbbc7f, 0xd699b6, 0x83c092, 0x83c092,
            0xe69875, 0x9da9a0,
        }, 1),
    },
    .{
        .id = "gruvbox",
        .name = "Gruvbox",
        .light = colors(.{
            0xfbf1c7, 0x3c3836, 0x928374, 0x928374,
            0x928374, 0x9d0006, 0x79740e, 0x8f3f71,
            0x427b58, 0xb57614, 0xb57614, 0xaf3a03,
            0x076678, 0x076678, 0x3c3836, 0x076678,
            0x427b58, 0x8f3f71, 0x427b58, 0xaf3a03,
            0xb57614, 0x7c6f64,
        }, 0.25),
        .dark = colors(.{
            0x282828, 0xebdbb2, 0x7c6f64, 0x504945,
            0x928374, 0xfb4934, 0xb8bb26, 0xd3869b,
            0x8ec07c, 0xfabd2f, 0xfabd2f, 0xfe8019,
            0x83a598, 0x83a598, 0xebdbb2, 0x83a598,
            0x8ec07c, 0xd3869b, 0x8ec07c, 0xfe8019,
            0xfabd2f, 0xa89984,
        }, 1),
    },
    .{
        .id = "solarized",
        .name = "Solarized",
        .light = colors(.{
            0xfdf6e3, 0x657b83, 0x93a1a1, 0x93a1a1,
            0x93a1a1, 0x859900, 0x2aa198, 0xd33682,
            0x268bd2, 0xb58900, 0xb58900, 0xcb4b16,
            0x268bd2, 0x268bd2, 0x657b83, 0x268bd2,
            0xb58900, 0x2aa198, 0xcb4b16, 0xdc322f,
            0x268bd2, 0x657b83,
        }, 0.3),
        .dark = colors(.{
            0x002b36, 0x839496, 0x586e75, 0x073642,
            0x586e75, 0x859900, 0x2aa198, 0xd33682,
            0x268bd2, 0xb58900, 0xb58900, 0xcb4b16,
            0x268bd2, 0x268bd2, 0x839496, 0x268bd2,
            0xb58900, 0x2aa198, 0xcb4b16, 0xdc322f,
            0x268bd2, 0x839496,
        }, 1),
    },
    .{
        .id = "nord",
        .name = "Nord",
        .dark = colors(.{
            0x2e3440, 0xd8dee9, 0x677390, 0x434c5e,
            0x616e88, 0x81a1c1, 0xa3be8c, 0xb48ead,
            0x88c0d0, 0x8fbcbb, 0x8fbcbb, 0x88c0d0,
            0xd8dee9, 0xd8dee9, 0xd8dee9, 0x81a1c1,
            0x8fbcbb, 0x81a1c1, 0xd08770, 0xebcb8b,
            0x88c0d0, 0xeceff4,
        }, 1),
    },
    .{
        .id = "dracula",
        .name = "Dracula",
        .dark = colors(.{
            0x282a36, 0xf8f8f2, 0x6272a4, 0x44475a,
            0x6272a4, 0xff79c6, 0xf1fa8c, 0xbd93f9,
            0x50fa7b, 0x8be9fd, 0x8be9fd, 0x8be9fd,
            0xf8f8f2, 0xf8f8f2, 0xffb86c, 0xff79c6,
            0x50fa7b, 0xbd93f9, 0xff79c6, 0xff5555,
            0xbd93f9, 0xf8f8f2,
        }, 1),
    },
    .{
        .id = "monokai",
        .name = "Monokai",
        .dark = colors(.{
            0x272822, 0xf8f8f2, 0x75715e, 0x49483e,
            0x75715e, 0xf92672, 0xe6db74, 0xae81ff,
            0xa6e22e, 0x66d9ef, 0xa6e22e, 0x66d9ef,
            0xf8f8f2, 0xf8f8f2, 0xfd971f, 0xf92672,
            0xa6e22e, 0xae81ff, 0x75715e, 0xe6db74,
            0xa6e22e, 0xf8f8f2,
        }, 1),
    },
};

test "typed choices preserve Inkora menu and file IDs" {
    for (@typeInfo(Id).@"enum".field_names, 0..) |name, i| {
        const saved = idFor(i);
        try std.testing.expectEqual(i, index(saved).?);
        try std.testing.expectEqualStrings(switch (@as(Id, @fromBackingInt(@intCast(i)))) {
            .tokyo_night => "tokyo-night",
            .rose_pine => "rose-pine",
            else => name,
        }, saved);
    }
}

test "light variants, dark fallback and follow are independent of UI theme" {
    const surfaces = @import("yoru.zig").all;
    try std.testing.expectEqual(Color.hex(0xf5f3ee), resolve(1, &surfaces[0]).bg);
    try std.testing.expectEqual(Color.hex(0x1c1b19), resolve(1, &surfaces[7]).bg);
    try std.testing.expectEqual(Color.hex(0x282a36), resolve(14, &surfaces[0]).bg);
    try std.testing.expectEqual(surfaces[0].code_block_bg, resolve(0, &surfaces[0]).bg);
}
