//! Platform support shared by desktop and non-UI consumers.
pub const FileLock = @import("lock.zig").FileLock;
pub const secrets = @import("secrets.zig");
pub const diagnostics = @import("diagnostics.zig");
pub const sqlite = @import("sqlite.zig");
