const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const note = b.addModule("zig_kit_note", .{
        .root_source_file = b.path("src/note/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const note_tests = b.addRunArtifact(b.addTest(.{ .root_module = note }));
    b.step("test-note", "Test shared note transactions without UI").dependOn(&note_tests.step);
    const math = b.addModule("zig_kit_math", .{
        .root_source_file = b.path("src/math/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const diagram = b.addModule("zig_kit_diagram", .{
        .root_source_file = b.path("src/diagram/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const diagram_tests = b.addRunArtifact(b.addTest(.{ .root_module = diagram }));
    b.step("test-diagram", "Test passive Mermaid parsing and flowchart geometry")
        .dependOn(&diagram_tests.step);
    const activity = b.createModule(.{
        .root_source_file = b.path("src/ai/activity.zig"),
        .target = target,
        .optimize = optimize,
    });
    const presets = b.addModule("zig_kit_provider_presets", .{
        .root_source_file = b.path("src/ai/provider_presets.zig"),
        .target = target,
        .optimize = optimize,
    });
    const reference = b.addModule("zig_kit_model_reference", .{
        .root_source_file = b.path("src/ai/model_reference.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zig_kit_provider_presets", .module = presets }},
    });
    const default_curl_cache = if (b.pkg_hash.len == 0) ".zig-cache/curl" else "../zig-kit/.zig-cache/curl";
    const curl_cache_relative = b.graph.environ_map.get("ZIG_KIT_CURL_CACHE") orelse default_curl_cache;
    const curl_cache = std.fs.path.resolve(b.allocator, &.{curl_cache_relative}) catch @panic("out of memory");
    const design_enabled = b.option(bool, "design", "Enable NanoUI design and desktop example");
    if (design_enabled orelse true) addDesign(b, target, optimize, activity, math, note, diagram);

    const support = b.addModule("zig_kit_support", .{
        .root_source_file = b.path("src/support/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const support_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests/support.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zig_kit_support", .module = support }},
    }) });
    const test_step = b.step("test", "Test platform support, model presets, math and diagrams");
    test_step.dependOn(&diagram_tests.step);
    test_step.dependOn(&note_tests.step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = math })).step);
    test_step.dependOn(&b.addRunArtifact(support_tests).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = presets })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = reference })).step);

    const transport_test = b.step("test-transport", "Test Schannel and DNS on local loopback");
    if (b.option(bool, "transport", "Enable static Schannel and c-ares") orelse false) {
        addTransport(b, target, optimize, support, presets, activity, transport_test, curl_cache);
    } else {
        const unavailable = b.addFail("Run scripts\\build-curl.bat, then add -Dtransport");
        transport_test.dependOn(&unavailable.step);
    }
}

fn addDesign(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    activity: *std.Build.Module,
    math: *std.Build.Module,
    note: *std.Build.Module,
    diagram: *std.Build.Module,
) void {
    const dependency = b.lazyDependency("nanoui", .{
        .target = target,
        .optimize = optimize,
    }) orelse return;
    const nanoui = dependency.module("nanoui");
    _ = b.addModule("zig_kit_testing", .{
        .root_source_file = b.path("src/testing/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "nanoui", .module = nanoui }},
    });
    const design = b.addModule("zig_kit_design", .{
        .root_source_file = b.path("src/design/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "nanoui", .module = nanoui },
            .{ .name = "zig_kit_math", .module = math },
        },
    });
    const note_editor = b.addModule("zig_kit_note_editor", .{
        .root_source_file = b.path("src/note_editor/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zig_kit_note", .module = note },
            .{ .name = "zig_kit_design", .module = design },
            .{ .name = "zig_kit_math", .module = math },
            .{ .name = "zig_kit_diagram", .module = diagram },
        },
    });
    if (target.result.os.tag == .windows) note_editor.linkSystemLibrary("imm32", .{});
    b.step("test-note-editor", "Test embedded note editor behavior")
        .dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = note_editor })).step);
    const ai_ui = b.addModule("zig_kit_ai_ui", .{
        .root_source_file = b.path("src/ai_ui/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zig_kit_design", .module = design },
            .{ .name = "zig_kit_activity", .module = activity },
        },
    });
    b.step("test-chat-ui", "Verify offscreen chat panel interactions")
        .dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = ai_ui })).step);
    const example = b.addExecutable(.{
        .name = "zig-kit-desktop-example",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/desktop/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zig_kit_design", .module = design }},
        }),
    });
    if (target.result.os.tag == .windows) example.subsystem = .windows;
    const examples = b.step("examples", "Install the independent desktop example and its license notices");
    examples.dependOn(&b.addInstallArtifact(example, .{}).step);
    examples.dependOn(&b.addInstallFile(dependency.path("LICENSE"), "licenses/LICENSE-NanoUI").step);
    const run_example = b.addRunArtifact(example);
    run_example.addPassthruArgs();
    b.step("run-desktop-example", "Run the independent desktop example")
        .dependOn(&run_example.step);
}

