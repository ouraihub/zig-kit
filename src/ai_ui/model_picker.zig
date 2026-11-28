//! Controlled model picker; selection and catalog refresh remain host actions.
const std = @import("std");
const panel = @import("root.zig");
const control = @import("controls.zig");
const rail = @import("picker_rail.zig");
const icons = @import("picker_icons.zig");
const ui = @import("zig_kit_design").native.ui;
const space = control.space;
const eql = std.mem.eql;
const whitespace = " \t\r\n";
const Navigation = enum { up, down, enter };

pub const Picker = struct {
    query: ui.TextBuffer = .{},
    expanded: std.AutoHashMapUnmanaged(u64, void) = .empty,
    search_folded: std.AutoHashMapUnmanaged(u64, void) = .empty,
    allocator: ?std.mem.Allocator = null,
    highlight: usize = 0,
    current: ?u64 = null,
    reset_scroll: bool = true,

    pub fn deinit(p: *Picker) void {
        p.query.deinit();
        if (p.allocator) |a| {
            p.expanded.deinit(a);
            p.search_folded.deinit(a);
        }
    }

    pub fn reset(p: *Picker, c: *ui.Context) void {
        p.query.clear();
        control.resetEditor(c, &p.query);
        p.query.focus();
        p.search_folded.clearRetainingCapacity();
        p.highlight = 0;
        p.reset_scroll = true;
    }
};

pub fn find(models: []const panel.Model, key: []const u8) ?panel.Model {
    for (models) |model| if (eql(u8, model.key, key)) return model;
    return null;
}

pub fn valid(models: []const panel.Model, choice: ?panel.Choice) bool {
    const picked = choice orelse return false;
    const model = find(models, picked.model) orelse return false;
    return picked.effort == null or hasEffort(model, picked.effort.?);
}

fn hasEffort(model: panel.Model, effort: []const u8) bool {
    for (model.efforts) |option| if (eql(u8, option, effort)) return true;
    return false;
}

fn same(choice: panel.Choice, other: ?panel.Choice) bool {
    const value = other orelse return false;
    return eql(u8, choice.model, value.model) and if (choice.effort) |effort|
        eql(u8, effort, value.effort orelse return false)
    else
        value.effort == null;
}

pub fn effortLabel(value: ?[]const u8) []const u8 {
    const effort = value orelse return "默认";
    const names = .{
        .{ "none", "关闭" },
        .{ "minimal", "最低" },
        .{ "low", "低" },
        .{ "medium", "中" },
        .{ "high", "高" },
        .{ "xhigh", "极高" },
        .{ "max", "最高" },
        .{ "auto", "自动" },
    };
    inline for (names) |pair| if (eql(u8, effort, pair[0])) return pair[1];
    return effort;
}

const Query = struct {
    text: []const u8,
    effort: ?[]const u8 = null,

    fn parse(raw: []const u8) Query {
        const text = std.mem.trim(u8, raw, whitespace);
        if (std.mem.findLastAny(u8, text, whitespace)) |split| {
            const suffix = text[split + 1 ..];
            const known = [_][]const u8{ "off", "minimal", "low", "medium", "high", "xhigh", "max", "auto" };
            for (known) |id| if (std.ascii.eqlIgnoreCase(id, suffix)) return .{
                .text = std.mem.trimEnd(u8, text[0..split], whitespace),
                .effort = if (eql(u8, id, "off")) "none" else id,
            };
        }
        return .{ .text = text };
    }

    fn choice(q: Query, model: panel.Model, current: ?panel.Choice) panel.Choice {
        const preferred = q.effort orelse (if (current) |item| item.effort else null);
        for (model.efforts) |effort| {
            if (preferred != null and eql(u8, preferred.?, effort))
                return .{ .model = model.key, .effort = effort };
        }
        return .{ .model = model.key };
    }

    fn score(q: Query, c: *ui.Context, model: panel.Model) ?usize {
        if (q.effort) |effort| if (!hasEffort(model, effort)) return null;
        if (q.text.len == 0) return 0;
        const text = c.print("{s} {s} {s}", .{ model.label, model.provider_name, model.detail });
        if (std.ascii.findIgnoreCase(text, q.text)) |at| return at;
        var parts = std.mem.tokenizeAny(u8, q.text, whitespace);
        while (parts.next()) |part| {
            if (std.ascii.findIgnoreCase(text, part) == null) break;
        } else return 500;
        var rank: usize = 1000;
        var rest = text;
        var chars = (std.unicode.Utf8View.init(q.text) catch return null).iterator();
        while (chars.nextCodepointSlice()) |char| {
            if (char.len == 1 and std.ascii.isWhitespace(char[0])) continue;
            const at = std.ascii.findIgnoreCase(rest, char) orelse return null;
            rank += at;
            rest = rest[at + char.len ..];
        }
        return rank;
    }
};

