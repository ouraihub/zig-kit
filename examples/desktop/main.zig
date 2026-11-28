const std = @import("std");
const design = @import("zig_kit_design");
const native = design.native;
const ui = native.ui;

const Example = struct {
    preset: design.theme.Preset = .light,

    fn view(e: *Example, c: *ui.Context) void {
        const roles = e.preset.roles();
        c.theme_chosen = roles.native();
        c.theme = roles.native();
        const panel = ui.div(c).column().sizeFull().p(design.tokens.space.lg)
            .gap(design.tokens.space.md).bg(roles.workspace_bg);
        defer panel.end();
        design.pageHeading(c, roles, "Kit 外观示例", "使用统一主题和设置行的独立窗口。");
        const row = design.settingsRow(c, roles, "主题");
        defer row.end();
        const next = if (e.preset == .light) "切换暖纸" else "切换浅色";
        if (ui.button(c, next, .{}).clicked) {
            e.preset = if (e.preset == .light) .warm_light else .light;
            c.changed = true;
        }
    }
};

pub fn main(init: std.process.Init) !void {
    var example: Example = .{};
    const app = try native.App.create(init, .{ .name = "Zig Kit Desktop Example" });
    defer app.destroy();
    _ = try app.newWindow(.{
        .title = "Zig Kit · 外观示例",
        .width = 400,
        .height = 260,
        .content = .{ .view = .init(&example, Example.view) },
    });
    try app.run();
}
