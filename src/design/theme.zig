const ui = @import("nanoui").ui;
const locale = @import("locale.zig");
const yoru = @import("yoru.zig");
pub const Preset = enum {
    light,
    dark,
    high_contrast_light,
    high_contrast_dark,
    minimal_light,
    minimal_dark,
    warm_light,
    warm_dark,
    yoru_xuan,
    yoru_snow,
    yoru_mist,
    yoru_lilac,
    yoru_rouge,
    yoru_celadon,
    yoru_letter,
    yoru_mo,
    yoru_sea,
    yoru_rime,
    yoru_dusk,
    yoru_pine,
    yoru_lacquer,
    yoru_lamplight,

    pub fn roles(preset: Preset) Roles {
        if (yoruId(preset)) |id| return yoru.get(id).roles();
        const palette = switch (preset) {
            .light => palettes.light,
            .dark => palettes.dark,
            .high_contrast_light => palettes.high_contrast_light,
            .high_contrast_dark => palettes.high_contrast_dark,
            .minimal_light => palettes.minimal_light,
            .minimal_dark => palettes.minimal_dark,
            .warm_light => palettes.warm_light,
            .warm_dark => palettes.warm_dark,
            else => unreachable,
        };
        return .{
            .dark = palette.dark,
            .workspace_bg = .hex(palette.workspace),
            .header_bg = .hex(palette.header),
            .sidebar_bg = .hex(palette.sidebar),
            .elevated_bg = .hex(palette.elevated),
            .control_bg = .hex(palette.control),
            .control_hover = .hex(palette.hover),
            .border_muted = .hex(palette.border),
            .border_strong = .hex(palette.strong),
            .text_default = .hex(palette.text),
            .text_muted = .hex(palette.muted),
            .text_subtle = .hex(palette.hint),
            .accent = .hex(palette.accent),
            .primary_bg = .hex(palette.solid),
            .primary_hover = .hex(palette.accent_hover),
            .primary_text = .hex(palette.on_accent),
            .danger = .hex(palette.danger),
            .success = .hex(palette.success),
        };
    }
};

pub fn yoruId(preset: Preset) ?yoru.Id {
    return switch (preset) {
        .yoru_xuan => .xuan,
        .yoru_snow => .snow,
        .yoru_mist => .mist,
        .yoru_lilac => .lilac,
        .yoru_rouge => .rouge,
        .yoru_celadon => .celadon,
        .yoru_letter => .letter,
        .yoru_mo => .mo,
        .yoru_sea => .sea,
        .yoru_rime => .rime,
        .yoru_dusk => .dusk,
        .yoru_pine => .pine,
        .yoru_lacquer => .lacquer,
        .yoru_lamplight => .lamplight,
        else => null,
    };
}

pub const Density = enum {
    compact,
    comfortable,

    pub fn zoom(density: Density) f32 {
        return switch (density) {
            .compact => 0.92,
            .comfortable => 1,
        };
    }
};

pub const Reading = struct {
    size: u8 = 16,
    line_height: u16 = 175,
    width: u16 = 780,
    body_font: enum { theme, sans, serif, kai } = .theme,
    code_font: enum { theme, consolas, cascadia, jetbrains } = .theme,
    line_numbers: bool = true,
    animation: enum { fade, none } = .fade,
    status_position: enum { bottom, top } = .bottom,
    numbering: bool = false,
    status: bool = true,
    toolbar: bool = false,
    outline: bool = true,
    tabs: enum { top, side } = .top,
};

/// Typed values only: no executable styles or borrowed CSS in saved preferences.
pub const Styles = struct {
    accent: ?u24 = null,
    primary: ?u24 = null,
    paper: ?u24 = null,
    ink: ?u24 = null,
    heading_spacing: i8 = 0,
};

pub const Appearance = struct {
    preset: Preset = .light,
    follow_system: bool = false,
    system_light: Preset = .light,
    system_dark: Preset = .dark,
    density: Density = .comfortable,
    accent: ?u24 = null,
    locale: locale.Locale = .zh_cn,
    code_theme: @import("code_themes.zig").Id = .follow,
    reading: Reading = .{},
    styles: Styles = .{},

    pub fn valid(a: Appearance) bool {
        const r = a.reading;
        return r.size >= 12 and r.size <= 32 and r.line_height >= 120 and
            r.line_height <= 240 and r.width >= 400 and r.width <= 1200 and
            a.styles.heading_spacing >= -2 and a.styles.heading_spacing <= 8 and
            !a.system_light.roles().dark and a.system_dark.roles().dark;
    }

    pub fn activePreset(a: Appearance, system_dark: bool) Preset {
        if (!a.follow_system) return a.preset;
        return if (system_dark) a.system_dark else a.system_light;
    }

    pub fn roles(a: Appearance, system_dark: bool) Roles {
        var result = a.activePreset(system_dark).roles();
        if (a.styles.paper) |paper| result.workspace_bg = .hex(paper);
        if (a.styles.ink) |ink| result.text_default = .hex(ink);
        if (a.styles.accent != null or a.accent != null) {
            const fill = if (a.styles.accent) |custom| ui.Color.hex(custom) else accentColor(a.accent.?, result.dark);
            result.accent = fill;
            result.primary_bg = fill;
            result.primary_hover = fill;
            result.primary_text = onAccent(fill);
        }
        if (a.styles.primary) |primary| {
            result.primary_bg = .hex(primary);
            result.primary_hover = result.primary_bg.mix(result.text_default, 0.1);
            result.primary_text = onAccent(result.primary_bg);
        }
        return result;
    }
};

