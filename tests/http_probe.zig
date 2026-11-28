const std = @import("std");
const http = @import("zig_kit_http");
const diagnostics = @import("zig_kit_support").diagnostics;

const Probe = struct {
    io: std.Io,
    cancel_on_chunk: bool,
    cancel: std.atomic.Value(bool) = .init(false),

    fn head(ctx: *anyopaque, r: http.Response) bool {
        const p: *Probe = @ptrCast(@alignCast(ctx));
        var buf: [32]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "status:{d}\n", .{r.status}) catch return false;
        std.Io.File.stdout().writeStreamingAll(p.io, line) catch return false;
        return true;
    }

    fn chunk(ctx: *anyopaque, bytes: []const u8) bool {
        const p: *Probe = @ptrCast(@alignCast(ctx));
        std.Io.File.stdout().writeStreamingAll(p.io, bytes) catch return false;
        if (p.cancel_on_chunk) p.cancel.store(true, .release);
        return true;
    }

    fn readCancel(p: *Probe) void {
        var byte: [1]u8 = undefined;
        const n = std.Io.File.stdin().readStreaming(p.io, &.{&byte}) catch return;
        if (n == 1 and byte[0] == 'x') p.cancel.store(true, .release);
    }
};

const Transfer = struct {
    request: http.Request,
    probe: *Probe,
    dns_port: ?u16,
    result: http.Error!http.Response = undefined,

    fn run(t: *Transfer) void {
        const sink: http.Sink = .{ .context = t.probe, .head = Probe.head, .chunk = Probe.chunk };
        t.result = if (t.dns_port) |port|
            http.DnsFixture.execute(t.probe.io, t.request, &t.probe.cancel, sink, port)
        else
            http.execute(t.probe.io, t.request, &t.probe.cancel, sink);
    }

    fn start(t: *Transfer, fail_start: bool) std.Thread.SpawnError!std.Thread {
        // Fault injection is only reachable in the isolated test executable.
        if (fail_start) return error.SystemResources;
        return std.Thread.spawn(.{}, run, .{t});
    }
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 5 or args.len > 7) return error.InvalidArguments;
    const fail_start = std.mem.eql(u8, args[4], "fail-start");
    const log_path = init.environ_map.get("ZIG_KIT_HTTP_PROBE_LOG_DIR");
    if (fail_start and log_path == null) return error.ExpectedIsolatedLogDirectory;
    const log_dir = if (log_path) |path| try std.Io.Dir.openDirAbsolute(init.io, path, .{
        .follow_symlinks = false,
    }) else null;
    defer if (log_dir) |dir| dir.close(init.io);
    var log = if (log_dir) |dir|
        try diagnostics.Logger.init(init.io, dir, diagnostics.rotation_bytes)
    else
        null;
    defer if (log) |*owner| owner.deinit();
    const dns_port = if (args.len == 6) try std.fmt.parseInt(u16, args[5], 10) else null;
    const budget = try std.fmt.parseInt(i64, args[3], 10);
    const limit = try std.fmt.parseInt(u32, args[2], 10);
    const pinned = if (args.len == 7) try std.Io.net.IpAddress.parse(
        args[5],
        try std.fmt.parseInt(u16, args[6], 10),
    ) else null;
    const now = std.Io.Clock.Timestamp.now(init.io, .awake);
    const deadline = now.addDuration(.{ .raw = .fromMilliseconds(budget), .clock = .awake });
    var probe: Probe = .{ .io = init.io, .cancel_on_chunk = std.mem.eql(u8, args[4], "cancel") };
    try http.init();
    defer http.deinit();
    var transfer: Transfer = .{
        .request = .{
            .url = args[1],
            .max_bytes = limit,
            .deadline = deadline,
            .pinned_address = pinned,
        },
        .probe = &probe,
        .dns_port = dns_port,
    };
    var operation = if (log) |*owner| try owner.begin(.transport_probe) else null;
    const worker = transfer.start(fail_start) catch {
        if (operation) |*op| try op.finish(&log.?, .{ .failed = .worker_start_failed });
        return std.Io.File.stdout().writeStreamingAll(init.io, "result:WorkerStartFailed\n");
    };
    const watcher = if (std.mem.eql(u8, args[4], "stdin"))
        std.Thread.spawn(.{}, Probe.readCancel, .{&probe}) catch {
            probe.cancel.store(true, .release);
            worker.join();
            if (operation) |*op| try op.finish(&log.?, .{ .failed = .worker_start_failed });
            return error.CancellationWatcherStartFailed;
        }
    else
        null;
    defer if (watcher) |thread| thread.join();
    worker.join();
    const result = transfer.result;
    if (operation) |*op| {
        const terminal: diagnostics.Outcome = if (result) |_| .completed else |err| switch (err) {
            error.Cancelled => .cancelled,
            error.TimedOut => .timeout,
            else => .{ .failed = .transport_failed },
        };
        try op.finish(&log.?, terminal);
    }
    const outcome = if (result) |_| "ok" else |err| @errorName(err);
    const stdout = std.Io.File.stdout();
    try stdout.writeStreamingAll(init.io, "result:");
    try stdout.writeStreamingAll(init.io, outcome);
    try stdout.writeStreamingAll(init.io, "\n");
    if (dns_port != null) {
        // Let the fixture check the DNS source port after execute returned, before process exit.
        if (watcher != null and !probe.cancel.load(.acquire)) return error.CancellationNotObserved;
        var byte: [1]u8 = undefined;
        var reader = std.Io.File.stdin().readerStreaming(init.io, &byte);
        if (try reader.interface.takeByte() != 'q') return error.InvalidArguments;
    }
}
