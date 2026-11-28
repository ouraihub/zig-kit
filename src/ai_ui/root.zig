//! LumaKit-style native chat panel. The host owns snapshots and acts on returned intents.
const std = @import("std");
const design = @import("zig_kit_design");
const control = @import("controls.zig");
const picker = @import("model_picker.zig");
const transcript = @import("transcript.zig");
const layers = @import("layers.zig");
const toolbar = @import("composer_toolbar.zig");
const ui = design.native.ui;
const space = design.tokens.space;
const Roles = design.theme.Roles;

pub const ToolOrder = @import("tools.zig").Order;
pub const Activity = @import("zig_kit_activity");
pub const Source = struct { url: []const u8, title: []const u8 };
pub const Attachment = struct { id: i64, name: []const u8, image: bool = false };
pub const AttachmentKind = enum { document, image };
pub const MediaRef = union(enum) {
    draft: i64,
    turn: struct { turn: i64, id: i64 },
    generated: struct { attempt: i64, id: i64 },
};
pub const GeneratedRef = @FieldType(MediaRef, "generated");
/// A null source records a failed decode; these pixels are borrowed for draw only.
pub const Thumbnail = struct { id: i64, pixels: ?ui.ImageSource.Pixels };

pub const Model = struct {
    key: []const u8,
    label: []const u8,
    detail: []const u8,
    provider_id: []const u8 = "",
    provider_name: []const u8 = "",
    route_name: []const u8 = "",
    provider_initial: []const u8 = "",
    has_key: bool = false,
    context_window: ?u32 = null,
    supports_web: bool = false,
    supports_vision: bool = false,
    supports_tools: bool = false,
    efforts: []const []const u8 = &.{},
};

pub const Choice = struct { model: []const u8, effort: ?[]const u8 = null };
pub const Conversation = struct { id: i64, title: []const u8 };
pub const Status = enum { running, completed, failed, cancelled, timeout, interrupted };

pub const Entry = struct {
    id: i64,
    turn: i64,
    input: []const u8,
    output: []const u8,
    model: []const u8,
    effort: ?[]const u8 = null,
    status: Status,
    /// Host-provided fixed label for an active request phase.
    progress: ?[]const u8 = null,
    chosen: bool = false,
    attachments: []const Attachment = &.{},
    sources: []const Source = &.{},
    generated: []const i64 = &.{},
    rounds: []const Activity.Round = &.{},
};

/// Entries are ordered by turn, with each turn's attempts oldest first and contiguous.
/// Notice/detail are sanitized presentation text supplied by the host; all text is UTF-8.
pub const Snapshot = struct {
    conversations: []const Conversation = &.{},
    selected: ?i64 = null,
    title: []const u8 = "新对话",
    models: []const Model = &.{},
    image_models: []const Model = &.{},
    image_model: ?[]const u8 = null,
    draft_attachments: []const Attachment = &.{},
    preview: ?ui.ImageSource = null,
    preview_generation: u64 = 0,
    thumbnails: []const Thumbnail = &.{},
    thumbnail_loading: bool = false,
    toolbar: ToolOrder = .{},
    can_attach: bool = false,
    picking: bool = false,
    web_search: bool = false,
    choice: ?Choice = null,
    default_choice: ?Choice = null,
    recent: []const []const u8 = &.{},
    model_refreshing: bool = false,
    model_refresh_notice: []const u8 = "",
    model_refresh_trace: ?[24]u8 = null,
    entries: []const Entry = &.{},
    context_tokens: ?u64 = null,
    conversation_tokens: ?u64 = null,
    busy: bool = false,
    cancelling: bool = false,
    save_failed: bool = false,
    notice: []const u8 = "",
    detail: []const u8 = "",
};

/// Attempt IDs refer to the currently selected conversation. Revalidate them in the host.
/// Choice strings borrow the current model catalog. Edit strings borrow State until next draw.
/// Apply or copy borrowed payloads before refreshing the catalog or calling draw again.
pub const Intent = union(enum) {
    send,
    stop,
    retry_save,
    new,
    select: i64,
    delete: i64,
    choose: Choice,
    set_default: Choice,
    refresh_models: bool,
    copy_model_refresh_trace,
    retry: i64,
    retry_with: struct { id: i64, model: []const u8 },
    duplicate: i64,
    use_answer: i64,
    delete_answer: i64,
    copy_answer: i64,
    open_settings,
    branch: i64,
    edit_answer: struct { id: i64, expected: []const u8, replacement: []const u8 },
    draft_changed,
    set_toolbar: ToolOrder,
    set_web: bool,
    set_image: ?[]const u8,
    pick_attachment: AttachmentKind,
    remove_attachment: i64,
    open_source: []const u8,
    preview_media: MediaRef,
    load_thumbnail: GeneratedRef,
    close_preview,
};

