//! Ordered pinned composer tools; visibility does not toggle a request feature.
const std = @import("std");
const panel = @import("root.zig");
const control = @import("controls.zig");
const layers = @import("layers.zig");
const ui = @import("zig_kit_design").native.ui;

pub const Tool = enum(u8) {
    new,
    web,
    attachment,
    image,

    pub fn label(t: Tool) []const u8 {
        return switch (t) {
            .new => "新对话",
            .web => "网络搜索",
            .attachment => "上传附件",
            .image => "生成图片",
        };
    }

    pub fn glyph(t: Tool) []const u8 {
        return switch (t) {
            .new => "plus.square",
            .web => "globe",
            .attachment => "paperclip",
            .image => "photo",
        };
    }
};

pub const Order = struct {
    items: [4]Tool = .{ .new, .web, .attachment, .image },
    len: u8 = 2,

    pub fn slice(o: *const Order) []const Tool {
        return o.items[0..o.len];
    }

    pub fn index(o: *const Order, tool: Tool) ?usize {
        return std.mem.indexOfScalar(Tool, o.slice(), tool);
    }

    pub fn decode(bytes: []const u8) ?Order {
        if (bytes.len > 4) return null;
        var out: Order = .{ .len = 0 };
        for (bytes) |b| {
            const values = std.enums.values(Tool);
            if (b >= values.len) return null;
            const tool = values[b];
            if (out.index(tool) != null) return null;
            out.items[out.len] = tool;
            out.len += 1;
        }
        return out;
    }

    pub fn toggle(o: Order, tool: Tool) Order {
        var out = o;
        if (o.index(tool)) |i| {
            std.mem.copyForwards(Tool, out.items[i .. o.len - 1], o.items[i + 1 .. o.len]);
            out.len -= 1;
        } else {
            out.items[out.len] = tool;
            out.len += 1;
        }
        return out;
    }

    fn move(o: Order, from: usize, to: usize) Order {
        var out = o;
        const item = o.items[from];
        if (from < to) {
            std.mem.copyForwards(Tool, out.items[from..to], o.items[from + 1 .. to + 1]);
        } else if (from > to) {
            std.mem.copyBackwards(Tool, out.items[to + 1 .. from + 1], o.items[to..from]);
        }
        out.items[to] = item;
        return out;
    }
};

pub fn available(snap: panel.Snapshot, tool: Tool) bool {
    return switch (tool) {
        .new, .web, .image => true,
        .attachment => snap.can_attach,
    };
}

pub fn activate(tool: Tool, s: *panel.State, c: *ui.Context, snap: panel.Snapshot, hit: ui.Interaction) ?panel.Intent {
    if (!hit.clicked) return null;
    switch (tool) {
        .new => return .new,
        .web => return .{ .set_web = !snap.web_search },
        .attachment => layers.open(s, c, .attachments, hit),
        .image => if (snap.image_model != null) return .{ .set_image = null } else {
            s.model_picker.reset(c);
            layers.open(s, c, .image_models, hit);
        },
    }
    return null;
}

pub fn customize(s: *panel.State, c: *ui.Context, r: control.Roles, snap: panel.Snapshot) ?panel.Intent {
    control.line(c, "自定义工具栏", r.text_default, 14);
    for (snap.toolbar.slice(), 0..) |tool, i| {
        if (available(snap, tool)) if (toolRow(s, c, r, snap, tool, i)) |next| return next;
    }
    for (std.enums.values(Tool)) |tool| {
        if (available(snap, tool) and snap.toolbar.index(tool) == null)
            if (toolRow(s, c, r, snap, tool, null)) |next| return next;
    }
    const defaults: Order = .{};
    const changed = !std.mem.eql(Tool, snap.toolbar.slice(), defaults.slice());
    if (control.button(c, r, "reset-tools", "恢复默认", "", .{
        .variant = .ghost,
        .size = .sm,
        .full_width = true,
        .disabled = !changed,
        .icon = "arrow.clockwise",
    }).clicked) return .{ .set_toolbar = defaults };
    return null;
}

fn toolRow(s: *panel.State, c: *ui.Context, r: control.Roles, snap: panel.Snapshot, tool: Tool, pos: ?usize) ?panel.Intent {
    ui.key(c, @tagName(tool));
    const row = ui.div(c).row().wFull().itemsCenter().gap(control.space.xxs).h(32);
    defer row.end();
    const prefix: u64 = 0x43484154544f4f00;
    const row_id = c.node(row.index).id;
    const rect = c.rects.get(row_id);
    if (pos) |i| {
        ui.key(c, "drag-grip");
        const hint = "拖动排序；上下方向键调整";
        const grip = ui.div(c).row().size(20, 22).center().tooltip(hint, .{});
        const drag = ui.dragSource(c, grip.index, prefix | @as(u64, @backingInt(tool)));
        const hit = c.interact(grip.index, .{ .focusable = true });
        if (drag.dragging or hit.focused) c.node(grip.index).style.background = r.control_hover;
        ui.access.describe(c, grip.index, .{
            .label = c.print("调整{s}顺序", .{tool.label()}),
            .hint = hint,
        });
        focusFirst(s, c, hit.id);
        ui.icon(c, "ellipsis.circle", .{ .size = 12, .color = r.text_muted });
        grip.end();
        if (hit.focused and c.input.key == .up and i > 0) {
            c.input.key = null;
            return .{ .set_toolbar = snap.toolbar.move(i, i - 1) };
        }
        if (hit.focused and c.input.key == .down and i + 1 < snap.toolbar.len) {
            c.input.key = null;
            return .{ .set_toolbar = snap.toolbar.move(i, i + 1) };
        }
        if (rect) |bounds| {
            if (ui.dragOver(c, bounds)) |payload| {
                if (payload & ~@as(u64, 255) == prefix) c.node(row.index).style.background = r.control_hover;
            }
            if (ui.dropTarget(c, bounds)) |payload| {
                const values = std.enums.values(Tool);
                const index = payload & 255;
                if (payload & ~@as(u64, 255) == prefix and index < values.len) {
                    if (snap.toolbar.index(values[index])) |from| if (from != i)
                        return .{ .set_toolbar = snap.toolbar.move(from, i) };
                }
            }
        }
    } else {
        _ = ui.div(c).size(20, 22).end();
    }
    ui.icon(c, tool.glyph(), .{ .size = 14, .color = r.text_muted });
    const label = ui.div(c).row().grow().minW(0);
    control.line(c, tool.label(), r.text_default, 13);
    label.end();
    ui.key(c, "pin");
    const node: u32 = @intCast(c.nodes.items.len);
    const semantic = c.a11y_items.items.len;
    var pinned = pos != null;
    const clicked = ui.toggle(c, "", &pinned);
    if (c.a11y_items.items.len > semantic) c.a11y_items.items[semantic].label = tool.label();
    const hit = c.interact(node, .{ .focusable = true });
    focusFirst(s, c, hit.id);
    if (hit.focused) {
        c.node(node).style.border = r.accent;
        c.node(node).style.border_width = 2;
    }
    if (clicked or hit.clicked) return .{ .set_toolbar = snap.toolbar.toggle(tool) };
    return null;
}

fn focusFirst(s: *panel.State, c: *ui.Context, id: u64) void {
    if (!s.layer_focus) return;
    s.layer_focus = false;
    c.focus = id;
    c.changed = true;
}
