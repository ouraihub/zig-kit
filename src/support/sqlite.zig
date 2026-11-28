//! Version-gated SQLite storage on Windows. SQL passed here is application-owned.
const std = @import("std");
const builtin = @import("builtin");

const Handle = opaque {};
const Statement = opaque {};
const Library = *opaque {};
extern "kernel32" fn LoadLibraryExW([*:0]const u16, ?*anyopaque, u32) callconv(.winapi) ?Library;
extern "kernel32" fn GetProcAddress(Library, [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn FreeLibrary(Library) callconv(.winapi) i32;

const Api = struct {
    sqlite3_open_v2: *const fn ([*:0]const u8, *?*Handle, c_int, ?[*:0]const u8) callconv(.c) c_int,
    sqlite3_close_v2: *const fn (*Handle) callconv(.c) c_int,
    sqlite3_exec: *const fn (
        *Handle,
        [*:0]const u8,
        ?*const anyopaque,
        ?*anyopaque,
        ?*?[*:0]u8,
    ) callconv(.c) c_int,
    sqlite3_prepare_v2: *const fn (
        *Handle,
        [*:0]const u8,
        c_int,
        *?*Statement,
        ?*?[*:0]const u8,
    ) callconv(.c) c_int,
    sqlite3_bind_text: *const fn (
        *Statement,
        c_int,
        [*]const u8,
        c_int,
        ?*anyopaque,
    ) callconv(.c) c_int,
    sqlite3_bind_blob: *const fn (*Statement, c_int, [*]const u8, c_int, ?*anyopaque) callconv(.c) c_int,
    sqlite3_bind_int64: *const fn (*Statement, c_int, i64) callconv(.c) c_int,
    sqlite3_bind_null: *const fn (*Statement, c_int) callconv(.c) c_int,
    sqlite3_column_blob: *const fn (*Statement, c_int) callconv(.c) ?[*]const u8,
    sqlite3_column_type: *const fn (*Statement, c_int) callconv(.c) c_int,
    sqlite3_changes: *const fn (*Handle) callconv(.c) c_int,
    sqlite3_column_text: *const fn (*Statement, c_int) callconv(.c) ?[*]const u8,
    sqlite3_column_bytes: *const fn (*Statement, c_int) callconv(.c) c_int,
    sqlite3_step: *const fn (*Statement) callconv(.c) c_int,
    sqlite3_column_int64: *const fn (*Statement, c_int) callconv(.c) i64,
    sqlite3_finalize: *const fn (*Statement) callconv(.c) c_int,
    sqlite3_db_readonly: *const fn (*Handle, [*:0]const u8) callconv(.c) c_int,

    fn load(library: Library) Error!Api {
        var api: Api = undefined;
        inline for (@typeInfo(Api).@"struct".field_names) |name| {
            @field(api, name) = @ptrCast(GetProcAddress(library, name) orelse
                return error.Unsupported);
        }
        return api;
    }
};

const read_only = 1;
const read_write = 2;
const row = 100;
const done = 101;

pub const Error = error{
    Unsupported,
    InvalidPath,
    OpenFailed,
    StoreReadOnly,
    ReadFailed,
    WriteFailed,
    RollbackFailed,
    StoreIdentityMismatch,
    StoreVersionUnsupported,
    StoreSchemaInvalid,
};

pub const Value = union(enum) {
    null_value,
    integer: i64,
    text: []const u8,
    blob: []const u8,
};

/// One prepared statement. Do not copy; finalize before closing its database.
pub const Rows = struct {
    api: *const Api,
    statement: *Statement,

    pub fn deinit(rows: *Rows) void {
        _ = rows.api.sqlite3_finalize(rows.statement);
        rows.* = undefined;
    }

    /// Call only until the first false or error.
    pub fn next(rows: Rows) Error!bool {
        return switch (rows.api.sqlite3_step(rows.statement)) {
            row => true,
            done => false,
            else => error.ReadFailed,
        };
    }

    /// Column access requires a current row. Borrowed bytes expire on next/deinit.
    pub fn text(rows: Rows, column: c_int) Error!?[]const u8 {
        switch (rows.api.sqlite3_column_type(rows.statement, column)) {
            5 => return null, // SQLITE_NULL
            3 => {}, // SQLITE_TEXT
            else => return error.ReadFailed,
        }
        const ptr = rows.api.sqlite3_column_text(rows.statement, column) orelse
            return error.ReadFailed;
        return ptr[0..@intCast(rows.api.sqlite3_column_bytes(rows.statement, column))];
    }

    pub fn blob(rows: Rows, column: c_int) Error![]const u8 {
        if (rows.api.sqlite3_column_type(rows.statement, column) != 4) // SQLITE_BLOB
            return error.ReadFailed;
        const ptr = rows.api.sqlite3_column_blob(rows.statement, column) orelse
            return error.ReadFailed;
        return ptr[0..@intCast(rows.api.sqlite3_column_bytes(rows.statement, column))];
    }

    pub fn integer(rows: Rows, column: c_int) Error!i64 {
        if (rows.api.sqlite3_column_type(rows.statement, column) != 1) // SQLITE_INTEGER
            return error.ReadFailed;
        return rows.api.sqlite3_column_int64(rows.statement, column);
    }
};

pub const Schema = struct {
    application_id: u31,
    /// The v1 DDL. No transaction, application ID or version statements.
    initial: [:0]const u8,
};

pub const Database = struct {
    handle: *Handle,
    library: Library,
    api: Api,

    /// The caller holds the data-root lock and supplies a validated absolute UTF-8 path.
    /// An existing database must already belong to this application and schema.
    pub fn open(io: std.Io, path: [:0]const u8, schema: Schema) Error!Database {
        if (builtin.os.tag != .windows) return error.Unsupported;
        if (!std.fs.path.isAbsolute(path) or std.mem.indexOfScalar(u8, path, 0) != null or
            !std.unicode.utf8ValidateSlice(path) or schema.application_id == 0)
        {
            return error.InvalidPath;
        }
        const new = try reserveIfMissing(io, path);
        if (!new) {
            try verifyExisting(path, schema.application_id);
        }
        var db = try connect(path, read_write);
        errdefer db.deinit();
        // SQLite can fall back to a read-only handle even with SQLITE_OPEN_READWRITE.
        if (db.api.sqlite3_db_readonly(db.handle, "main") != 0) return error.StoreReadOnly;
        try db.exec("PRAGMA foreign_keys = ON");
        if (new) {
            try db.initialize(schema);
        } else {
            try db.checkSchema(schema);
        }
        return db;
    }

    /// Inspect identity and version without opening the database for writing.
    pub fn verifyExisting(path: [:0]const u8, application_id: u31) Error!void {
        if (builtin.os.tag != .windows) return error.Unsupported;
        if (!std.fs.path.isAbsolute(path) or std.mem.indexOfScalar(u8, path, 0) != null)
            return error.InvalidPath;
        var check = try connect(path, read_only);
        defer check.deinit();
        try check.checkSchema(.{ .application_id = application_id, .initial = "" });
    }

    pub fn deinit(db: *Database) void {
        _ = db.api.sqlite3_close_v2(db.handle);
        _ = FreeLibrary(db.library);
        db.* = undefined;
    }

    pub fn exec(db: Database, sql: [:0]const u8) Error!void {
        if (db.api.sqlite3_exec(db.handle, sql, null, null, null) != 0) return error.WriteFailed;
    }

    pub fn scalarInt(db: Database, sql: [:0]const u8) Error!i64 {
        var out: ?*Statement = null;
        const result = db.api.sqlite3_prepare_v2(db.handle, sql, -1, &out, null);
        if (result != 0) return error.ReadFailed;
        const statement = out orelse return error.ReadFailed;
        defer _ = db.api.sqlite3_finalize(statement);
        if (db.api.sqlite3_step(statement) != row) return error.ReadFailed;
        return db.api.sqlite3_column_int64(statement, 0);
    }

    /// Copies a single text column into caller storage; no matching row returns null.
    pub fn readText(db: Database, sql: [:0]const u8, buf: []u8) Error!?[]const u8 {
        const statement = db.prepare(sql) orelse return error.ReadFailed;
        defer _ = db.api.sqlite3_finalize(statement);
        switch (db.api.sqlite3_step(statement)) {
            done => return null,
            row => {},
            else => return error.ReadFailed,
        }
        const text = db.api.sqlite3_column_text(statement, 0) orelse return error.ReadFailed;
        const len: usize = @intCast(db.api.sqlite3_column_bytes(statement, 0));
        if (len > buf.len) return error.ReadFailed;
        @memcpy(buf[0..len], text[0..len]);
        return buf[0..len];
    }

    /// Writes a single SQL statement with one bound text argument, borrowed until finalize.
    pub fn writeText(db: Database, sql: [:0]const u8, text: [:0]const u8) Error!void {
        const statement = db.prepare(sql) orelse return error.WriteFailed;
        defer _ = db.api.sqlite3_finalize(statement);
        const len = std.math.cast(c_int, text.len) orelse return error.WriteFailed;
        if (db.api.sqlite3_bind_text(statement, 1, text.ptr, len, null) != 0)
            return error.WriteFailed;
        if (db.api.sqlite3_step(statement) != done) return error.WriteFailed;
    }

    /// SQL is application-owned. `db` and bound bytes must outlive the returned Rows.
    pub fn query(db: *const Database, sql: [:0]const u8, values: []const Value) Error!Rows {
        const statement = db.prepare(sql) orelse return error.ReadFailed;
        errdefer _ = db.api.sqlite3_finalize(statement);
        for (values, 1..) |value, i| {
            const index = std.math.cast(c_int, i) orelse return error.ReadFailed;
            const rc = switch (value) {
                .null_value => db.api.sqlite3_bind_null(statement, index),
                .integer => |n| db.api.sqlite3_bind_int64(statement, index, n),
                inline .text, .blob => |bytes, tag| rc: {
                    const len = std.math.cast(c_int, bytes.len) orelse return error.ReadFailed;
                    // A null pointer to SQLite means SQL NULL, even for length zero.
                    const ptr = if (len == 0) "".ptr else bytes.ptr;
                    break :rc if (tag == .text)
                        db.api.sqlite3_bind_text(statement, index, ptr, len, null)
                    else
                        db.api.sqlite3_bind_blob(statement, index, ptr, len, null);
                },
            };
            if (rc != 0) return error.ReadFailed;
        }
        return .{ .api = &db.api, .statement = statement };
    }

    /// Executes one bound write and returns the number of directly changed rows.
    pub fn execute(db: *const Database, sql: [:0]const u8, values: []const Value) Error!c_int {
        var result = db.query(sql, values) catch return error.WriteFailed;
        defer result.deinit();
        if (result.next() catch return error.WriteFailed) return error.WriteFailed;
        return db.api.sqlite3_changes(db.handle);
    }

    fn prepare(db: Database, sql: [:0]const u8) ?*Statement {
        var result: ?*Statement = null;
        if (db.api.sqlite3_prepare_v2(db.handle, sql, -1, &result, null) != 0) return null;
        return result;
    }

    /// Runs application-owned statements as one transaction. Do not nest transactions.
    pub fn execTransaction(db: Database, sql: [:0]const u8) Error!void {
        try db.exec("BEGIN IMMEDIATE");
        db.exec(sql) catch return db.rollback();
        db.exec("COMMIT") catch return db.rollback();
    }

    /// Runs bound writes as one transaction. Do not nest; publish only after success.
    pub fn transaction(
        db: *const Database,
        context: anytype,
        comptime apply: fn (*const Database, @TypeOf(context)) Error!void,
    ) Error!void {
        try db.exec("BEGIN IMMEDIATE");
        apply(db, context) catch |err| {
            db.exec("ROLLBACK") catch return error.RollbackFailed;
            return err;
        };
        db.exec("COMMIT") catch return db.rollback();
    }

    fn checkSchema(db: Database, schema: Schema) Error!void {
        if (try db.scalarInt("PRAGMA application_id") != schema.application_id)
            return error.StoreIdentityMismatch;
        if (try db.scalarInt("PRAGMA user_version") != 1) return error.StoreVersionUnsupported;
    }

    fn initialize(db: Database, schema: Schema) Error!void {
        var buffer: [64]u8 = undefined;
        const application = std.mem.printSentinel(
            &buffer,
            "PRAGMA application_id = {d}",
            .{schema.application_id},
            0,
        ) catch return error.WriteFailed;
        try db.exec("BEGIN IMMEDIATE");
        db.exec(schema.initial) catch return db.rollback();
        db.exec(application) catch return db.rollback();
        db.exec("PRAGMA user_version = 1") catch return db.rollback();
        db.exec("COMMIT") catch return db.rollback();
    }

    fn rollback(db: Database) Error {
        db.exec("ROLLBACK") catch return error.RollbackFailed;
        return error.WriteFailed;
    }
};

fn reserveIfMissing(io: std.Io, path: []const u8) Error!bool {
    const options: std.Io.Dir.OpenFileOptions = .{ .follow_symlinks = false };
    if (std.Io.Dir.openFileAbsolute(io, path, options)) |file| {
        file.close(io);
        return false;
    } else |err| if (err != error.FileNotFound) return error.OpenFailed;
    const file = std.Io.Dir.createFileAbsolute(io, path, .{ .exclusive = true }) catch
        return error.OpenFailed;
    file.close(io);
    return true;
}

fn connect(path: [:0]const u8, mode: c_int) Error!Database {
    const name = std.unicode.utf8ToUtf16LeStringLiteral("winsqlite3.dll");
    const library = LoadLibraryExW(name, null, 0x800) orelse return error.Unsupported;
    errdefer _ = FreeLibrary(library);
    const api = try Api.load(library);
    var out: ?*Handle = null;
    if (api.sqlite3_open_v2(path.ptr, &out, mode, null) != 0) {
        if (out) |handle| _ = api.sqlite3_close_v2(handle);
        return error.OpenFailed;
    }
    return .{ .handle = out orelse return error.OpenFailed, .api = api, .library = library };
}