const Match = struct {
    index: usize,
    group: usize,
    score: usize,

    fn less(_: void, a: Match, b: Match) bool {
        if (a.group != b.group) return a.group < b.group;
        if (a.score != b.score) return a.score < b.score;
        return a.index < b.index;
    }
};

fn matches(c: *ui.Context, models: []const panel.Model, query: Query) []const Match {
    const a = c.alloc();
    var groups: std.StringHashMapUnmanaged(usize) = .empty;
    var hits: std.ArrayList(Match) = .empty;
    for (models, 0..) |model, i| {
        const score = query.score(c, model) orelse continue;
        const group = groups.getOrPut(a, model.provider_id) catch break;
        if (!group.found_existing) group.value_ptr.* = i;
        hits.append(a, .{ .index = i, .group = group.value_ptr.*, .score = score }) catch break;
    }
    std.mem.sortUnstable(Match, hits.items, {}, Match.less);
    return hits.items;
}

pub fn draw(
    p: *Picker,
    c: *ui.Context,
    r: control.Roles,
    snap: panel.Snapshot,
    width: f32,
    anchor_y: f32,
) ?panel.Intent {
    p.allocator = c.gpa;
    const current = if (snap.choice) |choice| find(snap.models, choice.model) else null;
    const current_id = if (current) |model| std.hash.Wyhash.hash(0, model.key) else null;
    if (current_id != p.current) {
        p.current = current_id;
        if (current) |model| p.expanded.put(c.gpa, providerKey(model), {}) catch {
            // An allocation failure does not change selection; the user may retry expanding.
        };
    }
    const field = searchField(p, c, r);
    if (field.changed) {
        p.highlight = 0;
        p.search_folded.clearRetainingCapacity();
    }
    const query = Query.parse(control.preview(p.query.text(), 256));
    const found = matches(c, snap.models, query);
    const searching = query.text.len != 0;
    const keyboard = field.focused and !control.composing(c, &p.query);
    const nav = if (keyboard) navigation(c, field.submitted) else null;
    if (nav != null) c.input.key = null;
    const list_max = std.math.clamp(anchor_y - (if (current != null and current.?.efforts.len != 0)
        @as(f32, 170)
    else
        92), 48, 248);
    const list = ui.scrollBox(c, .{
        .width = .fill,
        .max_height = list_max,
        .padding = .xy(4, 0),
        .gap = 2,
    }, "model-results");
    var action = results(p, c, r, snap, found, query, searching, keyboard, nav, list);
    if (field.changed or p.reset_scroll) {
        p.reset_scroll = false;
        ui.setScrollOffset(c, list, .y, 0);
    }
    c.end();
    if (current) |model| if (model.efforts.len != 0) {
        if (rail.draw(c, r, model, snap.choice.?.effort, width - 2)) |effort|
            action = .{ .choose = .{ .model = model.key, .effort = effort } };
    };
    if (snap.model_refresh_notice.len != 0) {
        const notice = ui.div(c).row().wFull().px(8).h(18).itemsCenter().clip();
        control.line(c, snap.model_refresh_notice, if (snap.model_refresh_trace != null) r.danger else r.text_muted, 11);
        notice.end();
    }
    if (snap.model_refresh_trace != null and control.button(c, r, "copy-model-trace", "复制诊断 ID", "复制目录刷新诊断 ID", .{
        .variant = .link,
        .size = .xs,
    }).clicked) action = .copy_model_refresh_trace;
    return footer(c, r, snap, current) orelse action;
}

