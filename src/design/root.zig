//! Native presentation components. No application state or I/O.
pub const native = @import("nanoui");
const ui = native.ui;

pub const theme = @import("theme.zig");
pub const yoru = @import("yoru.zig");
pub const code_themes = @import("code_themes.zig");
pub const locale = @import("locale.zig");
pub const tokens = @import("tokens.zig");
pub const TextSystem = native.ui.TextSystem;
pub const math_native = @import("math_native.zig");

/// Draws a page heading and its optional secondary text using the active theme.
pub fn pageHeading(c: *ui.Context, roles: theme.Roles, title: []const u8, detail: []const u8) void {
    const column = ui.div(c).column().wFull().gap(tokens.space.xxs);
    defer column.end();
    var title_style = tokens.text.heading;
    title_style.color = roles.text_default;
    ui.text(c, title, title_style);
    if (detail.len != 0) {
        var detail_style = tokens.text.metadata;
        detail_style.color = roles.text_subtle;
        ui.text(c, detail, detail_style);
    }
}

/// Opens a settings row. The caller draws the control, then ends the row.
pub fn settingsRow(c: *ui.Context, roles: theme.Roles, label: []const u8) ui.Div {
    const row = ui.div(c).column().wFull().gap(tokens.space.xs);
    var style = tokens.text.metadata;
    style.color = roles.text_default;
    ui.text(c, label, style);
    return row;
}
