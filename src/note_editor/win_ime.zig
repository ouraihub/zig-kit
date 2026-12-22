//! Windows IME can show candidates without marking text in the NanoUI field.
const Window = @import("zig_kit_design").native.Window;
const Hwnd = *opaque {};
const Himc = *opaque {};

extern "imm32" fn ImmGetContext(hwnd: Hwnd) callconv(.winapi) ?Himc;
extern "imm32" fn ImmReleaseContext(hwnd: Hwnd, context: Himc) callconv(.winapi) i32;
extern "imm32" fn ImmGetCompositionStringW(context: Himc, index: u32, buffer: ?*anyopaque, size: u32) callconv(.winapi) i32;
extern "imm32" fn ImmGetCandidateListCountW(context: Himc, count: *u32) callconv(.winapi) u32;

pub fn composing(window: *const Window) bool {
    if (window.surface) |surface| {
        if (surface.ime.composing) return true;
    }
    const hwnd: Hwnd = @ptrCast(window.hwnd orelse return false);
    const context = ImmGetContext(hwnd) orelse return false;
    defer _ = ImmReleaseContext(hwnd, context);
    const composition_string = 0x0008;
    const composition_reading = 0x0001;
    if (ImmGetCompositionStringW(context, composition_string, null, 0) > 0 or
        ImmGetCompositionStringW(context, composition_reading, null, 0) > 0) return true;
    var count: u32 = 0;
    return ImmGetCandidateListCountW(context, &count) != 0 and count != 0;
}