fn addTransport(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    support: *std.Build.Module,
    presets: *std.Build.Module,
    activity: *std.Build.Module,
    test_step: *std.Build.Step,
    curl_cache: []const u8,
) void {
    if (target.result.os.tag != .windows or target.result.cpu.arch != .x86_64 or
        target.result.abi != .gnu)
    {
        test_step.dependOn(&b.addFail("Schannel transport requires x86_64-windows-gnu").step);
        return;
    }
    const curl_header = std.fs.path.resolve(b.allocator, &.{ curl_cache, "curl-8.23.0/include/curl/curl.h" }) catch @panic("out of memory");
    const curl = b.addTranslateC(.{
        .root_source_file = .{ .cwd_relative = curl_header },
        .target = target,
        .optimize = optimize,
    });
    curl.defineCMacro("CURL_STATICLIB", null);
    curl.defineCMacro("CURL_DISABLE_TYPECHECK", null);
    const options: std.Build.Module.CreateOptions = .{
        .root_source_file = b.path("src/ai/http.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "curl", .module = curl.createModule() }},
    };
    const http = b.addModule("zig_kit_http", options);
    configureTransport(b, http, false, curl_cache);
    const ai = b.addModule("zig_kit_ai", .{
        .root_source_file = b.path("src/ai/chat_wire.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zig_kit_http", .module = http },
            .{ .name = "zig_kit_provider_presets", .module = presets },
            .{ .name = "zig_kit_activity", .module = activity },
        },
    });
    b.step("test-chat", "Verify chat wire formats and stream boundaries")
        .dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = ai })).step);
    _ = b.addModule("zig_kit_model_discovery", .{
        .root_source_file = b.path("src/ai/model_discovery.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zig_kit_http", .module = http },
            .{ .name = "zig_kit_provider_presets", .module = presets },
        },
    });
    const search = b.addModule("zig_kit_search", .{
        .root_source_file = b.path("src/ai/search.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zig_kit_http", .module = http }},
    });
    b.step("test-search", "Test search request and response contracts")
        .dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = search })).step);
    const probe_transport = b.createModule(options);
    configureTransport(b, probe_transport, true, curl_cache);

    const probe = b.addExecutable(.{
        .name = "http-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/http_probe.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zig_kit_http", .module = probe_transport },
                .{ .name = "zig_kit_support", .module = support },
            },
        }),
    });
    const run = b.addSystemCommand(&.{"python"});
    run.addFileArg(b.path("tests/http_loopback.py"));
    run.addArtifactArg(probe);
    test_step.dependOn(&run.step);
}

fn configureTransport(b: *std.Build, module: *std.Build.Module, dns_fixture: bool, curl_cache: []const u8) void {
    const options = b.addOptions();
    options.addOption(bool, "dns_fixture", dns_fixture);
    module.addOptions("http_options", options);
    const libcurl = std.fs.path.resolve(b.allocator, &.{ curl_cache, "build-cares-1.34.9/lib/libcurl.a" }) catch @panic("out of memory");
    const libcares = std.fs.path.resolve(b.allocator, &.{ curl_cache, "c-ares-1.34.9-install/lib/libcares.a" }) catch @panic("out of memory");
    module.addObjectFile(.{ .cwd_relative = libcurl });
    module.addObjectFile(.{ .cwd_relative = libcares });
    // c-ares also needs ws2_32, advapi32 and iphlpapi; static archives carry no link interface.
    for ([_][]const u8{ "bcrypt", "advapi32", "crypt32", "secur32", "ws2_32", "iphlpapi" }) |lib|
        module.linkSystemLibrary(lib, .{});
}
