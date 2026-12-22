//! Document panes and shared status labels. Only the editable pane owns text input.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Editor = @import("state.zig").Editor;
const Palette = @import("zig_kit_design").yoru.Palette;
const C = ui.Context;
const document = @import("document.zig");
const source_input = @import("source_input.zig");

pub const Stats = struct {
    words: usize = 0,
    crlf: bool = false,

    pub fn init(text: []const u8) Stats {
        var result: Stats = .{};
        var latin = false;
        // Count ASCII word runs and individual CJK characters, excluding Markdown punctuation.
        for (text, 0..) |b, i| {
            if (b == '\n' and i > 0 and text[i - 1] == '\r') result.crlf = true;
            const letter = std.ascii.isAlphanumeric(b);
            if (letter and !latin) result.words += 1;
            latin = letter;
            if (b >= 0xe3 and b <= 0xe9 and i + 2 < text.len) {
                const cp = std.unicode.utf8Decode(text[i..][0..3]) catch continue;
                if ((cp >= 0x3400 and cp <= 0x9fff) or (cp >= 0x3040 and cp <= 0x30ff)) result.words += 1;
            }
        }
        return result;
    }
};

pub fn statusInfo(a: *const Editor, c: *C, p: *const Palette, width: f32) void {
    ui.text(c, c.print("{d} 词", .{a.stats.words}), .{ .size = 12, .color = p.ink_faint });
    if (width >= 600 and a.stats.words != 0)
        ui.text(c, c.print("约 {d} 分钟读完", .{(a.stats.words + 299) / 300}), .{ .size = 12, .color = p.ink_faint });
    if (width > 430) ui.text(c, if (a.stats.crlf) "CRLF" else "LF", .{ .size = 11.5, .color = p.ink_faint });
    ui.text(c, "UTF-8", .{ .size = 11.5, .color = p.ink_faint });
}

fn source(a: *Editor, c: *C, p: *const Palette, w: f32, split: bool) void {
    const top: f32 = if (split) 30 else 52;
    const lh: f32 = if (split) 23.8 else 28;
    const inset = @min(w * 0.12, if (split) @as(f32, 29) else @max(32, (w - 780) / 2));
    const page = ui.div(c).column().w(w).hFull().pl(inset).pr(inset + 10).pt(top).clip();
    defer page.end();
    const available = if (c.rects.get(page.id())) |rect| rect.h - top - 4 else c.size.h - 86 - top;
    const lines: u16 = @intFromFloat(std.math.clamp(@floor(available / lh), 4, 4096));
    if (!source_input.load(a)) return;
    const field_buffer = &a.source_field;
    const shift = c.input.shift;
    const input = source_input.prepare(a, c);
    ui.key(c, "editor");
    const edited = ui.textField(c, field_buffer, .{
        .placeholder = if (split) "" else a.placeholder,
        .placeholder_color = p.ink_faint.mix(p.paper, 0.25),
        .width = .fill,
        .bare = true,
        .multiline = true,
        .mono = split,
        .size = if (split) 14 else 16,
        .line_height = lh,
        .caret_color = p.accent,
        .max_lines = lines,
    });
    c.input.shift = shift;
    source_input.accept(a, c, edited, input);
    if (field_buffer.text().len != 0) {
        const field = c.node(page.index).last_child;
        const colors = a.codeColors(p);
        @import("code.zig").styleSource(c, p, field, &colors, a.code_colors != null);
    }
    if (split) {
        const scroll = if (c.edits.getPtr(field_buffer.last_id)) |e| e.scroll_y else 0;
        const y = 1 + @as(f32, @floatFromInt(edited.line)) * lh - scroll;
        if (y >= 0 and y < available)
            ui.div(c).absolute().offset(-inset, y).size(w - 11, lh).bg(p.ink.alpha(0.035)).end();
    }
    const space = ui.div(c).wFull().grow();
    const hit = c.interact(space.index, .{});
    if (hit.hovered) c.cursor_text = true;
    if (hit.clicked) {
        const end = a.text().len;
        document.navigate(a, end, end);
        c.changed = true;
    }
    space.end();
}

pub fn draw(a: *Editor, c: *C, p: *const Palette, width: f32) void {
    const col = ui.div(c).column().sizeFull();
    defer col.end();
    a.paper_rect = c.rects.get(col.id()) orelse .{ .w = c.size.w, .h = c.size.h };
    const split = a.mode == .split;
    document.historyKey(a, c);
    {
        const panes = ui.div(c).row().wFull().grow().clip();
        defer panes.end();
        const w = if (split) @floor((width - 1) / 2) else width;
        if (a.mode != .preview) source(a, c, p, w, split);
        if (split) ui.div(c).hFull().w(1).bg(p.hairline).end();
        if (a.mode != .edit) {
            const left = @min(w * 0.15, if (split) @as(f32, 36) else @max(56, (w - 790) / 2));
            ui.key(c, "reading");
            const page = ui.div(c).column().grow().hFull().pl(left).pr(left + 10)
                .pt(if (split) 39 else 55).bg(if (split) p.paper.mix(p.chrome, 0.27) else p.paper).scrollY().scrollBarFades();
            defer page.end();
            const table_bar = if (split) null else @import("table_toolbar.zig").State.begin(a, c);
            var frame = @import("live.zig").Frame{ .a = a, .c = c, .p = p, .scroll_id = page.id() };
            @import("reading.zig").draw(&frame, w - 2 * left - 10, table_bar);
            const tail = ui.div(c).wFull().h(c.size.h * 0.40);
            const hit = c.interact(tail.index, .{});
            if (hit.hovered) c.cursor_text = true;
            if (hit.clicked) frame.click = a.text().len;
            tail.end();
            frame.finish();
            if (!split and !a.live.composing) document.syncPreviewSelection(a);
            if (table_bar) |bar| bar.draw(a, c, p, page.id());
        }
    }
}

test "status distinguishes mixed CJK and English from Markdown marks" {
    const stats = Stats.init("# 春日 **Ink**\r\n\r\n- 笔记 2026");
    try std.testing.expectEqual(@as(usize, 6), stats.words);
    try std.testing.expect(stats.crlf);
    try std.testing.expect(!Stats.init("# \n").crlf);
}
