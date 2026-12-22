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

test {
    _ = @import("document_tests.zig");
    _ = inline_formula;
    _ = @import("delta_tests.zig");
}
