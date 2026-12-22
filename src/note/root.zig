//! Pure Zig text transactions shared by native note editors.
const document = @import("document.zig");
pub const Document = document.Document;
pub const Identity = document.Identity;
pub const Target = document.Target;
pub const Selection = document.Selection;
pub const position = @import("position.zig");
pub const Range = position.Range;
pub const delta = @import("delta.zig").delta;
pub const Delta = @import("delta.zig").Delta;
pub const inline_formula = @import("inline_formula.zig");
pub const Mode = enum { edit, split, preview };
pub const formula_block = @import("markdown/formula_edit.zig");
pub const markdown = struct {
    pub const blocks = @import("markdown/markdown_blocks.zig");
    pub const inline_markup = @import("markdown/markdown_inline.zig");
    pub const table = @import("markdown/markdown_table.zig");
    pub const paragraph_actions = @import("markdown/paragraph_actions.zig");
    pub const table_actions = @import("markdown/table_actions.zig");
    pub const diagram_edit = @import("markdown/diagram_edit.zig");
};

test {
    _ = @import("document_tests.zig");
    _ = inline_formula;
    _ = @import("delta_tests.zig");
    _ = @import("markdown/paragraph_tests.zig");
    _ = markdown.table_actions;
}
