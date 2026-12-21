//! Reusable offscreen UI test session built on NanoUI's Tester.
//!
//! The caller owns application state and supplies a NanoUI view that closes
//! over it. Session owns one Tester and provides semantic interaction helpers.
const std = @import("std");
const ui = @import("nanoui").ui;

pub const Session = struct {
    inner: ui.Tester,
    ctx: *ui.Context,

    pub fn init(
        session: *Session,
        allocator: std.mem.Allocator,
        view: ui.View,
        options: ui.TesterOptions,
    ) !void {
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
        for (session.ctx.a11y_items.items) |item| {
            if (std.mem.eql(u8, item.label, label)) return session.ctx.rects.get(item.id);
        }
        return null;
    }

    pub fn expectControl(session: *Session, label: []const u8) !ui.Rect {
        return session.control(label) orelse error.ControlNotFound;
    }

    pub fn isSelected(session: *Session, label: []const u8) !bool {
        for (session.ctx.a11y_items.items) |item| {
            if (std.mem.eql(u8, item.label, label)) return item.selected;
        }
        return error.ControlNotFound;
    }

    pub fn clickControl(session: *Session, label: []const u8) !void {
        const rect = try session.expectControl(label);
        session.click(rect.x + rect.w / 2, rect.y + rect.h / 2);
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

    pub fn tester(session: *Session) *ui.Tester {
        return &session.inner;
    }
};
