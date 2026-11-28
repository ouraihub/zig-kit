//! Small adapters around the pinned NanoUI controls.
const std = @import("std");
const design = @import("zig_kit_design");
const ui = design.native.ui;
pub const kit = design.native.kit;
pub const Roles = design.theme.Roles;
pub const space = design.tokens.space;

pub const reading: ui.TextStyle = .{ .size = 14, .wrap = true };
pub const radius: f32 = 8;
pub const content_width: f32 = design.tokens.size.settings_content;

pub fn label(c: *ui.Context, text: []const u8, color: ui.Color) void {
    var style = design.tokens.text.metadata;
    style.color = color;
    ui.text(c, text, style);
}

pub fn line(c: *ui.Context, text: []const u8, color: ui.Color, size: f32) void {
    ui.text(c, text, .{ .size = size, .color = color, .truncate = .ellipsis });
}

/// A UTF-8 prefix of host-supplied UTF-8 text, for display only.
pub fn preview(text: []const u8, limit: usize) []const u8 {
    if (text.len <= limit) return text;
    var end = limit;
    while (end != 0 and (text[end] & 0xc0) == 0x80) end -= 1;
    return text[0..end];
}

pub fn short(c: *ui.Context, text: []const u8, limit: usize) []const u8 {
    const head = preview(text, limit);
    return if (head.len == text.len) head else c.print("{s}…", .{head});
}

/// Kit supplies the visuals; add focus, escaped overflow, and a named semantic button.
pub fn button(
    c: *ui.Context,
    r: Roles,
    key: []const u8,
    title: []const u8,
    name: []const u8,
    opts: kit.ButtonOptions,
) ui.Interaction {
    ui.key(c, key);
    const index: u32 = @intCast(c.nodes.items.len);
    var result = kit.button(c, title, opts);
    if (title.len != 0 and opts.icon.len == 0 and !opts.loading) {
        const caption = c.node(c.node(index).first_child);
        caption.content.text.style.truncate = .ellipsis;
    }
    if (!opts.disabled and !opts.loading) {
        const hit = c.interact(index, .{ .focusable = true });
        result.clicked = result.clicked or hit.clicked;
        result.focused = hit.focused;
        if (hit.focused) {
            c.node(index).style.border = r.accent;
            c.node(index).style.border_width = 2;
        }
    } else {
        c.node(index).interactive = false;
    }
    if (result.clicked) c.changed = true;
    ui.access.describe(c, index, .{
        .label = if (name.len == 0) title else name,
        .enabled = !opts.disabled and !opts.loading,
        .selected = opts.selected,
    });
    return result;
}

pub fn icon(
    c: *ui.Context,
    r: Roles,
    key: []const u8,
    symbol: []const u8,
    name: []const u8,
    disabled: bool,
) ui.Interaction {
    return button(c, r, key, "", name, .{
        .size = .sm,
        .icon = symbol,
        .variant = .ghost,
        .disabled = disabled,
        .tooltip = name,
    });
}

pub fn fieldFocused(c: *ui.Context, field: *const ui.TextBuffer) bool {
    return field.last_id != 0 and c.focus == field.last_id;
}

pub fn composing(c: *ui.Context, field: *const ui.TextBuffer) bool {
    return fieldFocused(c, field) and
        (if (c.edits.getPtr(field.last_id)) |edit| edit.marked != null else false);
}

pub fn resetEditor(c: *ui.Context, field: *ui.TextBuffer) void {
    if (field.last_id != 0) _ = c.edits.remove(field.last_id);
    field.want_selection = null;
    field.want_caret = field.text().len;
}

pub fn popupWidth(width: f32, wanted: f32) f32 {
    return @max(1, @min(wanted, width - 2 * space.xs));
}

pub fn popupHeight(c: *ui.Context) f32 {
    return std.math.clamp(c.size.h - 160, 64, 288);
}

test "display limits leave multibyte input intact" {
    try std.testing.expectEqualStrings("a", preview("a聊天", 3));
    try std.testing.expectEqualStrings("a聊", preview("a聊天", 4));
    try std.testing.expectEqualStrings("a聊天", preview("a聊天", 8));
}