fn searchField(p: *Picker, c: *ui.Context, r: control.Roles) ui.TextFieldResult {
    const row = ui.div(c).row().itemsCenter().wFull().px(8).h(26).gap(4).clip();
    defer row.end();
    icons.draw(c, .search, 12, r.text_default);
    const fill = ui.div(c).column().grow().minW(0);
    defer fill.end();
    ui.key(c, "model-search");
    const placeholder = "搜索模型…（可附加等级：opus high）";
    return ui.textField(c, &p.query, .{ .placeholder = placeholder, .width = .fill, .bare = true, .size = 12 });
}

fn navigation(c: *ui.Context, submitted: bool) ?Navigation {
    if (c.input.alt or c.input.ctrl or c.input.cmd or c.input.shift) return null;
    if (submitted) return .enter;
    const key = c.input.key orelse return null;
    return switch (key) {
        .up => .up,
        .down => .down,
        .enter => .enter,
        else => null,
    };
}

fn providerKey(model: panel.Model) u64 {
    return std.hash.Wyhash.hash(0, model.provider_id);
}

fn groupsEnd(items: []const Match, start: usize) usize {
    var end = start + 1;
    while (end < items.len and items[end].group == items[start].group) end += 1;
    return end;
}

fn expanded(p: *const Picker, model: panel.Model, searching: bool) bool {
    return if (searching) !p.search_folded.contains(providerKey(model)) else p.expanded.contains(providerKey(model));
}

fn results(
    p: *Picker,
    c: *ui.Context,
    r: control.Roles,
    snap: panel.Snapshot,
    found: []const Match,
    query: Query,
    searching: bool,
    keyboard: bool,
    nav: ?Navigation,
    list: u64,
) ?panel.Intent {
    const max_rows = 160;
    var count: usize = 0;
    var i: usize = 0;
    while (i < found.len) {
        const end = groupsEnd(found, i);
        if (expanded(p, snap.models[found[i].group], searching)) count += end - i;
        i = end;
    }
    const truncated = count > max_rows;
    count = @min(count, max_rows);
    if (count != 0) {
        p.highlight = @min(p.highlight, count - 1);
        if (nav == .down) p.highlight = (p.highlight + 1) % count;
        if (nav == .up) p.highlight = (p.highlight + count - 1) % count;
    }
    var action: ?panel.Intent = null;
    var row: usize = 0;
    i = 0;
    while (i < found.len) {
        const end = groupsEnd(found, i);
        const provider = snap.models[found[i].group];
        const is_open = expanded(p, provider, searching);
        ui.key(c, provider.provider_id);
        const group = ui.div(c).column().wFull().gap(2).clip();
        defer group.end();
        var has_key = false;
        for (found[i..end]) |item| has_key = has_key or snap.models[item.index].has_key;
        if (groupHeader(c, r, provider, end - i, has_key, is_open)) {
            const set = if (searching) &p.search_folded else &p.expanded;
            if (!set.remove(providerKey(provider))) set.put(c.gpa, providerKey(provider), {}) catch {
                // Retain the previous fold state if a new entry cannot be allocated.
            };
            p.highlight = 0;
            c.changed = true;
        }
        if (is_open) {
            const body = ui.div(c).column().wFull().pl(20).gap(2);
            defer body.end();
            for (found[i..end]) |item| {
                if (row >= max_rows) break;
                const model = snap.models[item.index];
                const selected = if (snap.choice) |choice| eql(u8, choice.model, model.key) else false;
                const highlighted = keyboard and row == p.highlight and (searching or nav == .up or nav == .down);
                const hit = modelRow(c, r, model, selected, highlighted);
                if ((nav == .up or nav == .down) and row == p.highlight) reveal(c, list, hit.rect);
                if (hit.clicked or (nav == .enter and row == p.highlight))
                    action = .{ .choose = query.choice(model, snap.choice) };
                row += 1;
            }
        }
        i = end;
    }
    if (truncated) control.label(c, "仅显示前 160 项，请缩小搜索范围。", r.text_muted);
    if (found.len == 0) {
        const empty = ui.div(c).column().wFull().p(8);
        control.line(c, if (searching) "没有匹配的模型" else "没有可用模型，请先配置服务商", r.text_muted, 12);
        if (snap.models.len == 0 and control.button(c, r, "open-settings", "模型设置", "", .{ .variant = .ghost, .size = .xs }).clicked)
            action = .open_settings;
        empty.end();
    }
    return action;
}

