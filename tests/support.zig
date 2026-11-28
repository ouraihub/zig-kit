const std = @import("std");
const builtin = @import("builtin");
const support = @import("zig_kit_support");
const testing = std.testing;

test "an existing file stays intact and excludes another writer until unlocked" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const name = "writer.lock";
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "original" });
    var first = try support.FileLock.acquire(io, tmp.dir, name);
    defer first.deinit(io);
    try testing.expectError(error.WouldBlock, support.FileLock.acquire(io, tmp.dir, name));
    first.deinit(io);

    var again = try support.FileLock.acquire(io, tmp.dir, name);
    again.deinit(io);
    var buf: [8]u8 = undefined;
    const bytes = try tmp.dir.readFile(io, name, &buf);
    try testing.expectEqualStrings("original", bytes);
}

test "DPAPI protects a synthetic credential and rejects damaged ciphertext" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const a = testing.allocator;
    const fixture = "zig-kit synthetic credential";
    const ciphertext = try support.secrets.seal(a, fixture);
    defer a.free(ciphertext);
    try testing.expect(std.mem.indexOf(u8, ciphertext, fixture) == null);
    const secret = try support.secrets.open(a, ciphertext);
    defer secret.deinit();
    try testing.expectEqualStrings(fixture, secret.borrow());
    try testing.expectError(error.SecretUnavailable, support.secrets.open(a, ciphertext[0..1]));
}

test "diagnostics correlate a single terminal record and rotate without losing it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const d = support.diagnostics;
    var log = try d.Logger.init(io, tmp.dir, 1024);
    defer log.deinit();

    var first = try log.begin(.appearance_save);
    try first.finish(&log, .{ .failed = .storage_write_failed });
    try testing.expectError(error.InvalidOperation, first.finish(&log, .completed));
    const trace = first.traceId();
    const original = try tmp.dir.readFileAlloc(io, "app.log", testing.allocator, .limited(1024));
    defer testing.allocator.free(original);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, original, &trace));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, original, "\"status\":\"failed\""));

    var second = try log.begin(.startup);
    try second.finish(&log, .completed);
    var third = try log.begin(.startup);
    try third.finish(&log, .cancelled);
    const previous = try tmp.dir.readFileAlloc(io, "app.log.1", testing.allocator, .limited(1024));
    defer testing.allocator.free(previous);
    try testing.expect(std.mem.startsWith(u8, previous, original));
    const active = try tmp.dir.readFileAlloc(io, "app.log", testing.allocator, .limited(1024));
    defer testing.allocator.free(active);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, active, "\"status\":\"cancelled\""));
}

test "five MiB rotation preserves both records of a trace that crosses the boundary" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const a = testing.allocator;
    const limit = 5 * 1024 * 1024;
    const d = support.diagnostics;
    try testing.expectEqual(limit, d.rotation_bytes);

    const padding = try a.alloc(u8, limit);
    defer a.free(padding);
    @memset(padding, ' ');
    // Seed a near-full valid JSON line. The next start fits; the terminal must rotate.
    // Keep the margin larger than a start and smaller than a start + terminal.
    const margin = 300;
    @memcpy(padding[0..2], "{}");
    padding[limit - margin - 1] = '\n';
    try tmp.dir.writeFile(io, .{ .sub_path = "app.log", .data = padding[0 .. limit - margin] });

    var log = try d.Logger.init(io, tmp.dir, d.rotation_bytes);
    defer log.deinit();
    var op = try log.begin(.startup);
    try op.finish(&log, .cancelled);
    try testing.expectError(error.InvalidOperation, op.finish(&log, .completed));
    const trace = op.traceId();
    const previous = try tmp.dir.readFileAlloc(io, "app.log.1", a, .limited(limit));
    defer a.free(previous);
    const current = try tmp.dir.readFileAlloc(io, "app.log", a, .limited(limit));
    defer a.free(current);
    try testing.expect(std.mem.startsWith(u8, previous, padding[0 .. limit - margin]));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, previous, &trace));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, current, &trace));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, previous, "\"status\":\"started\""));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, current, "\"status\":\"cancelled\""));
}

test "a failed terminal write preserves the start and refuses replay on a writable logger" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const a = testing.allocator;
    const Logger = support.diagnostics.Logger;
    var log = try Logger.init(io, tmp.dir, 4096);
    defer log.deinit();
    var op = try log.begin(.appearance_save);
    const before = try tmp.dir.readFileAlloc(io, "app.log", a, .limited(4096));
    defer a.free(before);
    log.deinit();
    log.file = try tmp.dir.openFile(io, "app.log", .{ .mode = .read_only });

    if (op.finish(&log, .completed)) |_| {
        return error.ExpectedWriteFailure;
    } else |err| switch (err) {
        error.AccessDenied, error.NotOpenForWriting => {},
        else => return err,
    }
    try testing.expect(log.file == null);
    // Restore the handle on the existing logger to test replay, not a salt mismatch.
    log.file = try tmp.dir.openFile(io, "app.log", .{ .mode = .read_write });
    try testing.expectError(error.InvalidOperation, op.finish(&log, .completed));
    const after = try tmp.dir.readFileAlloc(io, "app.log", a, .limited(4096));
    defer a.free(after);
    try testing.expectEqualStrings(before, after);
}

test "SQLite rejects foreign and future files and rolls back a failed transaction" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const name = "settings.db";
    var directory: [std.fs.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &directory);
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.mem.printSentinel(&buffer, "{s}\\{s}", .{ directory[0..len], name }, 0);
    const schema: support.sqlite.Schema = .{
        .application_id = 0x5A534554,
        .initial = "CREATE TABLE prefs (id INTEGER PRIMARY KEY, value INTEGER NOT NULL)",
    };
    {
        var db = try support.sqlite.Database.open(io, path, schema);
        defer db.deinit();
        try db.exec("INSERT INTO prefs VALUES (1, 9)");
        try testing.expectError(error.WriteFailed, db.execTransaction(
            "UPDATE prefs SET value=77; INSERT INTO prefs VALUES (1, 11)",
        ));
        try testing.expectEqual(@as(i64, 9), try db.scalarInt("SELECT value FROM prefs"));
    }
    var foreign = schema;
    foreign.application_id += 1;
    try testing.expectError(error.StoreIdentityMismatch, support.sqlite.Database.open(
        io,
        path,
        foreign,
    ));
    {
        var db = try support.sqlite.Database.open(io, path, schema);
        defer db.deinit();
        try testing.expectEqual(@as(i64, 9), try db.scalarInt("SELECT value FROM prefs"));
        try db.exec("PRAGMA user_version = 2");
    }
    try testing.expectError(error.StoreVersionUnsupported, support.sqlite.Database.open(
        io,
        path,
        schema,
    ));
}
