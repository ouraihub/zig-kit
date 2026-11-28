//! Discrete reasoning control. The caller owns the preview and any persistence.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const control = @import("controls.zig");
const panel = @import("root.zig");
const icons = @import("picker_icons.zig");
const effortLabel = @import("model_picker.zig").effortLabel;
const eql = std.mem.eql;
const name = "推理强度";
const Key = @FieldType(@FieldType(ui.Context, "input"), "key");
const track_height: f32 = 12;

/// `width` is the available content width. A change borrows a key from `model.efforts`.
pub fn draw(c: *ui.Context, r: control.Roles, model: panel.Model, current: ?[]const u8, width: f32) ?[]const u8 {
    const efforts = model.efforts;
    if (efforts.len == 0 or width <= 0) return null;
    const selected: ?usize = if (current) |key| for (efforts, 0..) |effort, i| {
        if (eql(u8, effort, key)) break i;
    } else null else null;

    ui.key(c, model.key);
    const group = ui.div(c).column().wFull().clip();
    defer group.end();
    _ = ui.div(c).wFull().h(1).bg(r.border_muted).end();
    const body = ui.div(c).column().wFull().px(8).pt(8).pb(4);
    defer body.end();
    control.line(c, c.print("力度 · {s}", .{model.label}), r.text_muted, 11);
    var next = rail(c, r, efforts, selected, @max(1, width - 16));
    {
        const ticks = ui.div(c).row().wFull();
        defer ticks.end();
        for (efforts, 0..) |effort, i| {
            if (tick(c, r, effort, i == (next orelse selected))) next = i;
        }
    }
    const active = if (next orelse selected) |i| efforts[i] else null;
    control.line(c, effortHint(active), r.text_muted, 11);
    const picked = next orelse return null;
    if (picked == selected) return null;
    c.changed = true;
    return efforts[picked];
}

fn thumbWidth(width: f32) f32 {
    return @min(68, width * 0.55);
}

fn rail(c: *ui.Context, r: control.Roles, efforts: []const []const u8, selected: ?usize, width: f32) ?usize {
    ui.key(c, "effort-rail");
    const box = ui.div(c).wFull().h(32).control();
    defer box.end();
    const hit = c.interact(box.index, .{ .focusable = true });
    const last = efforts.len - 1;
    const index = selected orelse 0;
    var next: ?usize = if (hit.a11y_step < 0) index -| 1 else if (hit.a11y_step > 0) @min(index + 1, last) else null;
    if (hit.focused) if (navigationKey(c)) |key| {
        next = switch (key) {
            .left, .down => index -| 1,
            .right, .up => @min(index + 1, last),
            .home => 0,
            .end => last,
            else => unreachable,
        };
    };
    if (hit.pressed) c.wants_moves = true;
    // Keep the last position on release, even if the pointer left the rail.
    if (!c.input.pointer_cancelled and (hit.pressed or
        (c.input.released and c.active == hit.id and c.input.button == .left and !c.right_press)))
    {
        if (hit.rect) |rect| {
            const knob = thumbWidth(rect.w);
            const travel = rect.w - knob;
            if (travel > 0) {
                const t = std.math.clamp((c.input.mouse.x - rect.x - knob / 2) / travel, 0, 1);
                next = @intFromFloat(@round(t * @as(f32, @floatFromInt(last))));
            }
        }
    }

    const shown = next orelse selected;
    const effort = if (shown) |i| efforts[i] else null;
    const label = effortLabel(effort);
    c.adjustable(box.index, .{ .label = name, .value = label });
    const knob = thumbWidth(width);
    const travel = width - knob;
    const fraction: f32 = if (last == 0) 0.5 else @as(f32, @floatFromInt(shown orelse 0)) / @as(f32, @floatFromInt(last));
    ui.div(c).absolute().offset(knob / 2, 10).size(travel, track_height)
        .rounded(6).circular().bg(r.control_bg).border(r.border_muted).end();
    if (shown != null) gradient(c, efforts, knob / 2, travel * fraction, travel);

    const thumb = ui.div(c).absolute().offset(travel * fraction, 4).size(knob, 24)
        .row().center().gap(4).clip().rounded(12).circular().bg(r.elevated_bg)
        .border(if (hit.focused or hit.pressed) r.accent else r.border_strong).shadowSm();
    defer thumb.end();
    if (knob >= 60) icons.draw(c, icons.reasoning(effort), 14, icons.reasoningColor(c, effort));
    control.line(c, label, r.text_default, 12);
    return next;
}

fn navigationKey(c: *ui.Context) Key {
    if (c.input.cmd or c.input.ctrl or c.input.alt) return null;
    const key: Key = blk: {
        if (c.input.shortcut) |s| {
            if (s.cmd or s.ctrl or s.alt) return null;
            break :blk switch (s.key) {
                ui.Shortcut.left => .left,
                ui.Shortcut.right => .right,
                ui.Shortcut.up => .up,
                ui.Shortcut.down => .down,
                ui.Shortcut.home => .home,
                ui.Shortcut.end => .end,
                else => return null,
            };
        }
        const raw = c.input.key orelse return null;
        break :blk switch (raw) {
            .left, .right, .up, .down, .home, .end => raw,
            else => return null,
        };
    };
    if (c.input.shortcut != null) c.shortcut_taken = true;
    c.input.shortcut = null;
    c.input.key = null;
    return key;
}

fn tick(c: *ui.Context, r: control.Roles, effort: []const u8, selected: bool) bool {
    ui.key(c, effort);
    const box = ui.div(c).grow().minW(0).h(22).center().rounded(4).clip().control();
    defer box.end();
    const hit = c.interact(box.index, .{ .focusable = true });
    const label = effortLabel(effort);
    ui.access.describe(c, box.index, .{ .label = c.print(name ++ " {s}", .{label}), .selected = selected });
    if (hit.hovered) c.node(box.index).style.background = r.control_hover;
    if (hit.focused) c.node(box.index).style.border = r.accent;
    control.line(c, label, if (selected) r.text_default else r.text_muted, 11);
    return hit.clicked;
}

fn effortHint(effort: ?[]const u8) []const u8 {
    const value = effort orelse return "使用服务商默认强度";
    const hints = .{
        .{ "none", "关闭推理" },
        .{ "minimal", "极少推理" },
        .{ "low", "轻量推理" },
        .{ "medium", "均衡推理" },
        .{ "high", "深度推理" },
        .{ "xhigh", "超深度推理" },
        .{ "max", "最大推理" },
        .{ "auto", "自动推理" },
    };
    inline for (hints) |pair| if (eql(u8, value, pair[0])) return pair[1];
    return "";
}

fn gradient(c: *ui.Context, efforts: []const []const u8, left: f32, filled: f32, travel: f32) void {
    if (filled < 1) return;
    // NanoUI gradients run downwards. Rotate the pill so its top is on the left;
    // keep the color scale fixed to the track while the lit length changes.
    const count = @min(efforts.len, 16);
    const stops = c.alloc().alloc(ui.GradientStop, count) catch return;
    for (stops, 0..) |*stop, i| {
        const index = i * (efforts.len - 1) / @max(1, count - 1);
        stop.* = .{
            .at = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(@max(1, count - 1))),
            .color = icons.reasoningColor(c, efforts[index]),
        };
    }
    ui.div(c).absolute().offset(left + (filled - track_height) / 2, (32 - filled) / 2)
        .size(track_height, filled).rounded(6).circular().bg(stops[0].color)
        .gradientStops(stops, .{ .x = 0, .y = 0, .w = track_height, .h = travel })
        .rotate(-std.math.pi / 2.0).end();
}