pub const State = struct {
    draft: ui.TextBuffer = .{},
    history_query: ui.TextBuffer = .{},
    model_picker: picker.Picker = .{},
    editor: layers.Editor = .{},
    layer: layers.Layer = .none,
    selected: ?i64 = null,
    previous_turn: ?i64 = null,
    sources_open: ?i64 = null,
    image_details_open: ?struct { attempt: i64, round: usize } = null,
    usage_open: ?i64 = null,
    details: bool = false,
    draft_marked: bool = false,
    expanded_composer: bool = false,
    anchor: layers.Anchor = .{},
    reset_scroll: bool = true,
    layer_focus: bool = false,

    pub fn deinit(s: *State) void {
        s.draft.deinit();
        s.history_query.deinit();
        s.model_picker.deinit();
        s.editor.deinit();
        s.* = .{};
    }

    /// Draw on the UI thread. The host reads draft and consumes an intent after draw returns;
    /// the panel neither clears a submitted draft nor performs the requested side effect.
    pub fn draw(s: *State, c: *ui.Context, r: Roles, snap: Snapshot, width: f32) ?Intent {
        const outer_theme = c.theme;
        c.theme = r.native();
        defer c.theme = outer_theme;
        if (s.selected != snap.selected) {
            const first_choice = s.selected == null and snap.selected != null and s.layer == .model;
            s.selected = snap.selected;
            s.previous_turn = null;
            s.sources_open = null;
            s.image_details_open = null;
            s.usage_open = null;
            s.details = false;
            s.reset_scroll = true;
            s.draft_marked = false;
            if (s.layer != .none and !first_choice) layers.close(s, c);
            control.resetEditor(c, &s.draft);
        }
        if (!idle(snap)) switch (s.layer) {
            .model,
            .retry_models,
            .tools,
            .customize,
            .image_models,
            .attachments,
            .more,
            .delete_conversation,
            .delete_answer,
            .edit,
            => layers.close(s, c),
            else => {},
        };
        if (snap.detail.len == 0) s.details = false;
        const blocked = s.layer != .none or snap.preview != null;
        const has_choice = picker.valid(snap.models, snap.choice);
        ui.key(c, "chat-panel");
        const base = ui.div(c).column().sizeFull().bg(r.workspace_bg);
        defer base.end();
        header(s, c, r, snap, blocked);
        const thread = transcript.draw(s, c, r, snap, width, blocked);
        const op_footer = footer(s, c, r, snap, width, thread.id, blocked, has_choice);
        const op_layer = layers.draw(s, c, r, snap, width);
        if (snap.preview != null) return layers.preview(c, r, snap, width);
        if (op_layer orelse thread.intent orelse op_footer) |intent| return intent;
        if (s.layer == .none) if (thread.thumbnail) |ref| return .{ .load_thumbnail = ref };
        return null;
    }
};

pub fn idle(snap: Snapshot) bool {
    return !snap.busy and !snap.picking and !snap.cancelling and !snap.save_failed;
}

fn header(s: *State, c: *ui.Context, r: Roles, snap: Snapshot, blocked: bool) void {
    ui.key(c, "chat-header");
    const header_row = ui.div(c).row().wFull().itemsCenter().gap(space.xxs)
        .px(space.sm).py(space.xxs).bg(r.header_bg);
    defer header_row.end();
    {
        const title = ui.div(c).column().grow().minW(0);
        defer title.end();
        control.line(c, control.short(c, snap.title, 256), r.text_default, 16);
    }
    const history = control.icon(c, r, "history", "list.bullet", "历史对话", blocked);
    if (history.clicked) {
        s.history_query.clear();
        s.history_query.focus();
        layers.open(s, c, .history, history);
    }
}

