//! NanoUI measures labels and paints the shared flowchart geometry.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const diagram = @import("zig_kit_diagram");
const Palette = @import("zig_kit_design").yoru.Palette;
const layout = diagram.layout;

const label_style: ui.TextStyle = .{ .size = 14, .wrap = true };
const tag_style: ui.TextStyle = .{ .size = 12, .wrap = true };

const Label = struct {
    text: []const u8,
    lines: []const Line,
    size: layout.Size,

    const TextSystem = @typeInfo(@FieldType(ui.Context, "text")).pointer.child;
    const Line = @typeInfo(@typeInfo(@TypeOf(TextSystem.wrap)).@"fn".return_type.?).pointer.child;

    fn measure(c: *ui.Context, text: []const u8, style: ui.TextStyle, width: f32) Label {
        const lines = c.text.wrap(text, style, width);
        var w: f32 = 0;
        for (lines) |line| w = @max(w, line.width);
        return .{ .text = text, .lines = lines, .size = .{
            .w = w,
            .h = if (text.len == 0) 0 else c.text.lineHeight(style) * @as(f32, @floatFromInt(lines.len)),
        } };
    }

    fn paint(l: Label, c: *ui.Context, at: ui.Point, scale: f32, style: ui.TextStyle) void {
        const height = c.text.lineHeight(style) * scale;
        var font = style;
        font.size *= scale;
        font.wrap = false;
        var y = at.y - l.size.h * scale / 2;
        for (l.lines) |line| {
            const box = ui.div(c).absolute().offset(at.x - line.width * scale / 2, y);
            ui.text(c, l.text[line.start..line.end], font);
            box.end();
            y += height;
        }
    }
};

pub fn draw(c: *ui.Context, p: *const Palette, graph: diagram.mermaid.Graph, width: f32, max_height: f32) !void {
    const arena = c.alloc();
    const nodes = try arena.alloc(layout.Node, graph.nodes.len);
    const labels = try arena.alloc(Label, nodes.len);
    const groups = try arena.alloc(Label, graph.groups.len);
    for (groups, graph.groups) |*label, title| label.* = Label.measure(c, title, tag_style, 170);
    for (graph.nodes, nodes, labels) |node, *position, *label| {
        label.* = Label.measure(c, node.label, label_style, 180);
        const group = if (node.group) |i| groups[i].size else layout.Size{ .w = 0, .h = 0 };
        position.* = .{ .box = nodeBounds(node.shape, label.size, group) };
    }
    const routes = try arena.alloc(layout.Route, graph.edges.len);
    const captions = try arena.alloc(Label, routes.len);
    for (graph.edges, routes, captions) |edge, *route, *label| {
        label.* = Label.measure(c, edge.label, tag_style, 145);
        route.* = .{ .label = if (edge.label.len == 0) .{} else .{
            .w = label.size.w + 12,
            .h = label.size.h + 6,
        } };
    }
    const extent = try layout.arrange(arena, graph, nodes, routes);
    if (width <= 0 or max_height <= 0) return;
    const scale = @min(1, width / extent.w, max_height / extent.h);
    const surface = ui.div(c).size(extent.w * scale, extent.h * scale).clip();
    defer surface.end();
    const cv = ui.canvas(c, .{ .width = .fill, .height = .fill });
    for (graph.edges, routes) |edge, route| {
        var pts: [6]ui.Point = undefined;
        for (pts[0..route.len], route.points[0..route.len]) |*dst, src| dst.* = point(src, scale);
        const path = pts[0..route.len];
        const color = if (nodes[edge.to].rank <= nodes[edge.from].rank) p.accent else p.ink_soft;
        cv.polyline(path, .{
            .width = (if (edge.thick) @as(f32, 2.75) else 1.5) * scale,
            .color = color,
            .dash = if (edge.dashed) .{ 5 * scale, 4 * scale } else null,
        });
        if (path.len < 2) continue;
        if (edge.arrow) arrow(cv, path[path.len - 2], path[path.len - 1], scale, color);
        if (edge.back) arrow(cv, path[1], path[0], scale, color);
    }
    for (routes, captions) |route, label| {
        if (label.text.len == 0) continue;
        cv.rect(rect(route.label, scale), p.paper, 4 * scale);
        var font = tag_style;
        font.color = p.ink_soft;
        label.paint(c, point(route.label.center(), scale), scale, font);
    }
    for (graph.nodes, nodes, labels) |node, position, label| {
        shape(cv, rect(position.box, scale), node.shape, scale, p);
        var center = point(position.box.center(), scale);
        if (node.group) |i| {
            const group = groups[i];
            var font = tag_style;
            font.color = p.accent;
            group.paint(c, .{ .x = center.x, .y = center.y - (label.size.h + 6) * scale / 2 }, scale, font);
            center.y += (group.size.h + 6) * scale / 2;
        }
        var font = label_style;
        font.color = p.ink;
        label.paint(c, center, scale, font);
    }
}

