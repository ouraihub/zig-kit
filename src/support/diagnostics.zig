//! Host-owned JSON Lines diagnostics. Only typed, allowlisted fields reach disk.
const std = @import("std");

pub const Level = enum { debug, info, warn, err };
pub const Event = enum {
    startup,
    appearance_save,
    credential_save,
    model_catalog_read,
    model_catalog_write,
    model_catalog_check,
    search_read,
    search_save,
    search_check,
    search_query,
    search_fetch,
    chat_run,
    credential_open,
    transport_probe,
    panic,
};
pub const Code = enum {
    data_dir_locked,
    storage_read_failed,
    storage_write_failed,
    secret_unavailable,
    clipboard_unavailable,
    invalid_catalog_input,
    catalog_item_missing,
    duplicate_model,
    preset_protected,
    worker_start_failed,
    transport_failed,
    no_enabled_key,
    http_status,
    response_limit,
    response_invalid,
    panic_summary,
};
pub const Outcome = union(enum) { completed, failed: Code, http_status: u16, cancelled, timeout };

pub const rotation_bytes = 5 * 1024 * 1024;

/// The caller attaches a live logger on its owner thread and detaches before closing it.
/// Other threads and panics inside a log write terminate without attempting disk I/O.
pub const Panic = struct {
    threadlocal var attached: ?*Logger = null;

    pub fn attach(log: *Logger) void {
        attached = log;
    }

    pub fn detach() void {
        attached = null;
    }

    pub fn handle(_: []const u8, _: ?usize) noreturn {
        const log = attached;
        detach();
        if (log) |owner| {
            if (!owner.writing and owner.file != null) {
                owner.recordPanic() catch std.process.abort();
            }
        }
        std.process.abort();
    }
};

pub const Logger = struct {
    dir: std.Io.Dir,
    io: std.Io,
    file: ?std.Io.File,
    length: u64,
    max_size: u64,
    level: Level = .info,
    next_id: u32 = 0,
    salt: u64,
    writing: bool = false,

    /// Use only while holding the host's data-directory lock. All calls on its owner thread.
    /// The caller owns `directory`. `max_size` must allow a whole log record (>=1024 bytes).
    pub fn init(io: std.Io, directory: std.Io.Dir, max_size: u64) !Logger {
        if (max_size < 1024) return error.InvalidRotationSize;
        const file = try openFile(io, directory);
        errdefer file.close(io);
        var random: [8]u8 = undefined;
        try io.randomSecure(&random);
        return .{
            .dir = directory,
            .io = io,
            .file = file,
            .length = try file.length(io),
            .max_size = max_size,
            .salt = @bitCast(random),
        };
    }

    pub fn deinit(log: *Logger) void {
        if (log.file) |file| file.close(log.io);
        log.file = null;
    }

    pub fn begin(log: *Logger, event: Event) !Operation {
        log.next_id = std.math.add(u32, log.next_id, 1) catch return error.TraceLimit;
        const operation: Operation = .{
            .event = event,
            .salt = log.salt,
            .span = log.next_id,
            .started = std.Io.Clock.awake.now(log.io),
        };
        try log.write(operation, .info, "started", null, null);
        return operation;
    }

    fn recordPanic(log: *Logger) !void {
        // Reserve span 0 for the process-ending summary; never format a panic payload.
        const op: Operation = .{
            .event = .panic,
            .salt = log.salt,
            .span = 0,
            .started = std.Io.Clock.awake.now(log.io),
        };
        try log.write(op, .err, "failed", .panic_summary, null);
        const file = log.file orelse return error.LogUnavailable;
        try file.sync(log.io);
    }

    fn write(log: *Logger, op: Operation, level: Level, status: []const u8, code: ?Code, http_status: ?u16) !void {
        if (@backingInt(level) < @backingInt(log.level)) return;
        log.writing = true;
        defer log.writing = false;
        var buffer: [640]u8 = undefined;
        const trace = op.traceId();
        const utc = std.Io.Clock.real.now(log.io).toMilliseconds();
        const elapsed = op.started.durationTo(std.Io.Clock.awake.now(log.io)).toMilliseconds();
        var writer: std.Io.Writer = .fixed(&buffer);
        try std.json.Stringify.value(.{
            .utc = utc,
            .level = if (level == .err) "error" else @tagName(level),
            .event = switch (op.event) {
                .startup => "app.lifecycle.startup",
                .appearance_save => "settings.appearance.save",
                .credential_save => "settings.credential.save",
                .credential_open => "settings.credential.open",
                .model_catalog_read => "settings.models.read",
                .model_catalog_write => "settings.models.write",
                .model_catalog_check => "settings.models.check",
                .search_read => "settings.search.load",
                .search_save => "settings.search.save",
                .search_check => "settings.search.check",
                .search_query => "settings.search.query",
                .search_fetch => "settings.search.fetch",
                .chat_run => "chat.run.execute",
                .transport_probe => "transport.probe.execute",
                .panic => "app.lifecycle.panic",
            },
            .trace_id = &trace,
            .span_id = op.span,
            .parent_span_id = @as(?u32, null),
            .status = status,
            .code = if (code) |c| @tagName(c) else null,
            .http_status = http_status,
            .elapsed_ms = @max(0, elapsed),
        }, .{}, &writer);
        try writer.writeByte('\n');
        const line = writer.buffered();
        if (line.len > log.max_size -| log.length) try log.rotate();
        const file = log.file orelse return error.LogUnavailable;
        file.writePositionalAll(log.io, line, log.length) catch |err| {
            // The file may contain a partial record. Do not replay or append over it.
            log.deinit();
            return err;
        };
        log.length += line.len;
    }

    fn rotate(log: *Logger) !void {
        const file = log.file orelse return error.LogUnavailable;
        file.close(log.io);
        log.file = null;
        // Rename replaces the previous generation without removing the active one first.
        try log.dir.rename("app.log", log.dir, "app.log.1", log.io);
        log.file = try openFile(log.io, log.dir);
        log.length = 0;
    }
};

pub const Operation = struct {
    event: Event,
    salt: u64,
    span: u32,
    started: std.Io.Timestamp,
    terminal: bool = false,

    pub fn traceId(op: Operation) [24]u8 {
        var trace: [24]u8 = undefined;
        const hex = std.fmt.bytesToHex(
            std.mem.toBytes(std.mem.nativeToBig(u64, op.salt)) ++
                std.mem.toBytes(std.mem.nativeToBig(u32, op.span)),
            .lower,
        );
        trace = hex;
        return trace;
    }

    /// A terminal operation is never written twice, even after an I/O failure.
    pub fn finish(op: *Operation, log: *Logger, outcome: Outcome) !void {
        if (op.terminal or op.salt != log.salt) return error.InvalidOperation;
        op.terminal = true;
        switch (outcome) {
            .completed => try log.write(op.*, .info, "completed", null, null),
            .failed => |code| try log.write(op.*, .err, "failed", code, null),
            .http_status => |code| try log.write(op.*, .err, "failed", .http_status, code),
            .cancelled => try log.write(op.*, .info, "cancelled", null, null),
            .timeout => try log.write(op.*, .warn, "timeout", null, null),
        }
    }
};

fn openFile(io: std.Io, dir: std.Io.Dir) std.Io.File.OpenError!std.Io.File {
    const options: std.Io.Dir.OpenFileOptions = .{ .mode = .read_write, .follow_symlinks = false };
    return dir.openFile(io, "app.log", options) catch |err|
        switch (err) {
            error.FileNotFound => dir.createFile(io, "app.log", .{ .exclusive = true }),
            else => err,
        };
}
