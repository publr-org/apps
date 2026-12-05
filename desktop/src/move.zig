//! A site moving, as the `publr` command tells it with `--progress json`: one record a line on
//! stdout (`Progress` in the command's `move.zig`). Clone to this Mac reads it coming down,
//! Share on Cloud going up; the project's dashboard draws where it stands.

const std = @import("std");
const platform = @import("platform");
const i18n = @import("i18n.zig");
const translated = i18n.translated;

pub const Direction = enum { down, up };

pub const Phase = enum {
    updating,
    packing,
    downloading,
    uploading,
    unpacking,
    taking_in,
    starting,
    ready,
    failed,
};

/// One line as the command prints it.
pub const Record = struct {
    direction: []const u8 = "down",
    name: []const u8 = "",
    phase: []const u8 = "",
    update_first: bool = false,
    done_bytes: u64 = 0,
    total_bytes: u64 = 0,
    elapsed_ms: u64 = 0,
    problem: []const u8 = "",
    address: []const u8 = "",
    admin: []const u8 = "",
    slug: []const u8 = "",
    project: []const u8 = "",
    project_id: []const u8 = "",
    /// Into the admin, signed in: a one-time link.
    enter: []const u8 = "",
};

/// Where a move stands, as the dashboard draws it.
pub const State = struct {
    direction: Direction,
    phase: Phase,
    update_first: bool = false,
    /// Bytes moved in the step; packing on the way down counts ten-thousandths instead.
    done_bytes: u64 = 0,
    total_bytes: u64 = 0,
    elapsed_ms: u64 = 0,
    /// Why it stopped, as the command said it (`failed`).
    problem: []const u8 = "",

    pub fn running(s: State) bool {
        return s.phase != .ready and s.phase != .failed;
    }
};

/// A line read as a record, its strings in `arena`; null for a line that is not one or names
/// a phase Desktop does not know.
pub fn parse(arena: std.mem.Allocator, line: []const u8) ?Record {
    const record = std.json.parseFromSliceLeaky(Record, arena, line, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch return null;
    _ = std.meta.stringToEnum(Phase, record.phase) orelse return null;
    return record;
}

/// What the dashboard draws of `record` (its problem borrowed from it).
pub fn stateOf(record: Record) State {
    return .{
        .direction = std.meta.stringToEnum(Direction, record.direction) orelse .down,
        .phase = std.meta.stringToEnum(Phase, record.phase) orelse .failed,
        .update_first = record.update_first,
        .done_bytes = record.done_bytes,
        .total_bytes = record.total_bytes,
        .elapsed_ms = record.elapsed_ms,
        .problem = record.problem,
    };
}

/// The steps of a move, in order.
pub fn steps(direction: Direction, update_first: bool, out: *[5]Phase) []const Phase {
    const list: []const Phase = switch (direction) {
        .down => &.{ .packing, .downloading, .unpacking, .starting },
        .up => if (update_first)
            &.{ .updating, .packing, .uploading, .taking_in, .starting }
        else
            &.{ .packing, .uploading, .taking_in, .starting },
    };
    @memcpy(out[0..list.len], list);
    return out[0..list.len];
}

/// A step as people read it.
pub fn words(direction: Direction, phase: Phase) []const u8 {
    return switch (phase) {
        .updating => translated("Updating to the Publr Cloud runs"),
        .packing => if (direction == .up) translated("Packing it here") else translated("Packing it on its server"),
        .downloading => translated("Downloading"),
        .uploading => translated("Uploading"),
        .unpacking => translated("Taking it in"),
        .taking_in => translated("Publr Cloud is taking it in"),
        .starting => if (direction == .up) translated("Starting it") else translated("Starting it here"),
        .ready => translated("Done"),
        .failed => translated("It stopped"),
    };
}

/// Reads the command's records from `reader` until it ends, telling `told` on the main thread
/// of each step and its bytes (`key` names the project to it); answers the last `ready` or
/// `failed` record, its strings in `arena`.
pub fn follow(
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    reader: *std.Io.Reader,
    key: []const u8,
    told: *const fn (key: []const u8, state: State) void,
) ?Record {
    var last: ?Record = null;
    while (reader.takeDelimiter('\n') catch null) |line| {
        const record = parse(arena, line) orelse continue;
        const state = stateOf(record);
        if (!state.running()) {
            last = record;
            continue;
        }
        const message = gpa.create(Told) catch continue;
        message.* = .{
            .gpa = gpa,
            .key = gpa.dupe(u8, key) catch {
                gpa.destroy(message);
                continue;
            },
            .state = state,
            .told = told,
        };
        message.state.problem = "";
        platform.runOnMain(message, Told.apply);
    }
    return last;
}

const Told = struct {
    gpa: std.mem.Allocator,
    key: []u8,
    state: State,
    told: *const fn (key: []const u8, state: State) void,

    fn apply(ctx: ?*anyopaque) callconv(.c) void {
        const self: *Told = @ptrCast(@alignCast(ctx));
        defer {
            self.gpa.free(self.key);
            self.gpa.destroy(self);
        }
        self.told(self.key, self.state);
    }
};

test "a move's records: steps, bytes, and the end" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const step = stateOf(parse(a, "{\"direction\":\"up\",\"name\":\"shop\",\"phase\":\"uploading\",\"update_first\":true,\"done_bytes\":5,\"total_bytes\":10,\"elapsed_ms\":1200}").?);
    try std.testing.expectEqual(Direction.up, step.direction);
    try std.testing.expectEqual(Phase.uploading, step.phase);
    try std.testing.expectEqual(@as(u64, 10), step.total_bytes);
    try std.testing.expect(step.running());
    const failed = stateOf(parse(a, "{\"direction\":\"down\",\"phase\":\"failed\",\"problem\":\"NotFound\"}").?);
    try std.testing.expect(!failed.running());
    try std.testing.expectEqualStrings("NotFound", failed.problem);
    try std.testing.expect(parse(a, "{\"phase\":\"page\"}") == null);
    try std.testing.expect(parse(a, "Deploying shop") == null);
    var buf: [5]Phase = undefined;
    try std.testing.expectEqual(@as(usize, 5), steps(.up, true, &buf).len);
    try std.testing.expectEqual(Phase.packing, steps(.down, false, &buf)[0]);
}
