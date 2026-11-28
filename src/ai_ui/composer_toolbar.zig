//! LumaKit composer order: tools, model/effort, scroll recovery, usage, submit.
const std = @import("std");
const builtin = @import("builtin");
const panel = @import("root.zig");
const control = @import("controls.zig");
const picker = @import("model_picker.zig");
const picker_icons = @import("picker_icons.zig");
const layers = @import("layers.zig");
const toolset = @import("tools.zig");
const ui = @import("zig_kit_design").native.ui;
const Roles = control.Roles;
const gap = control.space.xxs;
const Variant = @FieldType(control.kit.ButtonOptions, "variant");

pub fn draw(
    s: *panel.State,
    c: *ui.Context,
    r: Roles,
    snap: panel.Snapshot,
    thread: u64,
    blocked: bool,
    has_draft: bool,
    card_width: f32,
) ?panel.Intent {
    const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(gap);
    defer row.end();
    const locked = blocked or !panel.idle(snap);
    const model = activeModel(snap);
    var next: ?panel.Intent = null;
    {
        const left = ui.div(c).row().itemsCenter().gap(gap);
        defer left.end();
        for (snap.toolbar.slice()) |tool| {
            if (!toolset.available(snap, tool)) continue;
            const image_on = tool == .image and snap.image_model != null;
            const label = if (image_on) "关闭生成图片" else tool.label();
            const hit = control.button(c, r, @tagName(tool), if (image_on) "生图" else "", label, .{
                .icon = tool.glyph(),
                .size = .xs,
                .variant = .ghost,
                .disabled = locked,
                .tooltip = if (image_on) "生图已开启，点击关闭" else tool.label(),
                .selected = (tool == .web and snap.web_search) or image_on,
            });
            if (toolset.activate(tool, s, c, snap, hit)) |intent| return intent;
        }
        const tools = icon(c, r, "tools", "plus", "添加附件与输入工具", locked, .ghost);
        if (tools.clicked) layers.open(s, c, .tools, tools);
        if (snap.image_model != null and snap.toolbar.index(.image) == null) {
            const close_image = control.button(c, r, "active-image", "生图", "关闭生成图片", .{
                .icon = "xmark",
                .size = .xs,
                .variant = .ghost,
                .disabled = locked,
                .selected = true,
                .tooltip = "生图已开启，点击关闭",
            });
            if (close_image.clicked) return .{ .set_image = null };
        }
        const compact = card_width < 560;
        const picker_open = s.layer == .model;
        const trigger = modelTrigger(
            c,
            r,
            model,
            snap.choice,
            locked and !picker_open,
            if (compact) 64 else 160,
            picker_open,
        );
        if (trigger.clicked) {
            if (picker_open) {
                layers.close(s, c);
            } else {
                s.model_picker.reset(c);
                layers.open(s, c, .model, trigger);
                next = .{ .refresh_models = false };
            }
        }
        if (!ui.scrollAtEnd(c, thread)) {
            const jump = icon(c, r, "jump-bottom", "chevron.down", "回到底部", blocked, .ghost);
            if (jump.clicked) ui.scrollToEnd(c, thread);
        }
    }
    const right = ui.div(c).row().itemsCenter().gap(gap);
    defer right.end();
    const usage = usageButton(c, r, snap, model, blocked, card_width);
    if (usage.clicked) layers.open(s, c, .usage, usage);
    const action: panel.Intent = if (snap.save_failed) .retry_save else if (snap.busy) .stop else .send;
    const disabled = blocked or snap.picking or snap.cancelling or switch (action) {
        .retry_save => snap.busy,
        .stop => false,
        else => !has_draft or s.draft_marked,
    };
    const glyph, const name, const variant: Variant = switch (action) {
        .retry_save => .{ "arrow.clockwise", "重试保存", .ghost },
        .stop => .{ "stop.circle", if (snap.cancelling) "正在停止…" else "停止", .ghost },
        else => .{ "arrow.up", "发送", .primary },
    };
    const tip = if (action == .send) "发送消息 · Ctrl+Enter" else name;
    const submit_index: u32 = @intCast(c.nodes.items.len);
    const submit = control.button(c, r, "submit", "", name, .{
        .icon = glyph,
        .size = .xs,
        .variant = variant,
        .disabled = disabled,
        .tooltip = tip,
    });
    c.node(submit_index).style.radius = gap;
    return if (submit.clicked and !c.input.repeat) action else next;
}