const AccentPreset = struct { label: []const u8, light: u24, dark: u24 };

// Stable stored values are the light variants; dark variants are presentation only.
pub const accent_presets = [_]AccentPreset{
    .{ .label = "朱红", .light = 0xae3224, .dark = 0xff9c89 },
    .{ .label = "蓝", .light = 0x215ba5, .dark = 0x8bbeff },
    .{ .label = "绿", .light = 0x256c43, .dark = 0x87d6a2 },
    .{ .label = "黄", .light = 0x7f5b00, .dark = 0xefcb65 },
    .{ .label = "青", .light = 0x006977, .dark = 0x73d5e2 },
    .{ .label = "紫", .light = 0x71409f, .dark = 0xcba6f4 },
    .{ .label = "灰", .light = 0x575b61, .dark = 0xc3c6cc },
};

pub fn accentPreset(value: u24) ?AccentPreset {
    for (accent_presets) |preset| if (preset.light == value) return preset;
    return null;
}

pub fn accentColor(value: u24, dark: bool) ui.Color {
    if (dark) if (accentPreset(value)) |preset| return .hex(preset.dark);
    return .hex(value);
}

pub fn onAccent(color: ui.Color) ui.Color {
    return if (color.r * 0.299 + color.g * 0.587 + color.b * 0.114 > 0.502)
        .black
    else
        .white;
}

pub const Roles = struct {
    dark: bool,
    workspace_bg: ui.Color,
    header_bg: ui.Color,
    sidebar_bg: ui.Color,
    elevated_bg: ui.Color,
    control_bg: ui.Color,
    control_hover: ui.Color,
    border_muted: ui.Color,
    border_strong: ui.Color,
    text_default: ui.Color,
    text_muted: ui.Color,
    text_subtle: ui.Color,
    accent: ui.Color,
    primary_bg: ui.Color,
    primary_hover: ui.Color,
    primary_text: ui.Color,
    danger: ui.Color,
    success: ui.Color,

    pub fn native(r: Roles) ui.Theme {
        return .{
            .dark = r.dark,
            .background = r.workspace_bg,
            .surface = r.control_bg,
            .surface_hover = r.control_hover,
            .text = r.text_default,
            .muted = r.text_muted,
            .border = r.border_muted,
            .accent = r.primary_bg,
            .accent_hover = r.primary_hover,
            .accent_text = r.primary_text,
            .track = r.border_strong,
            .knob = r.elevated_bg,
            .danger = r.danger,
            .success = r.success,
            .shadow = .{ .a = if (r.dark) 0.4 else 0.12 },
        };
    }
};

const Palette = struct {
    dark: bool = false,
    workspace: u24,
    header: u24,
    sidebar: u24,
    elevated: u24,
    control: u24,
    hover: u24,
    border: u24,
    strong: u24,
    text: u24,
    muted: u24,
    hint: u24,
    accent: u24,
    solid: u24,
    accent_hover: u24,
    on_accent: u24,
    danger: u24,
    success: u24,
};

