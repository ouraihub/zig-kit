//! Popovers and confirmations report the same ID they were opened for.
const std = @import("std");
const panel = @import("root.zig");
const control = @import("controls.zig");
const picker = @import("model_picker.zig");
const composer = @import("composer_toolbar.zig");
const ui = @import("zig_kit_design").native.ui;
const kit = control.kit;
const space = control.space;
const toolset = @import("tools.zig");
const eql = std.mem.eql;

pub const Layer = union(enum) {
    none,
    history,
    model,
    tools,
    customize,
    image_models,
    retry_models: i64,
    attachments,
    usage,
    more: i64,
    delete_conversation: i64,
    delete_answer: i64,
    edit: i64,
};

pub const Anchor = struct { id: u64 = 0, rect: ?ui.Rect = null };

pub const Editor = struct {
    expected: ui.TextBuffer = .{},
    replacement: ui.TextBuffer = .{},

    pub fn deinit(e: *Editor) void {
        e.expected.deinit();
        e.replacement.deinit();
    }

    fn load(e: *Editor, c: *ui.Context, text: []const u8) bool {
        if (e.expected.replace(0, e.expected.text().len, text) != text.len) return false;
        if (e.replacement.replace(0, e.replacement.text().len, text) != text.len) return false;
        control.resetEditor(c, &e.replacement);
        e.replacement.focus();
        return true;
    }
};

pub fn open(s: *panel.State, c: *ui.Context, which: Layer, anchor: ui.Interaction) void {
    s.layer = which;
    s.anchor = .{ .id = anchor.id, .rect = anchor.rect };
    s.layer_focus = true;
    c.changed = true;
}

pub fn close(s: *panel.State, c: *ui.Context) void {
    if (s.layer == .customize) ui.cancelDrag(c);
    s.layer = .none;
    c.focus = s.anchor.id;
    c.changed = true;
}

pub fn draw(
    s: *panel.State,
    c: *ui.Context,
    r: control.Roles,
    snap: panel.Snapshot,
    width: f32,
) ?panel.Intent {
    const layer = s.layer;
    if (layer == .none) return null;
    const composing = ((layer == .model or layer == .image_models or layer == .retry_models) and
        control.composing(c, &s.model_picker.query)) or
        (layer == .history and control.composing(c, &s.history_query)) or
        (layer == .edit and control.composing(c, &s.editor.replacement));
    if (!composing and (c.shortcut(.{ .key = ui.Shortcut.escape }) or c.input.key == .escape)) {
        c.input.key = null;
        close(s, c);
        return null;
    }
    switch (layer) {
        .delete_conversation, .delete_answer, .edit => return dialog(s, c, r, snap, width),
        else => {},
    }
    var shown = true;
    const anchor = c.rects.get(s.anchor.id) orelse s.anchor.rect;
    const w = control.popupWidth(width, switch (layer) {
        .history => 340,
        .model => 360,
        .tools, .customize, .attachments => 256,
        .image_models, .retry_models => 360,
        .usage => 420,
        .more => 180,
        else => unreachable,
    });
    const pop = kit.popover(c, @tagName(layer), &shown, anchor, .{
        .width = w,
        .padding = if (layer == .model) 0 else space.xs,
        .gap = if (layer == .model) 4 else space.xxs,
        .placement = switch (layer) {
            .model, .tools, .customize, .image_models, .attachments => .top_start,
            .usage => .top_end,
            .history, .more, .retry_models => .bottom_end,
            else => unreachable,
        },
        .dismissable = !composing,
    }) orelse return null;
    defer pop.end();
    c.node(pop.div.index).style.background = r.elevated_bg;
    if (layer == .model) c.node(pop.div.index).style.radius = 6;
    if (!shown) {
        close(s, c);
        return null;
    }
    const intent = switch (layer) {
        .history => history(s, c, r, snap),
        .model => {
            const action = picker.draw(&s.model_picker, c, r, snap, w, if (anchor) |a| a.y else c.size.h - 40);
            if (action) |intent| if (intent == .open_settings) close(s, c);
            return action;
        },
        .tools => tools(s, c, r, snap),
        .customize => return toolset.customize(s, c, r, snap),
        .attachments => attachmentMenu(s, c, r),
        .image_models => imageMenu(s, c, r, snap),
        .retry_models => |id| modelMenu(s, c, r, snap.models, id),
        .usage => blk: {
            composer.usageDetails(c, r, snap);
            const done = control.button(c, r, "usage-close", "关闭", "关闭用量详情", .{
                .variant = .ghost,
                .size = .xs,
            });
            focusFirst(s, c, done);
            if (done.clicked) close(s, c);
            break :blk null;
        },
        .more => |id| more(s, c, r, snap, id),
        else => unreachable,
    };
    if (intent != null) close(s, c);
    return intent;
}

