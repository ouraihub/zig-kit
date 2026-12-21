//! Reusable offscreen UI test session built on NanoUI's Tester.
//!
//! The caller owns application state and supplies a NanoUI view that closes
//! over it. Session owns one Tester and provides semantic interaction helpers.
const std = @import("std");
const ui = @import("nanoui").ui;
const RenderResult = @typeInfo(@TypeOf(ui.Tester.render)).@"fn".return_type.?;
pub const Image = @typeInfo(RenderResult).error_union.payload;
pub const TextSystem = @typeInfo(@FieldType(ui.Tester, "text")).pointer.child;
pub const Element = ui.access.Element;

pub const Session = struct {
    inner: ui.Tester,
    ctx: *ui.Context,

    pub fn init(session: *Session, allocator: std.mem.Allocator, view: ui.View, options: ui.TesterOptions) !void {
        session.inner = undefined;
        try session.inner.init(allocator, view, options);
        session.ctx = &session.inner.ctx;
    }

    pub fn deinit(session: *Session) void {
        session.inner.deinit();
    }

    pub fn frame(session: *Session) void {
        session.inner.frame();
    }

    pub fn settle(session: *Session, max_seconds: f32) void {
        session.inner.settle(max_seconds);
    }

    pub fn advance(session: *Session, seconds: f32) void {
        session.inner.advance(seconds);
    }

    pub fn resize(session: *Session, width: f32, height: f32) void {
        session.inner.resize(width, height);
    }

    pub fn findText(session: *Session, value: []const u8) ?ui.Rect {
        return session.inner.findText(value);
    }

    pub fn expectText(session: *Session, value: []const u8) !ui.Rect {
        return session.findText(value) orelse error.TextNotFound;
    }

    pub fn hasText(session: *Session, value: []const u8) bool {
        return session.inner.hasText(value);
    }

    pub fn containsText(session: *Session, value: []const u8) bool {
        return session.inner.containsText(value);
    }

    pub fn clickText(session: *Session, value: []const u8) !void {
        try session.inner.clickText(value);
    }

    pub fn control(session: *Session, label: []const u8) ?ui.Rect {
        var arena = std.heap.ArenaAllocator.init(session.inner.gpa);
        defer arena.deinit();
        var items: std.ArrayList(ui.access.Element) = .empty;
        ui.access.tree(session.ctx, arena.allocator(), &items) catch return null;
        for (items.items) |item| if (std.mem.eql(u8, item.label, label)) return item.rect;
        return null;
    }

    pub fn expectControl(session: *Session, label: []const u8) !ui.Rect {
        return session.control(label) orelse error.ControlNotFound;
    }

    pub fn expectControlRole(session: *Session, label: []const u8, role: ui.access.Role) !ui.Rect {
        const item = try session.expectElement(label, role);
        return item.rect;
    }

    pub fn expectElement(session: *Session, label: []const u8, role: ui.access.Role) !Element {
        var arena = std.heap.ArenaAllocator.init(session.inner.gpa);
        defer arena.deinit();
        var items: std.ArrayList(Element) = .empty;
        try ui.access.tree(session.ctx, arena.allocator(), &items);
        for (items.items) |item| {
            if (item.role == role and std.mem.eql(u8, item.label, label)) return item;
        }
        return error.ControlNotFound;
    }

    pub fn isSelected(session: *Session, label: []const u8) !bool {
        var found = false;
        for (session.ctx.a11y_items.items) |item| {
            if (!std.mem.eql(u8, item.label, label)) continue;
            found = true;
            if (item.selected) return true;
        }
        if (found) return false;
        return error.ControlNotFound;
    }

    pub fn registeredSelected(session: *Session, label: []const u8) !bool {
        var found = false;
        for (session.ctx.a11y_items.items) |item| {
            if (!std.mem.eql(u8, item.label, label)) continue;
            found = true;
            if (item.selected) return true;
        }
        if (found) return false;
        return error.ControlNotFound;
    }

    pub fn clickControl(session: *Session, label: []const u8, role: ui.access.Role) !void {
        const element = try session.expectElement(label, role);
        session.inner.click(element.rect.x + element.rect.w / 2, element.rect.y + element.rect.h / 2);
    }

    pub fn moveTo(session: *Session, x: f32, y: f32) void {
        session.inner.moveTo(x, y);
    }

    pub fn move(session: *Session, x: f32, y: f32) void {
        session.inner.move(x, y);
    }

    pub fn down(session: *Session, x: f32, y: f32) void {
        session.inner.down(x, y);
    }

    pub fn up(session: *Session) void {
        session.inner.up();
    }

    pub fn click(session: *Session, x: f32, y: f32) void {
        session.inner.click(x, y);
    }

    pub fn doubleClick(session: *Session, x: f32, y: f32) void {
        session.inner.doubleClick(x, y);
    }

    pub fn drag(session: *Session, x1: f32, y1: f32, x2: f32, y2: f32) void {
        session.inner.drag(x1, y1, x2, y2);
    }

    pub fn typeText(session: *Session, value: []const u8) void {
        session.inner.typeText(value);
    }

    pub fn textOps(session: *Session, ops: []const ui.TextOp) void {
        session.inner.textOps(ops);
    }

    pub fn hoverText(session: *Session, value: []const u8) !void {
        try session.inner.hoverText(value);
    }

    pub fn scroll(session: *Session, x: f32, y: f32, dy: f32) void {
        session.inner.scroll(x, y, dy);
    }

    pub fn clipboard(session: *Session) []const u8 {
        return session.inner.clipboard.items;
    }

    pub fn key(session: *Session, key_value: anytype) void {
        session.inner.key(key_value);
    }

    pub fn shortcut(session: *Session, shortcut_value: ui.Shortcut) bool {
        return session.inner.shortcut(shortcut_value);
    }

    pub fn setMods(session: *Session, mods: anytype) void {
        const Fields = @TypeOf(mods);
        session.inner.setMods(.{
            .cmd = if (@hasField(Fields, "cmd")) mods.cmd else false,
            .ctrl = if (@hasField(Fields, "ctrl")) mods.ctrl else false,
            .alt = if (@hasField(Fields, "alt")) mods.alt else false,
            .shift = if (@hasField(Fields, "shift")) mods.shift else false,
        });
    }

    pub fn textSystem(session: *Session) *TextSystem {
        return session.inner.text;
    }

    pub fn render(session: *Session, allocator: std.mem.Allocator) !Image {
        return session.inner.render(allocator);
    }

    pub fn screenshot(session: *Session, path: []const u8) !void {
        try session.inner.screenshot(path);
    }

    pub fn writePng(session: *Session, allocator: std.mem.Allocator, io: std.Io, path: []const u8) !void {
        const pixels = try session.inner.render(allocator);
        defer pixels.deinit(allocator);
        try ui.png.writePng(allocator, io, path, pixels);
    }

    pub fn tester(session: *Session) *ui.Tester {
        return &session.inner;
    }
};
