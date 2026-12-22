//! Embeddable NanoUI Markdown editor. The host retains document and file ownership.
const native = @import("zig_kit_design").native;

pub const Editor = @import("state.zig").Editor;
pub const Mode = @import("zig_kit_note").Mode;
pub const commands = @import("commands.zig");
pub const Command = commands.Command;
pub const document = @import("document.zig");
pub const toolbar = @import("toolbar.zig");
pub const table_commands = @import("table_commands.zig");
pub const language_menu = @import("language_menu.zig");
pub const formula_dialog = @import("formula_dialog.zig");
pub const link_dialog = @import("link_dialog.zig");
pub const live = @import("live.zig");
pub const reading = @import("reading.zig");
pub const format_toolbar = @import("format_toolbar.zig");

pub fn nativeComposing(window: ?*native.Window) bool {
    if (@import("builtin").os.tag != .windows) return false;
    return if (window) |w| @import("win_ime.zig").composing(w) else false;
}

test {
    _ = @import("editor.zig");
    _ = @import("inline.zig");
    _ = @import("inline_color.zig");
    _ = language_menu;
    _ = formula_dialog;
    _ = link_dialog;
    _ = toolbar;
}