pub fn preview(c: *ui.Context, r: control.Roles, snap: panel.Snapshot, width: f32) ?panel.Intent {
    var shown = true;
    const w = control.popupWidth(width, 640);
    const dialog_view = kit.dialog(c, "chat-image-preview", &shown, .{
        .title = "图片预览",
        .width = w,
        .ok = "",
        .cancel = "",
        .close_button = false,
    }) orelse return if (!shown) .close_preview else null;
    defer _ = dialog_view.end();
    const source = snap.preview orelse return .close_preview;
    _ = ui.image(c, .{
        .key = c.print("chat-image-preview:{d}", .{snap.preview_generation}),
        .source = source,
        .scale = 1,
        .max_width = @max(1, w - 32),
        .max_height = @max(1, c.size.h - 136),
    });
    if (control.button(c, r, "preview-close", "关闭", "关闭图片预览", .{ .size = .sm }).clicked or !shown)
        return .close_preview;
    return null;
}

fn tools(s: *panel.State, c: *ui.Context, r: control.Roles, snap: panel.Snapshot) ?panel.Intent {
    for (std.enums.values(toolset.Tool)) |tool| {
        if (!toolset.available(snap, tool) or snap.toolbar.index(tool) != null) continue;
        const hit = control.button(c, r, @tagName(tool), tool.label(), "", .{
            .size = .sm,
            .variant = .ghost,
            .full_width = true,
            .icon = tool.glyph(),
        });
        if (toolset.activate(tool, s, c, snap, hit)) |intent| return intent;
        if (hit.clicked) return null;
    }
    const images = control.button(c, r, "choose-image-model", "选择生图模型", "", .{
        .size = .sm,
        .variant = .ghost,
        .full_width = true,
    });
    if (images.clicked) {
        s.model_picker.reset(c);
        s.layer = .image_models;
        c.changed = true;
        return null;
    }
    const customize = control.button(c, r, "customize", "自定义工具栏", "", .{
        .size = .sm,
        .variant = .ghost,
        .full_width = true,
        .icon = "gearshape",
    });
    if (customize.clicked) {
        s.layer = .customize;
        s.layer_focus = true;
        c.changed = true;
        return null;
    }
    const expand = control.button(c, r, "expand", if (s.expanded_composer)
        "收起输入"
    else
        "展开输入", "", .{ .size = .sm, .variant = .ghost, .full_width = true });
    focusFirst(s, c, expand);
    if (expand.clicked) {
        s.expanded_composer = !s.expanded_composer;
        close(s, c);
    }
    return null;
}

fn attachmentMenu(s: *panel.State, c: *ui.Context, r: control.Roles) ?panel.Intent {
    const doc = control.button(c, r, "doc", "上传文本附件", "", .{
        .size = .sm,
        .variant = .ghost,
        .full_width = true,
    });
    focusFirst(s, c, doc);
    if (doc.clicked) return .{ .pick_attachment = .document };
    if (control.button(c, r, "image", "上传图片附件", "", .{
        .size = .sm,
        .variant = .ghost,
        .full_width = true,
    }).clicked) return .{ .pick_attachment = .image };
    return null;
}

fn imageMenu(s: *panel.State, c: *ui.Context, r: control.Roles, snap: panel.Snapshot) ?panel.Intent {
    const settings = control.button(c, r, "image-settings", "模型设置", "", .{
        .size = .sm,
        .variant = .ghost,
        .full_width = true,
    });
    if (settings.clicked) return .open_settings;
    if (snap.image_models.len == 0) {
        focusFirst(s, c, settings);
        control.label(c, "没有可用的生图模型。请在模型服务中添加用途为「图像生成」的模型，" ++
            "并启用服务商和线路。", r.text_muted);
        return null;
    }
    return modelMenu(s, c, r, snap.image_models, null);
}

