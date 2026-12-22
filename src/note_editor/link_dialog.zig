//! Modal Markdown hyperlink editor. Editor owns the target range and transient field buffers.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Editor = @import("state.zig").Editor;
const Palette = @import("zig_kit_design").yoru.Palette;
const Range = @import("position.zig").Range;
const mem = std.mem;

pub const Kind = enum { link, image };

pub const State = struct {
    kind: Kind = .link,
    address: ui.TextBuffer = .{},
    text: ui.TextBuffer = .{},
    title: ui.TextBuffer = .{},
    range: Range = .{ .start = 0, .end = 0 },
    tab: u64 = 0,
    revision: u64 = 0,
    open: bool = false,
    focus_pending: bool = false,

    pub fn deinit(s: *State) void {
        s.address.deinit();
        s.text.deinit();
        s.title.deinit();
        s.* = .{};
    }
};

pub fn begin(a: *Editor, kind: Kind) void {
    if (!a.editing or a.mode != .preview or a.live.composing or a.live.selection.drag != null) return;
    const at = a.live.caret orelse 0;
    const range: Range = a.live.selection.range(at) orelse .{ .start = at, .end = at };
    const s = &a.link_dialog;
    s.kind = kind;
    s.address.set(if (kind == .link) "https://" else "");
    s.title.clear();
    s.text.set(a.text()[range.start..range.end]);
    s.address.focus();
    s.range = range;
    s.tab = a.key();
    s.revision = a.target().revision;
    s.open = true;
    s.focus_pending = true;
}

fn appendEscaped(out: *std.ArrayList(u8), allocator: mem.Allocator, value: []const u8, chars: []const u8) mem.Allocator.Error!void {
    for (value) |ch| {
        if (mem.indexOfScalar(u8, chars, ch) != null) try out.append(allocator, '\\');
        try out.append(allocator, ch);
    }
}

pub fn imageMarkdown(allocator: mem.Allocator, description: []const u8, source: []const u8) mem.Allocator.Error![]u8 {
    var normalized = std.ArrayList(u8).empty;
    defer normalized.deinit(allocator);
    for (source) |ch| try normalized.append(allocator, if (ch == '\\') '/' else ch);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "![");
    try appendEscaped(&out, allocator, description, "\\[]");
    try out.appendSlice(allocator, "](");
    try appendEscaped(&out, allocator, normalized.items, "\\()");
    try out.append(allocator, ')');
    return out.toOwnedSlice(allocator);
}

pub fn markdown(allocator: mem.Allocator, text: []const u8, address: []const u8, title: []const u8) mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.append(allocator, '[');
    try appendEscaped(&out, allocator, text, "\\[]");
    try out.appendSlice(allocator, "](");
    try appendEscaped(&out, allocator, address, "\\()");
    if (title.len > 0) {
        try out.appendSlice(allocator, " \"");
        try appendEscaped(&out, allocator, title, "\\\"");
        try out.append(allocator, '"');
    }
    try out.append(allocator, ')');
    return out.toOwnedSlice(allocator);
}

fn label(c: *ui.Context, text: []const u8, p: *const Palette) void {
    ui.text(c, text, .{ .size = 13, .color = p.ink_soft });
}

fn field(c: *ui.Context, p: *const Palette, name: []const u8, buffer: *ui.TextBuffer, placeholder: []const u8) void {
    const row = ui.div(c).row().wFull().h(34).itemsCenter().gap(10);
    defer row.end();
    const caption = ui.div(c).w(84).itemsCenter();
    label(c, name, p);
    caption.end();
    ui.key(c, c.print("link-{s}", .{name}));
    const input = ui.div(c).grow().rounded(7).bg(p.chrome).border(p.hairline);
    defer input.end();
    const text = ui.textField(c, buffer, .{ .placeholder = placeholder, .width = .fill, .size = 13 });
    if (text.focused) _ = input.border(p.accent);
}

fn button(c: *ui.Context, p: *const Palette, name: []const u8, primary: bool) bool {
    ui.key(c, name);
    const control = ui.div(c).size(56, 30).center().rounded(7).control();
    defer control.end();
    const hit = control.interaction();
    ui.access.describe(c, control.index, .{ .role = .button, .label = name });
    _ = control.bg(if (primary) p.accent else p.paper_raised);
    _ = control.border(p.hairline);
    ui.text(c, name, .{ .size = 13, .color = if (primary) p.paper else p.ink_soft });
    return hit.clicked;
}

fn chooseFileButton(c: *ui.Context, p: *const Palette) bool {
    ui.key(c, "link-image-choose-file");
    const control = ui.div(c).row().size(112, 30).px(10).gap(6).itemsCenter().rounded(7).control();
    defer control.end();
    const hit = control.interaction();
    ui.access.describe(c, control.index, .{ .role = .button, .label = "选择图片文件" });
    if (hit.hovered) _ = control.bg(p.chrome_hover);
    ui.icon(c, "folder-open", .{ .size = 15, .color = p.ink_soft });
    ui.text(c, "选择文件…", .{ .size = 12, .color = p.ink_soft });
    return hit.clicked;
}

