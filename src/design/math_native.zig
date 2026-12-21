//! Current NanoUI adapter for UI-independent math glyph and stroke operations.
const std = @import("std");
const ui = @import("nanoui").ui;
const math = @import("zig_kit_math");

fn textStyle(style: math.Style) ui.TextStyle {
    return .{
        .size = 20 / @as(f32, @floatFromInt(style.level + 1)),
        .family = switch (style.font) {
            .mono => "Consolas, Cambria Math, Georgia",
            .calligraphic => "Cambria Math, STIX Two Math, Georgia",
            else => "Cambria Math, STIX Two Math, Georgia",
        },
        .italic = style.font == .italic or style.font == .calligraphic,
        .weight = if (style.font == .bold or style.font == .blackboard) .bold else .regular,
    };
}

fn measure(raw: ?*anyopaque, codepoint: u21, style: math.Style) math.Metrics {
    const c: *ui.Context = @ptrCast(@alignCast(raw.?));
    const font_style = textStyle(style);
    const font = c.text.font(font_style);
    if (codepoint == 0) return .{ .width = 0, .ascent = font.ascent, .descent = font.descent, .em = font_style.size };
    var encoded: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(codepoint, &encoded) catch return .{ .width = 0, .ascent = font.ascent, .descent = font.descent, .em = font_style.size };
    const shaped = c.text.layout(encoded[0..len], font_style);
    return .{ .width = shaped.width, .ascent = font.ascent, .descent = font.descent, .em = font_style.size };
}

pub fn layout(c: *ui.Context, output: *math.Layout, source: []const u8) math.Error!void {
    return math.layout(output, source, measure, c);
}

pub fn draw(layout_result: *const math.Layout, c: *ui.Context, color: ui.Color, width: f32, height: f32) void {
    const surface = ui.div(c).absolute().offset(0, 0).size(width, height);
    defer surface.end();
    const canvas = ui.canvas(c, .{ .width = .{ .px = width }, .height = .{ .px = height } });
    const origin_x = @max(0, (width - layout_result.box.width) / 2);
    const origin_y = @max(0, (height - layout_result.height) / 2);
    for (layout_result.operations()) |op| switch (op) {
        .glyph => |glyph| {
            var encoded: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(glyph.codepoint, &encoded) catch continue;
            const style = textStyle(glyph.style);
            const font = c.text.font(style);
            const shaped = c.text.layout(encoded[0..len], style);
            const box = ui.div(c).absolute().offset(origin_x + glyph.x, origin_y + glyph.baseline - font.ascent)
                .size(shaped.width, font.lineHeight());
            defer box.end();
            const glyph_color = switch (glyph.style.color) {
                .default => color,
                .red => ui.Color.hex(0xdc2626),
                .blue => ui.Color.hex(0x2563eb),
                .green => ui.Color.hex(0x16a34a),
            };
            ui.text(c, encoded[0..len], .{ .size = style.size, .family = style.family, .italic = style.italic, .weight = style.weight, .color = glyph_color });
        },
        .stroke => |line| canvas.line(
            .{ .x = origin_x + line.x1, .y = origin_y + line.y1 },
            .{ .x = origin_x + line.x2, .y = origin_y + line.y2 },
            .{ .width = line.width, .color = color },
        ),
    };
}

test "NanoUI adapter lays out and draws a formula in a tester frame" {
    const Session = @import("zig_kit_testing").Session;
    const testing = std.testing;
    const View = struct {
        fn render(_: *u8, c: *ui.Context) void {
            var layout_result: math.Layout = .{};
            if (layout(c, &layout_result, "E = mc^2")) |_| {
                draw(&layout_result, c, c.theme.text, 300, 42);
            } else |_| {}
        }
    };
    var state: u8 = 0;
    var session: Session = undefined;
    try session.init(testing.allocator, .init(&state, View.render), .{ .width = 360, .height = 80, .scale = 1 });
    defer session.deinit();
    try testing.expect(session.hasText("E"));
    try testing.expect(session.hasText("2"));
    const pixels = try session.render(testing.allocator);
    defer pixels.deinit(testing.allocator);
    try testing.expect(pixels.width > 0 and pixels.height > 0);
}
