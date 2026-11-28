//! Original picker artwork: Remix Icon 4.9.0 via LumaKit; Lucide via gpui-kit-assets 0.11.0.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const control = @import("controls.zig");

pub const Glyph = enum {
    search,
    check,
    chevron_down,
    chevron_right,
    key,
    pin,
    refresh,
    off,
    minimal,
    low,
    medium,
    high,
    xhigh,
    max,

    fn bytes(comptime icon: Glyph) []const u8 {
        return @embedFile("picker_assets/" ++ switch (icon) {
            .search => "search.svg",
            .check => "check.svg",
            .chevron_down => "chevron-down.svg",
            .chevron_right => "chevron-right.svg",
            .key => "RiKey2Line.svg",
            .pin => "RiPushpin2Line.svg",
            .refresh => "RiRefreshLine.svg",
            .off => "RiZzzLine.svg",
            .minimal => "RiLeafLine.svg",
            .low => "RiFlashlightLine.svg",
            .medium => "RiContrastDrop2Line.svg",
            .high => "RiSparkling2Line.svg",
            .xhigh => "RiSparklingLine.svg",
            .max => "RiFireLine.svg",
        });
    }
};

pub fn draw(c: *ui.Context, icon: Glyph, size: f32, color: ui.Color) void {
    switch (icon) {
        inline else => |tag| _ = ui.svg(c, .{
            .key = "model-picker-" ++ @tagName(tag),
            .bytes = Glyph.bytes(tag),
            .size = size,
            .color = color,
        }),
    }
}

pub fn reasoning(effort: ?[]const u8) Glyph {
    const id = effort orelse return .medium;
    if (std.mem.eql(u8, id, "none")) return .off;
    return std.meta.stringToEnum(Glyph, id) orelse .medium;
}

pub fn reasoningColor(c: *ui.Context, effort: ?[]const u8) ui.Color {
    const colors = control.kit.tokens(c);
    return switch (reasoning(effort)) {
        .off, .minimal, .low => colors.info,
        .xhigh, .max => colors.warning,
        else => colors.primary,
    };
}

/// Compose an SVG over the icon space of the existing NanoUI button.
pub fn button(
    c: *ui.Context,
    r: control.Roles,
    key: []const u8,
    label: []const u8,
    icon: Glyph,
    outlined: bool,
    disabled: bool,
) ui.Interaction {
    const size: f32 = 12;
    const gap: f32 = 4;
    const inset: f32 = 6;
    ui.key(c, key);
    const box = ui.div(c).row();
    defer box.end();
    const index: u32 = @intCast(c.nodes.items.len);
    const hit = control.button(c, r, "action", label, "", .{
        .size = .xs,
        .variant = if (outlined) .default else .ghost,
        .disabled = disabled,
    });
    const style = &c.node(index).style;
    style.padding.left = inset + size + gap;
    style.padding.right = inset;
    const glyph = ui.div(c).absolute().offset(inset, (22 - size) / 2)
        .size(size, size).opacity(style.opacity);
    defer glyph.end();
    draw(c, icon, size, r.text_default);
    return hit;
}