const palettes: struct {
    light: Palette,
    dark: Palette,
    high_contrast_light: Palette,
    high_contrast_dark: Palette,
    minimal_light: Palette,
    minimal_dark: Palette,
    warm_light: Palette,
    warm_dark: Palette,
} = .{
    .light = .{
        .workspace = 0xffffff,
        .header = 0xf4f4f5,
        .sidebar = 0xfafafa,
        .elevated = 0xffffff,
        .control = 0xf4f4f5,
        .hover = 0xd4d4d8,
        .border = 0xe4e4e7,
        .strong = 0xd4d4d8,
        .text = 0x27272a,
        .muted = 0x52525b,
        .hint = 0x71717a,
        .accent = 0x2a7314,
        .solid = 0x8dff4f,
        .accent_hover = 0x59d915,
        .on_accent = 0x000000,
        .danger = 0xd02533,
        .success = 0x167230,
    },
    .dark = .{
        .dark = true,
        .workspace = 0x09090b,
        .header = 0x18181b,
        .sidebar = 0x101013,
        .elevated = 0x09090b,
        .control = 0x18181b,
        .hover = 0x27272a,
        .border = 0x27272a,
        .strong = 0x3f3f46,
        .text = 0xf4f4f5,
        .muted = 0xbabac1,
        .hint = 0x71717a,
        .accent = 0x8dff4f,
        .solid = 0x8dff4f,
        .accent_hover = 0x59d915,
        .on_accent = 0x0a0a0a,
        .danger = 0xff4b75,
        .success = 0x41cb66,
    },
    .high_contrast_light = .{
        .workspace = 0xffffff,
        .header = 0xfafafa,
        .sidebar = 0xfafafa,
        .elevated = 0xffffff,
        .control = 0xf4f4f5,
        .hover = 0xdcdce0,
        .border = 0xd4d4d8,
        .strong = 0xa1a1aa,
        .text = 0x18181b,
        .muted = 0x3f3f46,
        .hint = 0x71717a,
        .accent = 0x125c19,
        .solid = 0x8dff4f,
        .accent_hover = 0x59d915,
        .on_accent = 0x000000,
        .danger = 0xb5200d,
        .success = 0x116329,
    },
    .high_contrast_dark = .{
        .dark = true,
        .workspace = 0x000000,
        .header = 0x18181b,
        .sidebar = 0x18181b,
        .elevated = 0x000000,
        .control = 0x000000,
        .hover = 0x27272a,
        .border = 0x52525b,
        .strong = 0xa1a1aa,
        .text = 0xfafafa,
        .muted = 0xe4e4e7,
        .hint = 0xa1a1aa,
        .accent = 0x8dff4f,
        .solid = 0x8dff4f,
        .accent_hover = 0x59d915,
        .on_accent = 0x000000,
        .danger = 0xff4b75,
        .success = 0x41cb66,
    },
    .minimal_light = .{
        .workspace = 0xffffff,
        .header = 0xfafbfc,
        .sidebar = 0xfafbfc,
        .elevated = 0xffffff,
        .control = 0xffffff,
        .hover = 0xe1e6eb,
        .border = 0xe0e3e7,
        .strong = 0xc8cfd6,
        .text = 0x1d252d,
        .muted = 0x515961,
        .hint = 0x68727d,
        .accent = 0x246b47,
        .solid = 0x246b47,
        .accent_hover = 0x1e593b,
        .on_accent = 0xffffff,
        .danger = 0xb03645,
        .success = 0x16734d,
    },
    .minimal_dark = .{
        .dark = true,
        .workspace = 0x1c1f22,
        .header = 0x1a1d20,
        .sidebar = 0x1c1f22,
        .elevated = 0x282e32,
        .control = 0x20252a,
        .hover = 0x384149,
        .border = 0x30363c,
        .strong = 0x40474f,
        .text = 0xeceef1,
        .muted = 0xb1b7bf,
        .hint = 0x919ba7,
        .accent = 0xa2d7b7,
        .solid = 0xa2d7b7,
        .accent_hover = 0xb8e2c8,
        .on_accent = 0x14291f,
        .danger = 0xf2a0ae,
        .success = 0x96d2b0,
    },
    .warm_light = .{
        .workspace = 0xf2e6cd,
        .header = 0xebdcbf,
        .sidebar = 0xebdcbf,
        .elevated = 0xfffaef,
        .control = 0xfffaef,
        .hover = 0xe5d5b7,
        .border = 0xbeab8b,
        .strong = 0xbeab8b,
        .text = 0x282521,
        .muted = 0x645e54,
        .hint = 0x645e54,
        .accent = 0xae3224,
        .solid = 0xae3224,
        .accent_hover = 0xae3224,
        .on_accent = 0xffffff,
        .danger = 0xb01c45,
        .success = 0x256c43,
    },
    .warm_dark = .{
        .dark = true,
        .workspace = 0x1e1d1b,
        .header = 0x2b2a27,
        .sidebar = 0x2b2a27,
        .elevated = 0x242321,
        .control = 0x242321,
        .hover = 0x393733,
        .border = 0x53504a,
        .strong = 0x45423c,
        .text = 0xeeece7,
        .muted = 0xb8b5ad,
        .hint = 0xb8b5ad,
        .accent = 0xff9c89,
        .solid = 0xff9c89,
        .accent_hover = 0xff9c89,
        .on_accent = 0x1e1d1b,
        .danger = 0xff8db0,
        .success = 0x87d6a2,
    },
};