fn nodeBounds(kind: diagram.mermaid.Shape, title: layout.Size, group: layout.Size) layout.Rect {
    const w = @max(24, title.w, group.w);
    const h = @max(14, title.h + if (group.h > 0) group.h + 6 else 0);
    return switch (kind) {
        .diamond => .{ .w = 2 * (w + 12), .h = 2 * (h + 9) },
        .circle => blk: {
            const d = @sqrt(w * w + h * h) + 22;
            break :blk .{ .w = d, .h = d };
        },
        .stadium => .{ .w = w + h + 18, .h = h + 18 },
        .cylinder => .{ .w = w + 28, .h = h + 38 },
        .box, .rounded => .{ .w = w + 28, .h = h + 18 },
    };
}

fn point(pt: layout.Point, scale: f32) ui.Point {
    return .{ .x = pt.x * scale, .y = pt.y * scale };
}

fn rect(box: layout.Rect, scale: f32) ui.Rect {
    return .{ .x = box.x * scale, .y = box.y * scale, .w = box.w * scale, .h = box.h * scale };
}

fn arrow(cv: *ui.Canvas, a: ui.Point, tip: ui.Point, scale: f32, color: ui.Color) void {
    const length = @abs(tip.x - a.x) + @abs(tip.y - a.y);
    if (length == 0) return;
    const dx = (tip.x - a.x) * scale / length;
    const dy = (tip.y - a.y) * scale / length;
    const x = tip.x - 8 * dx;
    const y = tip.y - 8 * dy;
    cv.triangle(.{ .x = x - 4 * dy, .y = y + 4 * dx }, .{ .x = x + 4 * dy, .y = y - 4 * dx }, tip, color, 7);
}

fn shape(cv: *ui.Canvas, b: ui.Rect, kind: diagram.mermaid.Shape, scale: f32, p: *const Palette) void {
    if (kind == .diamond) {
        const points = [_]ui.Point{
            .{ .x = b.x + b.w / 2, .y = b.y },
            .{ .x = b.x + b.w, .y = b.y + b.h / 2 },
            .{ .x = b.x + b.w / 2, .y = b.y + b.h },
            .{ .x = b.x, .y = b.y + b.h / 2 },
            .{ .x = b.x + b.w / 2, .y = b.y },
        };
        cv.fill(points[0..4], p.paper_raised);
        cv.polyline(&points, .{ .width = 1.3 * scale, .color = p.accent });
        return;
    }
    const d = 1.3 * scale;
    const radius = switch (kind) {
        .circle, .stadium => b.h / 2,
        .rounded, .cylinder => 9 * scale,
        else => 4 * scale,
    };
    cv.rect(b, p.accent, radius);
    cv.rect(.{ .x = b.x + d, .y = b.y + d, .w = b.w - 2 * d, .h = b.h - 2 * d }, p.paper_raised, radius - d);
    if (kind == .cylinder) {
        var lid: [17]ui.Point = undefined;
        for (&lid, 0..) |*pt, i| {
            const angle = std.math.pi * @as(f32, @floatFromInt(i)) / 16;
            pt.* = .{ .x = b.x + b.w / 2 - (b.w / 2 - d) * @cos(angle), .y = b.y + 6 * scale + 5 * scale * @sin(angle) };
        }
        cv.polyline(&lid, .{ .width = d, .color = p.accent });
    }
}