fn activeModel(snap: panel.Snapshot) ?panel.Model {
    const choice = snap.choice orelse return null;
    return picker.find(snap.models, choice.model);
}

fn icon(
    c: *ui.Context,
    r: Roles,
    key: []const u8,
    glyph: []const u8,
    name: []const u8,
    disabled: bool,
    variant: Variant,
) ui.Interaction {
    return control.button(c, r, key, "", name, .{
        .icon = glyph,
        .size = .xs,
        .variant = variant,
        .disabled = disabled,
        .tooltip = name,
    });
}

fn modelTrigger(
    c: *ui.Context,
    r: Roles,
    model: ?panel.Model,
    choice: ?panel.Choice,
    disabled: bool,
    name_width: f32,
    open: bool,
) ui.Interaction {
    const level = if (model != null and choice != null and
        picker.valid(&.{model.?}, choice)) choice.?.effort else null;
    const name = if (model) |m| m.label else "选择模型";
    const description = c.print("模型与推理强度：{s} · {s}", .{
        control.short(c, name, 160), picker.effortLabel(level),
    });
    const hit = compound(c, r, "model-picker", "选择模型", description, disabled);
    defer c.end();
    if (open) c.node(c.stack.items[c.stack.items.len - 1]).style.background = r.control_hover;
    picker_icons.draw(c, .chevron_down, 12, r.text_muted);
    if (model) |m| if (m.provider_initial.len != 0) {
        control.line(c, m.provider_initial, r.text_muted, 11);
    };
    {
        const label = ui.div(c).column().maxW(name_width).clip();
        defer label.end();
        control.line(c, control.short(c, name, 160), r.text_default, 13);
    }
    if (level) |effort| {
        effortBars(c, r, model.?.efforts, effort);
        control.line(c, picker.effortLabel(effort), r.text_muted, 11);
    }
    if (model) |m| if (m.has_key) {
        picker_icons.draw(c, .key, 12, r.text_muted);
    };
    return hit;
}

fn effortBars(c: *ui.Context, r: Roles, efforts: []const []const u8, level: []const u8) void {
    var rank: usize = 0;
    var total: usize = 0;
    for (efforts) |effort| {
        if (std.mem.eql(u8, effort, "none")) continue;
        total += 1;
        if (std.mem.eql(u8, level, effort)) rank = total;
    }
    const lit = if (total == 0) 0 else (4 * rank + total / 2) / total;
    const color = picker_icons.reasoningColor(c, level);
    const bars = ui.div(c).row().itemsEnd().h(12).gap(2);
    defer bars.end();
    for ([_]f32{ 4, 6, 8, 12 }, 0..) |height, i| {
        _ = c.leaf(.{
            .width = .{ .px = 2 },
            .height = .{ .px = height },
            .radius = 1,
            .background = if (i < lit) color else r.border_strong,
        }, .none, null);
    }
}

