//! Current-user Windows DPAPI. No plaintext fallback or diagnostics.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const Error = Allocator.Error || error{ Unsupported, InvalidInput, SecretUnavailable };

/// Owns the decrypted bytes. Do not copy. Borrow only for the current operation.
pub const Secret = opaque {
    pub fn borrow(secret: *const Secret) []const u8 {
        const owned: *const Owned = @ptrCast(@alignCast(secret));
        return owned.bytes;
    }

    pub fn deinit(secret: *Secret) void {
        const owned: *Owned = @ptrCast(@alignCast(secret));
        const allocator = owned.allocator;
        std.crypto.secureZero(u8, owned.bytes);
        allocator.free(owned.bytes);
        allocator.destroy(owned);
    }
};

const Owned = struct { allocator: Allocator, bytes: []u8 };

/// Returns owned ciphertext. The caller is responsible for clearing its input.
pub fn seal(allocator: Allocator, input: []const u8) Error![]u8 {
    return transform(allocator, input, false);
}

pub fn open(allocator: Allocator, ciphertext: []const u8) Error!*Secret {
    const bytes = try transform(allocator, ciphertext, true);
    errdefer {
        std.crypto.secureZero(u8, bytes);
        allocator.free(bytes);
    }
    const owned = try allocator.create(Owned);
    owned.* = .{ .allocator = allocator, .bytes = bytes };
    return @ptrCast(owned);
}

const Blob = extern struct { len: u32, data: ?[*]u8 };
const ui_forbidden: u32 = 1;
extern "crypt32" fn CryptProtectData(
    *const Blob,
    ?[*:0]const u16,
    ?*const Blob,
    ?*anyopaque,
    ?*anyopaque,
    u32,
    *Blob,
) callconv(.winapi) i32;
extern "crypt32" fn CryptUnprotectData(
    *const Blob,
    ?*?[*:0]u16,
    ?*const Blob,
    ?*anyopaque,
    ?*anyopaque,
    u32,
    *Blob,
) callconv(.winapi) i32;
extern "kernel32" fn LocalFree(?*anyopaque) callconv(.winapi) ?*anyopaque;

fn transform(allocator: Allocator, input: []const u8, decrypt: bool) Error![]u8 {
    if (builtin.os.tag != .windows) return error.Unsupported;
    if (input.len == 0 or input.len > std.math.maxInt(u32)) return error.InvalidInput;
    // DPAPI's input structure has a mutable pointer, but the API only reads it.
    const src: Blob = .{ .len = @intCast(input.len), .data = @constCast(input.ptr) };
    var dst: Blob = .{ .len = 0, .data = null };
    const success = if (decrypt)
        CryptUnprotectData(&src, null, null, null, null, ui_forbidden, &dst)
    else
        CryptProtectData(&src, null, null, null, null, ui_forbidden, &dst);
    defer if (dst.data) |data| {
        if (decrypt) std.crypto.secureZero(u8, data[0..dst.len]);
        _ = LocalFree(data);
    };
    if (success == 0 or dst.len == 0) return error.SecretUnavailable;
    const data = dst.data orelse return error.SecretUnavailable;
    return allocator.dupe(u8, data[0..dst.len]);
}
