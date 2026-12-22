//! Present a closed Mermaid fence without letting the prose field edit its delimiters.
const blocks = @import("zig_kit_note").markdown.blocks;
const ui = @import("zig_kit_design").native.ui;
const mermaid = @import("zig_kit_diagram").mermaid;
const Frame = @import("live.zig").Frame;
const dialog = @import("diagram_dialog.zig");

pub fn draw(frame: *Frame, block: blocks.Block, fence: blocks.Fence, width: f32) void {
    const range = block.content;
    const closing: dialog.Closing = .{
        .marker = fence.marker,
        .count = fence.count,
        .after = block.after orelse frame.a.text().len,
    };
    const a = frame.a;
    const c = frame.c;
    const p = frame.p;
    const body = a.text()[range.start..range.end];
    const box = ui.div(c).column().wFull().p(8).gap(6).itemsCenter().rounded(9)
        .bg(p.paper_raised).border(p.hairline).clip();
    defer box.end();
    if (a.mode == .preview) {
        const hit = box.control().interaction();
        ui.access.describe(c, box.index, .{ .role = .button, .label = "编辑 Mermaid 图表" });
        if (hit.hovered) _ = box.border(p.accent);
        if (hit.clicked and a.live.selection.drag == null and !a.inputComposing(c) and
            dialog.begin(a, range, closing)) c.changed = true;
    }
    if (mermaid.parse(c.alloc(), body)) |graph| {
        @import("diagram_view.zig").draw(c, p, graph, width - 16, 620) catch {
            ui.text(c, "无法排版图表，仍可编辑源码", .{ .size = 12, .color = p.caution });
        };
    } else {
        ui.text(c, "无法预览 Mermaid 图表", .{ .size = 12, .color = p.caution });
        if (body.len > 0 and body.len <= 32 * 1024)
            ui.text(c, body, .{ .mono = true, .size = 13, .color = p.ink, .wrap = true });
    }
}