fn footer(
    s: *State,
    c: *ui.Context,
    r: Roles,
    snap: Snapshot,
    width: f32,
    thread: u64,
    blocked: bool,
    has_choice: bool,
) ?Intent {
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = r.border_muted }, .none, null);
    ui.key(c, "chat-footer");
    const outer = ui.div(c).column().wFull().itemsCenter()
        .p(space.sm);
    defer outer.end();
    const body = ui.div(c).column().wFull().maxW(control.content_width).gap(space.xxs);
    defer body.end();
    feedback(s, c, r, snap, blocked, has_choice);
    for (snap.draft_attachments) |file| {
        ui.keyInt(c, @bitCast(file.id));
        const chip = ui.div(c).row().wFull().clip();
        defer chip.end();
        if (file.image and control.button(c, r, "preview", "预览", c.print("预览附件 · {s}", .{file.name}), .{
            .size = .xs,
            .variant = .ghost,
            .disabled = blocked or !idle(snap),
        }).clicked) return .{ .preview_media = .{ .draft = file.id } };
        ui.keyInt(c, @bitCast(file.id));
        const name = control.short(c, file.name, 96);
        if (control.button(c, r, "remove", name, c.print("移除附件 · {s}", .{name}), .{
            .size = .xs,
            .variant = .ghost,
            .disabled = blocked or !idle(snap),
            .icon_after = "xmark",
        }).clicked) return .{ .remove_attachment = file.id };
    }
    ui.key(c, "composer-card");
    const composer = ui.div(c).column().wFull().gap(space.xxs).p(space.xs)
        .rounded(control.radius).bg(r.control_bg).border(r.border_strong);
    defer composer.end();
    const height: f32 = if (s.expanded_composer) std.math.clamp(c.size.h * 0.35, 64, 320) else 72;
    const editable = !blocked and idle(snap);
    const submit_key = editable and shortcut(c, &s.draft);
    const changed = editor(s, c, r, height, editable);
    const has_draft = has_choice and idle(snap) and (snap.draft_attachments.len != 0 or
        std.mem.trim(u8, s.draft.text(), " \r\n\t").len != 0);
    const card_width = @min(control.content_width, width - 2 * space.sm);
    if (toolbar.draw(s, c, r, snap, thread, blocked, has_draft, card_width)) |intent| return intent;
    if (submit_key and has_draft and !s.draft_marked) return .send;
    return if (changed) .draft_changed else null;
}

fn editor(s: *State, c: *ui.Context, r: Roles, height: f32, editable: bool) bool {
    const area = ui.div(c).column().wFull().h(height).px(space.xs).pt(space.xs).clip();
    defer area.end();
    const placeholder = "输入消息…";
    if (!editable) {
        control.line(c, if (s.draft.text().len == 0) placeholder else control.short(c, s.draft.text(), 600), r.text_muted, 13);
        return false;
    }
    const line_height = c.text.font(.{ .size = 13 }).lineHeight();
    const lines: u8 = @intFromFloat(@max(1, @floor((height - space.xs) / line_height)));
    ui.key(c, "draft");
    const result = ui.textArea(c, &s.draft, .{
        .placeholder = placeholder,
        .min_lines = lines,
        .max_lines = lines,
        .submit_on_return = false,
        .bare = true,
    });
    const marked = control.composing(c, &s.draft);
    const changed = !marked and (result.changed or s.draft_marked);
    s.draft_marked = marked;
    for (c.a11y_items.items) |*item| if (item.id == s.draft.last_id) {
        item.label = "输入消息";
        item.hint = "Enter 换行 · Ctrl+Enter 发送";
        break;
    };
    return changed;
}

fn shortcut(c: *ui.Context, field: *const ui.TextBuffer) bool {
    if (!control.fieldFocused(c, field) or control.composing(c, field)) return false;
    const handled = c.shortcut(.{ .key = ui.Shortcut.enter, .ctrl = true }) or
        c.shortcut(.{ .key = ui.Shortcut.enter, .cmd = true });
    if (handled) {
        c.input.key = null;
        c.input.ops = &.{};
        return !c.input.repeat;
    }
    return false;
}

fn feedback(
    s: *State,
    c: *ui.Context,
    r: Roles,
    snap: Snapshot,
    blocked: bool,
    has_choice: bool,
) void {
    if (snap.save_failed or !has_choice or snap.notice.len != 0) {
        ui.key(c, "chat-notice");
        const area = ui.div(c).column().wFull().gap(space.xxs).maxH(72).scrollY().pr(space.sm);
        defer area.end();
        if (snap.save_failed)
            control.label(c, "保存失败。重试保存不会重新发送请求。", r.danger);
        if (!has_choice) control.label(c, if (snap.models.len == 0)
            "尚未配置聊天模型，请打开模型设置。"
        else
            "请选择有效聊天模型。", r.text_muted);
        if (snap.notice.len != 0) control.label(c, control.short(c, snap.notice, 1200), r.text_muted);
    }
    if (snap.detail.len != 0) {
        if (control.button(c, r, "details", "诊断详情", "", .{
            .size = .sm,
            .variant = .ghost,
            .selected = s.details,
            .disabled = blocked,
        }).clicked) s.details = !s.details;
        if (s.details) {
            const detail = ui.div(c).column().wFull().maxH(90).scrollY()
                .p(space.xs).rounded(control.radius).bg(r.control_bg);
            defer detail.end();
            control.label(c, control.short(c, snap.detail, 4096), r.text_muted);
        }
    }
}

test {
    _ = @import("tests.zig");
    _ = control;
}
