//! Transient NanoUI state for an editor embedded by a document-owning host.
const std = @import("std");
const design = @import("zig_kit_design");
const ui = design.native.ui;
const note = @import("zig_kit_note");
const document = @import("document.zig");
const pane = @import("editor.zig");
const commands = @import("commands.zig");
const Palette = design.yoru.Palette;
const Colors = design.code_themes.Colors;

pub const Editor = struct {
    doc: ?*note.Document = null,
    identity: ?note.Identity = null,
    editing: bool = false,
    mode: note.Mode = .preview,
    before_split: note.Mode = .preview,
    toolbar: bool = true,
    blocked: bool = false,
    native_composing: bool = false,
    on_change: ?struct { ctx: *anyopaque, call: *const fn (*anyopaque) void } = null,
    placeholder: []const u8 = "开始书写，或从菜单选择模板",
    code_colors: ?Colors = null,
    notice: []const u8 = "",
    stats: pane.Stats = .{},
    source_field: ui.TextBuffer = .{},
    source_revision: ?u64 = null,
    live: document.State = .{},
    visible_offset: usize = 0,
    paper_rect: ui.Rect = .{},
    reveal_offset: ?usize = null,
    search_current: ?note.Range = null,
    search_hits: []const note.Range = &.{},
    paragraph_menu: @import("format_toolbar.zig").ParagraphMenu = .{},
    color_menu: @import("color_menu.zig").State = .{},
    link_dialog: @import("link_dialog.zig").State = .{},
    formula_dialog: @import("formula_dialog.zig").State = .{},
    diagram_dialog: @import("diagram_dialog.zig").State = .{},
    language_menu: @import("language_menu.zig").State = .{},
    table_picker: @import("table_picker.zig").State = .{},
    table_at: ?struct { range: note.Range, target: note.Target } = null,
    table_result: @import("table_picker.zig").Result = .none,
    image_request: ?note.Target = null,

    pub fn deinit(e: *Editor) void {
        e.live.reset();
        e.source_field.deinit();
        e.link_dialog.deinit();
        e.formula_dialog.deinit();
        e.diagram_dialog.deinit();
        e.language_menu.deinit();
        e.table_picker.deinit();
        e.* = .{};
    }

    /// The host owns the document and mode/selection on tab changes.
    pub fn bind(e: *Editor, doc: ?*note.Document) void {
        const identity = if (doc) |d| d.target().identity else null;
        e.doc = doc;
        e.editing = doc != null;
        if (std.meta.eql(e.identity, identity)) return;
        e.identity = identity;
        e.stats = .init(e.text());
        e.search_current = null;
        e.search_hits = &.{};
        e.source_revision = null;
        e.table_at = null;
        e.table_result = .none;
        e.paragraph_menu.open = false;
        e.color_menu.open = false;
        e.link_dialog.open = false;
        e.formula_dialog.open = false;
        e.diagram_dialog.open = false;
        e.language_menu.open = false;
        e.image_request = null;
        e.notice = "";
    }

    pub fn text(e: *const Editor) []const u8 {
        return if (e.doc) |d| d.text() else "";
    }

    pub fn target(e: *const Editor) note.Target {
        return if (e.doc) |d| d.target() else .{
            .identity = .{ .id = 0, .generation = 0 },
            .revision = 0,
            .selection = .{ .anchor = 0, .caret = 0 },
        };
    }

    pub fn key(e: *const Editor) u64 {
        return e.target().identity.id;
    }

    pub fn select(e: *Editor, selection: note.Selection) !void {
        const doc = e.doc orelse return error.NoDocument;
        try doc.select(selection);
    }

    pub fn changed(e: *Editor) void {
        e.search_current = null;
        e.stats = .init(e.text());
        if (e.on_change) |observer| observer.call(observer.ctx);
    }

    pub fn codeColors(e: *const Editor, palette: *const Palette) Colors {
        return e.code_colors orelse design.code_themes.resolve(0, palette);
    }

    pub fn inputBlocked(e: *const Editor) bool {
        return e.blocked or e.table_at != null;
    }

    pub fn popupOpen(e: *const Editor) bool {
        return e.table_at != null or e.link_dialog.open or e.formula_dialog.open or e.diagram_dialog.open or e.language_menu.open;
    }

    pub fn inputComposing(e: *const Editor, c: *ui.Context) bool {
        if (e.native_composing or e.live.composing or
            (if (c.edits.getPtr(c.focus)) |edit| edit.marked != null else false)) return true;
        for (c.input.ops) |op| if (op == .set_marked and op.set_marked.text.len != 0) return true;
        return false;
    }

    pub fn toggle(e: *Editor, mode: note.Mode) void {
        if (!e.editing or e.live.composing) return;
        if (e.mode == .preview) document.syncPreviewSelection(e);
        if (mode == .split and e.mode != .split) e.before_split = e.mode;
        e.mode = if (e.mode != mode) mode else if (mode == .split) e.before_split else .edit;
        document.restoreSelection(e, e.target().selection);
        if (e.mode == .preview) {
            e.source_field.deinit();
            e.source_revision = null;
        } else e.source_field.focus();
    }

    pub fn focus(e: *Editor, c: *ui.Context) void {
        if (e.mode == .preview and e.live.caret == null) e.live.activate(0);
        const field = if (e.mode == .preview) &e.live.field else &e.source_field;
        field.focus();
        c.focus = field.last_id;
    }

    pub fn takeImageRequest(e: *Editor) ?note.Target {
        const request = e.image_request;
        e.image_request = null;
        return request;
    }

    pub fn acceptImage(e: *Editor, captured: note.Target, path: []const u8) void {
        const now = e.target();
        const dialog = &e.link_dialog;
        if (!dialog.open or dialog.kind != .image or dialog.tab != captured.identity.id or
            dialog.revision != captured.revision or !std.meta.eql(now.identity, captured.identity) or
            now.revision != captured.revision) return;
        dialog.address.set(path);
        if (!std.mem.eql(u8, dialog.address.text(), path)) e.notice = "内存不足，无法载入图片路径";
    }

    pub fn before(e: *Editor, c: *ui.Context) void {
        const picking_table = e.table_at != null;
        commands.finishTablePicker(e, c);
        if (!picking_table and !e.blocked) commands.handleShortcut(e, c);
    }

    pub fn toolbarView(e: *Editor, c: *ui.Context, p: *const Palette) void {
        @import("format_toolbar.zig").draw(e, c, p);
    }

    pub fn draw(e: *Editor, c: *ui.Context, p: *const Palette, width: f32) void {
        pane.draw(e, c, p, width);
    }

    pub fn statusInfo(e: *const Editor, c: *ui.Context, p: *const Palette, width: f32) void {
        pane.statusInfo(e, c, p, width);
    }

    pub fn overlays(e: *Editor, c: *ui.Context, p: *const Palette) void {
        @import("format_toolbar.zig").drawParagraphPopup(e, c, p);
        @import("color_menu.zig").draw(e, c, p);
        @import("link_dialog.zig").draw(e, c, p);
        @import("formula_dialog.zig").draw(e, c, p);
        @import("language_menu.zig").draw(e, c, p);
        @import("toolbar.zig").draw(e, c, p);
        commands.drawTablePicker(e, c, p);
    }

    pub fn drawDiagram(e: *Editor, c: *ui.Context, p: *const Palette) void {
        @import("diagram_dialog.zig").draw(e, c, p);
    }
};
