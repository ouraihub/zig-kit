//! Current NanoUI adapter for UI-independent math glyph and stroke operations.
const std = @import("std");
const ui = @import("nanoui").ui;
const math = @import("zig_kit_math");

fn textStyle(style: math.Style) ui.TextStyle {
    // Cambria Math's MATH table uses 73% and 60% of the base size for scripts.
    const size: f32 = switch (style.level) {
        0 => 20,
        1 => 14.6,
        else => 12,
    };
    const italic = style.font == .italic or style.font == .calligraphic;
    return .{
        .size = size,
        .family = if (style.font == .mono)
            "Consolas, Cambria Math, Georgia"
        else
            "Cambria Math, STIX Two Math, Georgia",
        .italic = italic,
        .weight = if (style.font == .bold or style.font == .blackboard) .bold else .regular,
        // Glyphs are laid out individually; leave room for italic overhang in scripts.
        .tracking = if (italic and style.level > 0) size * 0.12 else 0,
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

/// Centers the formula in the supplied bounds, shrinking only when needed.
pub fn draw(layout_result: *const math.Layout, c: *ui.Context, color: ui.Color, width: f32, height: f32) void {
    if (width <= 0 or height <= 0 or layout_result.count == 0) return;
    const scale = @min(1, width / layout_result.box.width, height / layout_result.height);
    const surface = ui.div(c).absolute().size(width, height);
    defer surface.end();
    const canvas = ui.canvas(c, .{ .width = .{ .px = width }, .height = .{ .px = height } });
    const origin_x = (width - scale * layout_result.box.width) / 2;
    const origin_y = (height - scale * layout_result.height) / 2;
    for (layout_result.operations()) |op| switch (op) {
        .glyph => |glyph| {
            var encoded: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(glyph.codepoint, &encoded) catch continue;
            var style = textStyle(glyph.style);
            style.size *= scale;
            style.tracking *= scale;
            const font = c.text.font(style);
            const box = ui.div(c).absolute().offset(
                origin_x + scale * glyph.x,
                origin_y + scale * glyph.baseline - font.ascent - font.leading / 2,
            );
            defer box.end();
            style.color = switch (glyph.style.color) {
                .default => color,
                .red => ui.Color.hex(0xdc2626),
                .blue => ui.Color.hex(0x2563eb),
                .green => ui.Color.hex(0x16a34a),
            };
            ui.text(c, encoded[0..len], style);
        },
        .stroke => |line| canvas.line(
            .{ .x = origin_x + scale * line.x1, .y = origin_y + scale * line.y1 },
            .{ .x = origin_x + scale * line.x2, .y = origin_y + scale * line.y2 },
            .{ .width = scale * line.width, .color = color },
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
