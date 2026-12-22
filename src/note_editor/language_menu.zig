//! Language picker anchored to the active Markdown code fence.
const std = @import("std");
const ui = @import("zig_kit_design").native.ui;
const Editor = @import("state.zig").Editor;
const Palette = @import("zig_kit_design").yoru.Palette;
const live = @import("document.zig");
const Range = @import("position.zig").Range;

const languages = [_][]const u8{
    "1c",            "abnf",       "accesslog",   "actionscript", "ada",        "apache",         "apex",       "apl",          "applescript",  "arduino",
    "armasm",        "asciidoc",   "aspectj",     "autohotkey",   "autoit",     "awk",            "bash",       "basic",        "bnf",          "c",
    "csharp",        "cpp",        "cal",         "capnproto",    "ceylon",     "clean",          "clojure",    "clojure-repl", "cmake",        "cobol",
    "coffeescript",  "coq",        "cos",         "crmsh",        "crystal",    "csp",            "css",        "d",            "dart",         "delphi",
    "diff",          "django",     "dns",         "dockerfile",   "dos",        "dsconfig",       "dts",        "dust",         "ebnf",         "elixir",
    "elm",           "erb",        "erlang",      "erlang-repl",  "excel",      "fix",            "flix",       "fortran",      "fsharp",       "gams",
    "gauss",         "gcode",      "gherkin",     "glsl",         "gml",        "go",             "golo",       "gradle",       "graphql",      "groovy",
    "haml",          "handlebars", "haskell",     "haxe",         "hsp",        "html",           "http",       "hy",           "inform7",      "ini",
    "irpf90",        "isbl",       "java",        "javascript",   "jboss-cli",  "json",           "julia",      "julia-repl",   "kotlin",       "lasso",
    "latex",         "ldif",       "leaf",        "less",         "lisp",       "livecodeserver", "livescript", "llvm",         "ls",           "lua",
    "makefile",      "markdown",   "mathematica", "matlab",       "maxima",     "mel",            "mercury",    "mipsasm",      "mizar",        "mojolicious",
    "monkey",        "moonscript", "n1ql",        "nginx",        "nim",        "nix",            "node-repl",  "nsis",         "objectivec",   "ocaml",
    "openscad",      "oxygene",    "parser3",     "perl",         "pf",         "pgsql",          "php",        "php-template", "plaintext",    "pony",
    "powershell",    "processing", "profile",     "prolog",       "properties", "protobuf",       "puppet",     "purebasic",    "python",       "python-repl",
    "q",             "qml",        "r",           "reasonml",     "rib",        "roboconf",       "routeros",   "rsl",          "ruby",         "ruleslanguage",
    "rust",          "sas",        "scala",       "scheme",       "scilab",     "scss",           "shell",      "smali",        "smalltalk",    "sml",
    "sqf",           "sql",        "stan",        "stata",        "step21",     "stylus",         "subunit",    "swift",        "taggerscript", "tap",
    "tcl",           "terraform",  "tex",         "thrift",       "tp",         "twig",           "typescript", "vala",         "vbnet",        "vbscript",
    "vbscript-html", "verilog",    "vhdl",        "vim",          "x86asm",     "xl",             "xml",        "xquery",       "yaml",         "zephir",
};

pub const State = struct {
    open: bool = false,
    anchor: ui.Rect = .{},
    panel: ui.Rect = .{},
    fence: usize = 0,
    tab: u64 = 0,
    revision: u64 = 0,
    query: ui.TextBuffer = .{},

    pub fn deinit(s: *State) void {
        s.query.deinit();
        s.* = .{};
    }
};

pub fn matches(query: []const u8, language: []const u8) bool {
    if (query.len > language.len) return false;
    return std.ascii.eqlIgnoreCase(query, language[0..query.len]);
}

pub fn open(a: *Editor, c: *ui.Context, fence: usize, rect: ui.Rect) void {
    a.language_menu.open = true;
    a.language_menu.anchor = rect;
    a.language_menu.panel = .{};
    a.language_menu.fence = fence;
    a.language_menu.tab = a.key();
    a.language_menu.revision = a.target().revision;
    a.language_menu.query.clear();
    a.language_menu.query.focus();
    c.focus = a.language_menu.query.last_id;
    c.changed = true;
}

