//! Lucide-style editor icons. One 24-unit SVG grid, 2-unit rounded strokes.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;

fn icon(name: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "ink-undo")) return doc("<path d=\"M9 14 4 9l5-5\"/><path d=\"M4 9h10.5a5.5 5.5 0 0 1 5.5 5.5 5.5 5.5 0 0 1-5.5 5.5H11\"/>");
    if (std.mem.eql(u8, name, "ink-redo")) return doc("<path d=\"m15 14 5-5-5-5\"/><path d=\"M20 9H9.5A5.5 5.5 0 0 0 4 14.5 5.5 5.5 0 0 0 9.5 20H13\"/>");
    if (std.mem.eql(u8, name, "ink-paragraph")) return doc("<path d=\"M13 4v16\"/><path d=\"M17 4v16\"/><path d=\"M19 4H9.5a4.5 4.5 0 0 0 0 9H13\"/>");
    if (std.mem.eql(u8, name, "ink-bold")) return doc("<path d=\"M6 12h8a4 4 0 0 1 0 8H6z\"/><path d=\"M6 4h7a4 4 0 0 1 0 8H6z\"/>");
    if (std.mem.eql(u8, name, "ink-italic")) return doc("<line x1=\"19\" y1=\"4\" x2=\"10\" y2=\"4\"/><line x1=\"14\" y1=\"20\" x2=\"5\" y2=\"20\"/><line x1=\"15\" y1=\"4\" x2=\"9\" y2=\"20\"/>");
    if (std.mem.eql(u8, name, "ink-underline")) return doc("<path d=\"M6 4v7a6 6 0 0 0 12 0V4\"/><line x1=\"4\" y1=\"20\" x2=\"20\" y2=\"20\"/>");
    if (std.mem.eql(u8, name, "ink-strikethrough")) return doc("<path d=\"M16 4H9a3 3 0 0 0-2.83 4\"/><path d=\"M14 12a4 4 0 0 1 0 8H6\"/><line x1=\"4\" y1=\"12\" x2=\"20\" y2=\"12\"/>");
    if (std.mem.eql(u8, name, "ink-code-xml")) return doc("<path d=\"m18 16 4-4-4-4\"/><path d=\"m6 8-4 4 4 4\"/><path d=\"m14.5 4-5 16\"/>");
    if (std.mem.eql(u8, name, "ink-square-code")) return doc("<path d=\"m10 9-3 3 3 3\"/><path d=\"m14 15 3-3-3-3\"/><rect x=\"3\" y=\"3\" width=\"18\" height=\"18\" rx=\"2\"/>");
    if (std.mem.eql(u8, name, "ink-highlighter")) return doc("<path d=\"m9 11-6 6v3h9l3-3\"/><path d=\"m22 12-4.6 4.6a2 2 0 0 1-2.8 0l-5.2-5.2a2 2 0 0 1 0-2.8L14 4\"/>");
    if (std.mem.eql(u8, name, "ink-palette")) return doc(
        "<path d=\"M12 3a9 9 0 0 0 0 18h1a1.5 1.5 0 0 0 1.2-2.4l-.4-.6a1.5 1.5 0 0 1 1.2-2.4H17a4 4 0 0 0 4-4A9 9 0 0 0 12 3Z\"/>" ++
            "<path d=\"M7.5 12h.01M9 7.5h.01M14 7h.01M17.5 10.5h.01\"/>",
    );
    if (std.mem.eql(u8, name, "ink-list")) return doc("<path d=\"M3 5h.01\"/><path d=\"M3 12h.01\"/><path d=\"M3 19h.01\"/><path d=\"M8 5h13\"/><path d=\"M8 12h13\"/><path d=\"M8 19h13\"/>");
    if (std.mem.eql(u8, name, "ink-list-ordered")) return doc("<path d=\"M11 5h10\"/><path d=\"M11 12h10\"/><path d=\"M11 19h10\"/><path d=\"M4 4h1v5\"/><path d=\"M4 9h2\"/><path d=\"M6.5 20H3.4c0-1 2.6-1.925 2.6-3.5a1.5 1.5 0 0 0-2.6-1.02\"/>");
    if (std.mem.eql(u8, name, "ink-list-todo")) return doc("<path d=\"M13 5h8\"/><path d=\"M13 12h8\"/><path d=\"M13 19h8\"/><path d=\"m3 17 2 2 4-4\"/><rect x=\"3\" y=\"4\" width=\"6\" height=\"6\" rx=\"1\"/>");
    if (std.mem.eql(u8, name, "ink-quote")) return doc("<path d=\"M16 3a2 2 0 0 0-2 2v6a2 2 0 0 0 2 2 1 1 0 0 1 1 1v1a2 2 0 0 1-2 2 1 1 0 0 0-1 1v2a1 1 0 0 0 1 1 6 6 0 0 0 6-6V5a2 2 0 0 0-2-2z\"/><path d=\"M5 3a2 2 0 0 0-2 2v6a2 2 0 0 0 2 2 1 1 0 0 1 1 1v1a2 2 0 0 1-2 2 1 1 0 0 0-1 1v2a1 1 0 0 0 1 1 6 6 0 0 0 6-6V5a2 2 0 0 0-2-2z\"/>");
    if (std.mem.eql(u8, name, "ink-check")) return doc("<path d=\"m5 12 4 4L19 6\"/>");
    if (std.mem.eql(u8, name, "ink-link")) return doc("<path d=\"M10 13a5 5 0 0 0 7.07.07l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71\"/><path d=\"M14 11a5 5 0 0 0-7.07-.07l-3 3A5 5 0 0 0 11 21l1.71-1.71\"/><line x1=\"8\" y1=\"12\" x2=\"16\" y2=\"12\"/>");
    if (std.mem.eql(u8, name, "ink-image")) return doc("<rect width=\"18\" height=\"18\" x=\"3\" y=\"3\" rx=\"2\" ry=\"2\"/><circle cx=\"9\" cy=\"9\" r=\"2\"/><path d=\"m21 15-3.086-3.086a2 2 0 0 0-2.828 0L6 21\"/>");
    if (std.mem.eql(u8, name, "ink-table")) return doc("<path d=\"M12 3v18\"/><rect width=\"18\" height=\"18\" x=\"3\" y=\"3\" rx=\"2\"/><path d=\"M3 9h18\"/><path d=\"M3 15h18\"/>");
    if (std.mem.eql(u8, name, "ink-sigma")) return doc("<path d=\"M18 7V5a1 1 0 0 0-1-1H6.5a.5.5 0 0 0-.4.8l4.5 6a2 2 0 0 1 0 2.4l-4.5 6a.5.5 0 0 0 .4.8H17a1 1 0 0 0 1-1v-2\"/>");
    if (std.mem.eql(u8, name, "ink-mermaid")) return doc("<rect width=\"8\" height=\"8\" x=\"3\" y=\"3\" rx=\"2\"/><path d=\"M7 11v4a2 2 0 0 0 2 2h4\"/><rect width=\"8\" height=\"8\" x=\"13\" y=\"13\" rx=\"2\"/>");
    if (std.mem.eql(u8, name, "ink-eraser")) return doc("<path d=\"M21 21H8a2 2 0 0 1-1.42-.587l-3.994-3.999a2 2 0 0 1 0-2.828l10-10a2 2 0 0 1 2.829 0l5.999 6a2 2 0 0 1 0 2.828L12.834 21\"/><path d=\"m5.082 11.09 8.828 8.828\"/>");
    return doc("<path d=\"M5 12h14\"/>");
}

fn doc(comptime paths: []const u8) []const u8 {
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">" ++ paths ++ "</svg>";
}

pub fn draw(c: *ui.Context, name: []const u8, color: ui.Color, size: f32) void {
    _ = ui.svg(c, .{ .key = name, .bytes = icon(name), .size = size, .color = color });
}
