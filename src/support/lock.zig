//! Hold an OS file lock for the lifetime of a data directory writer.
const std = @import("std");

pub const FileLock = struct {
    file: ?std.Io.File,

    /// The caller owns `dir`. Closing this value releases the lock, not the file name.
    pub fn acquire(io: std.Io, dir: std.Io.Dir, name: []const u8) std.Io.File.OpenError!FileLock {
        const file = try dir.createFile(io, name, .{
            .truncate = false,
            .lock = .exclusive,
            .lock_nonblocking = true,
        });
        return .{ .file = file };
    }

    pub fn deinit(lock: *FileLock, io: std.Io) void {
        const file = lock.file orelse return;
        lock.file = null;
        file.close(io);
    }
};
