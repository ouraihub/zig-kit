//! Bounded wire facts shared by the host and reply view, without transport or UI dependencies.
pub const Usage = struct {
    input: ?u64 = null,
    output: ?u64 = null,
};

pub const ImageOutcome = enum { saved, request_failed, invalid_image, save_failed, cancelled, timeout };

pub const ImageCall = struct {
    id: []const u8,
    prompt: []const u8,
    outcome: ?ImageOutcome = null,
    size: []const u8,
};

/// One actual chat or image request, in execution order. Text is borrowed by the view.
pub const Round = struct {
    usage: Usage = .{},
    image: ?ImageCall = null,
};

pub const image_limit = 2;
pub const round_limit = 2 * image_limit + 1;
