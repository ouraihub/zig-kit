//! Logical points and typography for native desktop components.
const ui = @import("nanoui").ui;

pub const space = struct {
    pub const xxs: f32 = 4;
    pub const xs: f32 = 8;
    pub const sm: f32 = 12;
    pub const md: f32 = 16;
    pub const lg: f32 = 24;
};

pub const layout = struct {
    pub const title_bar: f32 = 40;
    pub const settings_title_bar: f32 = 36;
    pub const activity_item: f32 = 40;
    pub const border: f32 = 1;
    pub const settings_sidebar: f32 = 186;
    pub const settings_link: f32 = 96;
    pub const settings_content: f32 = 760;
};

pub const breakpoint = struct {
    pub const narrow: f32 = 700;
    pub const toolbar_wrap: f32 = 416;
    pub const settings_wide: f32 = 880;
};

pub const control = struct {
    pub const field_height: f32 = 28;
    pub const button_height: f32 = 28;
    pub const list_row_height: f32 = 32;
    pub const provider_row_height: f32 = 36;
    pub const min_hit_size: f32 = 20;
};

pub const radius = struct {
    pub const field: f32 = 4;
    pub const card: f32 = 6;
    pub const dialog: f32 = 8;
};

pub const icon = struct {
    pub const xs: f32 = 12;
    pub const sm: f32 = 14;
    pub const md: f32 = 16;
};

pub const size = struct {
    pub const title_bar = layout.title_bar;
    pub const activity_item = layout.activity_item;
    pub const border = layout.border;
    pub const settings_sidebar = layout.settings_sidebar;
    pub const settings_link = layout.settings_link;
    pub const settings_content = layout.settings_content;
    pub const narrow = breakpoint.narrow;
};

pub const text = struct {
    pub const page_title: ui.TextStyle = .{ .size = 16, .weight = .semibold, .wrap = true };
    pub const section_title: ui.TextStyle = .{ .size = 14, .weight = .semibold, .wrap = true };
    pub const body: ui.TextStyle = .{ .size = 14, .wrap = true };
    pub const body_small: ui.TextStyle = .{ .size = 13, .wrap = true };
    pub const caption: ui.TextStyle = .{ .size = 12, .wrap = true };
    pub const label: ui.TextStyle = .{ .size = 12, .wrap = true };
    pub const mono: ui.TextStyle = .{ .size = 12, .mono = true, .wrap = true };
    pub const heading = page_title;
    pub const metadata = caption;
};