fn marker(source: []const u8, at: usize) ?Range {
    const start = if (std.mem.lastIndexOfScalar(u8, source[0..at], '\n')) |n| n + 1 else 0;
    const line_end = at + (std.mem.indexOfScalar(u8, source[at..], '\n') orelse source.len - at);
    const line = std.mem.trimEnd(u8, source[start..line_end], "\r");
    const indent = line.len - std.mem.trimStart(u8, line, " \t").len;
    const rest = line[indent..];
    if (!std.mem.startsWith(u8, rest, "```") and !std.mem.startsWith(u8, rest, "~~~")) return null;
    const run = rest[0];
    const count = std.mem.trimStart(u8, rest, &.{run}).len;
    const run_len = rest.len - count;
    if (run_len < 3 or at != start + indent + run_len) return null;
    const lang_start = start + indent + run_len;
    var lang_end = line_end;
    if (std.mem.indexOfAny(u8, source[lang_start..line_end], " \t")) |space| lang_end = lang_start + space;
    return .{ .start = lang_start, .end = lang_end };
}

pub fn choose(a: *Editor, language: []const u8) !bool {
    const s = &a.language_menu;
    if (!s.open or a.key() != s.tab or a.target().revision != s.revision or a.live.composing) return false;
    const source = a.text();
    const range = marker(source, s.fence) orelse return false;
    try live.applySource(a, range.start, range.end, language, range.start + language.len);
    s.open = false;
    return true;
}

fn dismiss(a: *Editor, c: *ui.Context) void {
    a.language_menu.open = false;
    if (a.editing and a.mode == .preview) {
        a.live.field.focus();
        c.focus = a.live.field.last_id;
    }
    c.changed = true;
}

pub fn draw(a: *Editor, c: *ui.Context, p: *const Palette) void {
    const s = &a.language_menu;
    if (!s.open) return;
    if (c.input.key == .escape) {
        c.input.key = null;
        dismiss(a, c);
        return;
    }
    if (c.input.pressed and !s.anchor.contains(c.input.mouse) and !s.panel.contains(c.input.mouse)) {
        dismiss(a, c);
        return;
    }
    const width: f32 = 190;
    const height: f32 = @min(230, c.size.h - 20);
    const x = std.math.clamp(s.anchor.x + s.anchor.w - width, 5, c.size.w - width - 5);
    const y = @min(s.anchor.y + s.anchor.h + 4, c.size.h - height - 5);
    ui.key(c, "code-language-menu");
    const panel = ui.div(c).fixed().offset(x, y).layer(23).size(width, height)
        .column().rounded(9).bg(p.paper_raised).border(p.hairline).occlude()
        .shadow(.{ .color = p.shadow.alpha(0.25), .y = 7, .blur = 18 });
    defer panel.end();
    s.panel = .{ .x = x, .y = y, .w = width, .h = height };
    ui.key(c, "code-language-filter");
    _ = ui.textField(c, &s.query, .{ .placeholder = "搜索语言…", .width = .fill, .size = 12 });
    const list = ui.div(c).column().wFull().grow().scrollY();
    defer list.end();
    for (languages) |language| {
        if (!matches(s.query.text(), language)) continue;
        ui.key(c, language);
        const row = ui.div(c).row().wFull().h(28).px(10).itemsCenter().control().rounded(5);
        defer row.end();
        const hit = row.interaction();
        ui.access.describe(c, row.index, .{ .role = .button, .label = language });
        if (hit.hovered) _ = row.bg(p.accent_soft);
        ui.text(c, language, .{ .size = 12, .color = p.ink });
        if (hit.clicked) {
            _ = choose(a, language) catch false;
            dismiss(a, c);
            return;
        }
    }
}

test "language query filters names case insensitively" {
    try std.testing.expect(matches("py", "python"));
    try std.testing.expect(matches("PY", "python"));
    try std.testing.expect(!matches("js", "python"));
}

test "language selection replaces only the fenced language and can undo" {
    const note = @import("zig_kit_note");
    var doc = try note.Document.init(std.testing.allocator, .{ .id = 1, .generation = 1 }, "```\nconst x = 1;\n```\n");
    defer doc.deinit();
    var a: Editor = .{};
    defer a.deinit();
    a.bind(&doc);
    a.mode = .preview;
    a.live.activate(3);
    a.language_menu.open = true;
    a.language_menu.fence = 3;
    a.language_menu.tab = a.key();
    a.language_menu.revision = a.target().revision;
    try std.testing.expect(try choose(&a, "javascript"));
    try std.testing.expectEqualStrings("```javascript\nconst x = 1;\n```\n", a.text());
    _ = doc.undo() orelse return error.ExpectedUndo;
    try std.testing.expectEqualStrings("```\nconst x = 1;\n```\n", doc.text());
}