fn modelMenu(s: *panel.State, c: *ui.Context, r: control.Roles, models: []const panel.Model, retry: ?i64) ?panel.Intent {
    control.line(c, if (retry == null) "选择生图模型" else "换模型重答", r.text_default, 14);
    _ = ui.textField(c, &s.model_picker.query, .{ .placeholder = "搜索模型" });
    const query = std.mem.trim(u8, s.model_picker.query.text(), " \t\r\n");
    ui.scroll(c, .{ .width = .fill, .max_height = control.popupHeight(c) });
    defer c.end();
    var count: usize = 0;
    for (models) |model| {
        if (query.len != 0 and std.ascii.findIgnoreCase(model.label, query) == null and
            std.ascii.findIgnoreCase(model.detail, query) == null) continue;
        count += 1;
        if (count > 80) break;
        if (control.button(c, r, model.key, model.label, "", .{
            .size = .sm,
            .variant = .ghost,
            .full_width = true,
        }).clicked) {
            if (retry) |id| return .{ .retry_with = .{ .id = id, .model = model.key } };
            return .{ .set_image = model.key };
        }
    }
    if (count == 0) control.label(c, "没有匹配的模型", r.text_muted);
    return null;
}

fn focusFirst(s: *panel.State, c: *ui.Context, hit: ui.Interaction) void {
    if (!s.layer_focus) return;
    s.layer_focus = false;
    c.focus = hit.id;
    c.changed = true;
}

fn history(s: *panel.State, c: *ui.Context, r: control.Roles, snap: panel.Snapshot) ?panel.Intent {
    const top = ui.div(c).row().wFull().itemsCenter().gap(space.xxs);
    control.line(c, "历史对话", r.text_default, 14);
    ui.spacer(c);
    const leave = control.button(c, r, "close-history", "关闭", "关闭历史对话", .{
        .size = .sm,
        .variant = .ghost,
    });
    top.end();
    if (leave.clicked) {
        close(s, c);
        return null;
    }
    if (snap.conversations.len == 0) {
        control.label(c, "暂无历史对话", r.text_muted);
        return null;
    }
    _ = ui.textField(c, &s.history_query, .{ .placeholder = "搜索对话" });
    const query = std.mem.trim(u8, s.history_query.text(), " \t\r\n");
    var matches: std.ArrayList(panel.Conversation) = .empty;
    for (snap.conversations) |item| {
        if (query.len != 0 and std.ascii.findIgnoreCase(item.title, query) == null) continue;
        matches.append(c.alloc(), item) catch return null;
    }
    if (matches.items.len == 0) control.label(c, "没有匹配的对话", r.text_muted);
    const row_h = kit.Size.sm.height();
    ui.key(c, "chat-history-list");
    var rows = ui.list(c, .{
        .count = matches.items.len,
        .row_height = row_h,
        .gap = space.xxs,
        .height = .{ .px = @min(control.popupHeight(c), (row_h + space.xxs) * @as(f32, @floatFromInt(matches.items.len))) },
        .padding = .{ .right = space.sm },
    });
    defer rows.end();
    while (rows.next()) |i| {
        const conversation = matches.items[i];
        ui.keyInt(c, @bitCast(conversation.id));
        const row = ui.div(c).row().wFull().itemsCenter().gap(space.xxs);
        defer row.end();
        const title = control.short(c, conversation.title, 256);
        const selection = blk: {
            const grow = ui.div(c).column().grow().minW(0).clip();
            defer grow.end();
            break :blk control.button(c, r, "select", title, title, .{
                .size = .sm,
                .variant = .ghost,
                .full_width = true,
                .selected = snap.selected == conversation.id,
                .disabled = snap.save_failed,
            });
        };
        if (selection.clicked) {
            if (snap.selected != conversation.id) return .{ .select = conversation.id };
            close(s, c);
        }
        if (control.icon(c, r, "duplicate", "doc.on.doc", c.print("复制对话 · {s}", .{title}), !panel.idle(snap)).clicked)
            return .{ .duplicate = conversation.id };
        const remove = control.icon(c, r, "delete", "trash", c.print("删除对话 · {s}", .{title}), !panel.idle(snap));
        if (remove.clicked) {
            s.layer = .{ .delete_conversation = conversation.id };
            s.layer_focus = true;
        }
    }
    return null;
}