fn pickImage(a: *Editor, c: *ui.Context) void {
    const target = a.target();
    if (!a.editing or target.identity.id != a.link_dialog.tab or target.revision != a.link_dialog.revision) return;
    a.image_request = target;
    c.changed = true;
}

fn close(a: *Editor, c: *ui.Context) void {
    a.link_dialog.open = false;
    a.link_dialog.focus_pending = false;
    if (a.editing and a.mode == .preview) {
        a.live.field.focus();
        c.focus = a.live.field.last_id;
    }
    c.changed = true;
}

pub fn draw(a: *Editor, c: *ui.Context, p: *const Palette) void {
    const s = &a.link_dialog;
    if (!s.open) return;
    if (c.input.key == .escape and !a.inputComposing(c)) {
        c.input.key = null;
        close(a, c);
        return;
    }
    const backdrop = ui.div(c).fixed().size(c.size.w, c.size.h).layer(20).bg(p.ink.alpha(0.20)).occlude();
    const back_hit = backdrop.interaction();
    backdrop.end();
    if (back_hit.clicked) return close(a, c);

    const image = s.kind == .image;
    const height: f32 = if (image) 270 else 250;
    const width = @min(@as(f32, 460), c.size.w - 24);
    const panel_y = (c.size.h - height) / 2;
    const panel = ui.div(c).fixed().offset((c.size.w - width) / 2, panel_y).layer(21)
        .size(width, height).column().rounded(15).bg(p.paper_raised).border(p.hairline).occlude()
        .shadow(.{ .color = p.shadow.alpha(0.24), .y = 10, .blur = 24 });
    defer panel.end();
    {
        const heading = ui.div(c).row().wFull().h(48).px(18).itemsCenter();
        defer heading.end();
        ui.text(c, if (image) "插入图片" else "超链接", .{ .size = 14, .weight = .bold, .color = p.ink });
        ui.spacer(c);
        if (button(c, p, "关闭", false)) return close(a, c);
    }
    {
        const body = ui.div(c).column().wFull().grow().px(18).pt(3).gap(7);
        defer body.end();
        if (s.focus_pending) {
            s.address.focus();
            c.focus = s.address.last_id;
            s.focus_pending = false;
        }
        field(c, p, if (image) "来源" else "地址", &s.address, if (image) "图片路径或网址" else "https://… / ./notes.md / #heading");
        field(c, p, if (image) "描述" else "文字", &s.text, if (image) "图片无法显示时的替代文字" else "显示在文档中的文字");
        if (!image) field(c, p, "标题", &s.title, "可选，鼠标悬停时显示");
    }
    {
        const footer = ui.div(c).row().wFull().h(54).px(18).itemsCenter().gap(8);
        defer footer.end();
        if (image and chooseFileButton(c, p)) pickImage(a, c);
        ui.spacer(c);
        if (button(c, p, "取消", false)) return close(a, c);
        if (button(c, p, "插入", true)) {
            if (a.live.composing or !a.editing or a.mode != .preview or a.key() != s.tab or
                s.revision != a.target().revision or s.range.end > a.text().len)
            {
                a.notice = "文档已变化，请重新插入超链接";
                return close(a, c);
            }
            if (s.address.text().len == 0 or s.text.text().len == 0) {
                a.notice = if (image) "请填写图片来源和描述" else "请填写地址和显示文字";
                c.changed = true;
                return;
            }
            const value = (if (image)
                imageMarkdown(c.alloc(), s.text.text(), s.address.text())
            else
                markdown(c.alloc(), s.text.text(), s.address.text(), s.title.text())) catch {
                a.notice = if (image) "无法插入图片，内存不足" else "无法插入超链接，内存不足";
                return close(a, c);
            };
            const range = s.range;
            close(a, c);
            @import("toolbar.zig").formatLink(a, c, range, value);
        }
    }
}

test "hyperlink markdown escapes label, destination and optional title" {
    const allocator = std.testing.allocator;
    const actual = try markdown(allocator, "a[b]", "https://x/(y)", "say \"hi\"");
    defer allocator.free(actual);
    try std.testing.expectEqualStrings("[a\\[b\\]](https://x/\\(y\\) \"say \\\"hi\\\"\")", actual);
}

test "image markdown escapes alt text and source delimiters" {
    const allocator = std.testing.allocator;
    const actual = try imageMarkdown(allocator, "a[b]", "./img/(1).png");
    defer allocator.free(actual);
    try std.testing.expectEqualStrings("![a\\[b\\]](./img/\\(1\\).png)", actual);
}