fn usageButton(
    c: *ui.Context,
    r: Roles,
    snap: panel.Snapshot,
    model: ?panel.Model,
    disabled: bool,
    card_width: f32,
) ui.Interaction {
    const hit = compound(c, r, "context-usage", "上下文用量", "查看用量详情", disabled);
    defer c.end();
    if (card_width >= 560) {
        if (builtin.os.tag == .windows) {
            _ = ui.svg(c, .{ .key = "platform", .bytes = windows_svg, .size = 10, .color = r.text_default });
        }
        const summary = contextSummary(c, snap, if (model) |m| m.context_window else null);
        ui.text(c, summary, .{ .size = 12, .mono = true, .color = r.text_muted });
        ui.icon(c, "wand.and.stars", .{ .size = 10, .color = r.text_muted });
        ui.text(c, "·", .{ .size = 12, .color = r.border_strong });
    } else {
        ui.icon(c, "chart.bar.xaxis", .{ .size = 11, .color = r.text_muted });
    }
    if (card_width < 352) return hit;
    const count = if (snap.conversation_tokens) |n| compactCount(c, n) else "?";
    ui.text(c, c.print("{s} tokens", .{count}), .{ .size = 12, .mono = true, .color = r.text_muted });
    return hit;
}

pub fn usageDetails(c: *ui.Context, r: Roles, snap: panel.Snapshot) void {
    const model = activeModel(snap);
    const window = if (model) |m| m.context_window else null;
    const used = if (snap.context_tokens) |n| c.print("{d}", .{n}) else "未知";
    const capacity = if (window) |n| c.print("{d}", .{n}) else "未知";
    const count = if (snap.conversation_tokens) |n| c.print("{d} tokens", .{n}) else "未知";
    control.line(c, "上下文用量", r.text_default, 14);
    control.label(c, c.print("已用（估算）：{s} · 窗口：{s}", .{ used, capacity }), r.text_muted);
    control.label(c, c.print("当前对话请求累计：{s}", .{count}), r.text_muted);
    control.label(c, "上下文为本地估算；累计仅统计当前对话保留的真实请求，缺少供应商用量时显示未知。", r.text_muted);
}

fn contextSummary(c: *ui.Context, snap: panel.Snapshot, capacity: ?u32) []const u8 {
    const window = if (capacity) |n| compactCount(c, n) else "?";
    const used = snap.context_tokens orelse return c.print("~?%/{s}", .{window});
    const n = capacity orelse return "~?%/?";
    if (n == 0) return "~?%/?";
    const percent = @min(@as(u128, used) * 1000 / n, 1000);
    return c.print("~{d}.{d}%/{s}", .{ percent / 10, percent % 10, window });
}

fn compactCount(c: *ui.Context, n: u64) []const u8 {
    const div: u64, const suffix: []const u8 = if (n >= 1_000_000_000) .{ 1_000_000_000, "B" } else if (n >= 1_000_000) .{ 1_000_000, "M" } else if (n >= 1000) .{ 1000, "k" } else return c.print("{d}", .{n});
    const tenth = (n % div) * 10 / div;
    return if (tenth == 0) c.print("{d}{s}", .{ n / div, suffix }) else c.print("{d}.{d}{s}", .{ n / div, tenth, suffix });
}

/// The two composite ghost controls contain several independent text/icon runs.
fn compound(c: *ui.Context, r: Roles, key: []const u8, name: []const u8, hint: []const u8, disabled: bool) ui.Interaction {
    ui.key(c, key);
    const box = ui.div(c).row().itemsCenter().gap(gap).px(gap).h(22).rounded(gap).control();
    var hit = box.interaction();
    if (!disabled) hit = c.interact(box.index, .{ .focusable = true });
    const node = c.node(box.index);
    if (disabled) {
        hit.clicked = false;
        node.interactive = false;
        node.style.opacity = 0.55;
    } else if (hit.hovered) node.style.background = r.control_hover;
    if (hit.focused and !disabled) node.style.border = r.accent;
    ui.access.describe(c, box.index, .{ .label = name, .hint = hint, .enabled = !disabled });
    if (hit.clicked) c.changed = true;
    return hit;
}

const windows_svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12'>" ++
    "<path fill='currentColor' d='M1 2.5l4-0.6v3.7H1zm5-0.8L11 1v4.6H6zM1 6.4h4v3.7l-4-.6zm5 0h5V11l-5-.7z'/></svg>";