fn more(s: *panel.State, c: *ui.Context, r: control.Roles, snap: panel.Snapshot, id: i64) ?panel.Intent {
    const entry = findEntry(snap, id) orelse {
        close(s, c);
        return null;
    };
    if (entry.status == .running) {
        close(s, c);
        return null;
    }
    const branch = control.button(c, r, "branch", "分支", "", .{
        .variant = .ghost,
        .size = .sm,
        .full_width = true,
    });
    focusFirst(s, c, branch);
    if (branch.clicked) return .{ .branch = id };
    const latest = snap.entries[snap.entries.len - 1].turn == entry.turn;
    if (control.button(c, r, "retry-model", "换模型重答", "", .{
        .variant = .ghost,
        .size = .sm,
        .full_width = true,
        .disabled = !latest or snap.models.len == 0,
    }).clicked) {
        s.model_picker.reset(c);
        s.layer = .{ .retry_models = id };
        c.changed = true;
        return null;
    }
    if (control.button(c, r, "edit", "编辑回答", "", .{
        .variant = .ghost,
        .size = .sm,
        .full_width = true,
        .disabled = entry.status != .completed,
    }).clicked and s.editor.load(c, entry.output)) {
        s.layer = .{ .edit = id };
        s.layer_focus = false;
    }
    if (control.button(c, r, "delete", "删除回答", "", .{
        .variant = .ghost,
        .size = .sm,
        .full_width = true,
        .disabled = entry.chosen,
    }).clicked) {
        s.layer = .{ .delete_answer = id };
        s.layer_focus = true;
    }
    return null;
}

fn findEntry(snap: panel.Snapshot, id: i64) ?panel.Entry {
    for (snap.entries) |entry| if (entry.id == id) return entry;
    return null;
}

fn dialog(s: *panel.State, c: *ui.Context, r: control.Roles, snap: panel.Snapshot, width: f32) ?panel.Intent {
    const editing = s.layer == .edit;
    const title: []const u8, const description: []const u8 = switch (s.layer) {
        .delete_conversation => .{ "删除对话？", "这段对话及其回答将被删除，无法恢复。" },
        .delete_answer => .{ "删除回答？", "仅删除此回答，无法恢复。" },
        .edit => .{ "编辑回答", "编辑 Markdown 原文；不会重新生成回答。" },
        else => unreachable,
    };
    var shown = true;
    const d = kit.dialog(c, "chat-confirm", &shown, .{
        .title = title,
        .description = description,
        .width = control.popupWidth(width, 440),
        .ok = "",
        .cancel = "",
        .close_button = false,
    }) orelse return null;
    defer _ = d.end();
    c.node(d.panel.index).style.background = r.elevated_bg;
    if (!shown) {
        close(s, c);
        return null;
    }
    var action: ?panel.Intent = null;
    switch (s.layer) {
        .delete_conversation => |id| {
            for (snap.conversations) |conversation| if (conversation.id == id) {
                action = .{ .delete = id };
                break;
            };
        },
        .delete_answer => |id| if (findEntry(snap, id)) |entry| {
            if (!entry.chosen and entry.status != .running) action = .{ .delete_answer = id };
        },
        .edit => |id| if (findEntry(snap, id)) |entry| {
            const expected = s.editor.expected.text();
            if (entry.status != .completed or !eql(u8, entry.output, expected)) {
                control.label(c, "回答已更改，请关闭后重新编辑。", r.danger);
            } else {
                ui.key(c, "edit-answer-text");
                _ = ui.textArea(c, &s.editor.replacement, .{
                    .placeholder = "回答编辑内容",
                    .bare = false,
                    .min_lines = 3,
                    .max_lines = if (c.size.h < 440) 4 else 8,
                    .submit_on_return = false,
                });
                const text = s.editor.replacement.text();
                if (std.mem.trim(u8, text, " \t\r\n").len != 0 and !eql(u8, text, expected) and
                    !control.composing(c, &s.editor.replacement))
                    action = .{ .edit_answer = .{ .id = id, .expected = expected, .replacement = text } };
            }
        },
        else => unreachable,
    }
    const row = ui.div(c).row().wFull().justifyEnd().gap(space.xs);
    defer row.end();
    const cancel = control.button(c, r, "cancel", "取消", "", .{ .size = .sm });
    focusFirst(s, c, cancel);
    if (cancel.clicked) close(s, c);
    if (control.button(c, r, "confirm", if (editing) "保存回答" else "确定删除", "", .{
        .size = .sm,
        .variant = if (editing) .primary else .danger,
        .disabled = action == null,
    }).clicked) {
        close(s, c);
        return action;
    }
    return null;
}
