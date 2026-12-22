//! Passive Mermaid flowcharts. The host owns source, arena, measurements and painting.
//! Adapted from zigui/app/autocode/shell/editor; no UI or application dependencies.
pub const mermaid = @import("mermaid.zig");
pub const layout = @import("layout.zig");

test {
    _ = @import("mermaid_test.zig");
    _ = @import("layout_test.zig");
}