fn reveal(c: *ui.Context, list: u64, rect: ?ui.Rect) void {
    const item = rect orelse return;
    const area = c.rects.get(list) orelse return;
    const offset = ui.scrollOffset(c, list, .y);
    if (item.y < area.y) {
        ui.setScrollOffset(c, list, .y, offset + item.y - area.y);
    } else if (item.y + item.h > area.y + area.h) {
        ui.setScrollOffset(c, list, .y, offset + item.y + item.h - area.y - area.h);
    }
}

fn groupHeader(c: *ui.Context, r: control.Roles, model: panel.Model, count: usize, has_key: bool, open: bool) bool {
    ui.key(c, "provider");
    const row = ui.div(c).row().wFull().itemsCenter().px(4).h(23).gap(5).rounded(4).clip();
    defer row.end();
    const hit = interact(c, r, row.index, false);
    const name = if (model.provider_name.len == 0) "模型" else model.provider_name;
    ui.access.describe(c, row.index, .{ .label = name, .selected = open });
    if (model.provider_initial.len != 0) control.line(c, model.provider_initial, r.text_muted, 11);
    const title = ui.div(c).column().grow().minW(0).clip();
    control.line(c, name, r.text_default, 12);
    title.end();
    const subtitle = c.print("{s}{s}{s} {d}", .{
        if (has_key) "API 密钥" else "",
        if (has_key and model.route_name.len != 0) " · " else "",
        control.short(c, model.route_name, 48),
        count,
    });
    const meta = ui.div(c).column().maxW(150).clip();
    control.line(c, subtitle, r.text_muted, 11);
    meta.end();
    icons.draw(c, if (open) .chevron_down else .chevron_right, 12, r.text_muted);
    return hit.clicked;
}

fn modelRow(c: *ui.Context, r: control.Roles, model: panel.Model, selected: bool, highlighted: bool) ui.Interaction {
    ui.key(c, model.key);
    const row = ui.div(c).row().wFull().itemsCenter().px(8).h(36).gap(4).rounded(4).clip();
    defer row.end();
    const hit = interact(c, r, row.index, selected or highlighted);
    ui.access.describe(c, row.index, .{ .label = model.label, .selected = selected, .hint = model.provider_name });
    const body = ui.div(c).column().grow().minW(0).clip();
    control.line(c, model.label, r.text_default, 12);
    const detail = ui.div(c).row().itemsCenter().wFull().gap(3).clip();
    if (model.has_key) icons.draw(c, .key, 12, r.text_muted);
    const text = ui.div(c).column().grow().minW(0).clip();
    control.line(c, model.detail, r.text_muted, 11);
    text.end();
    detail.end();
    body.end();
    if (selected) icons.draw(c, .check, 14, r.accent);
    return hit;
}

fn interact(c: *ui.Context, r: control.Roles, index: u32, selected: bool) ui.Interaction {
    const hit = c.interact(index, .{ .focusable = true });
    const node = c.node(index);
    if (hit.hovered or selected) node.style.background = if (selected) r.border_strong else r.control_hover;
    if (hit.focused) node.style.border = r.accent;
    if (hit.clicked) c.changed = true;
    return hit;
}

fn footer(c: *ui.Context, r: control.Roles, snap: panel.Snapshot, current: ?panel.Model) ?panel.Intent {
    _ = ui.div(c).wFull().h(1).bg(r.border_muted).end();
    const row = ui.div(c).row().wFull().itemsCenter().gap(2).p(4);
    defer row.end();
    const selected = if (current != null and valid(snap.models, snap.choice)) snap.choice else null;
    var action: ?panel.Intent = null;
    const default_disabled = if (selected) |pair| same(pair, snap.default_choice) else true;
    if (icons.button(c, r, "set-default", "设为默认", .pin, false, default_disabled).clicked)
        action = .{ .set_default = selected.? };
    const reset_disabled = current == null or !hasEffort(current.?, "none");
    if (icons.button(c, r, "reset-effort", "重置为 off", .refresh, false, reset_disabled).clicked)
        action = .{ .choose = .{ .model = current.?.key, .effort = "none" } };
    ui.spacer(c);
    const refresh = if (snap.model_refreshing) "更新中…" else "刷新";
    if (icons.button(c, r, "refresh", refresh, .refresh, true, snap.model_refreshing).clicked)
        action = .{ .refresh_models = true };
    return action;
}
