//! Desktop's own updates. Each start (and Settings' Check for updates) asks for the newest
//! release, off the main thread; one newer than this Desktop is downloaded, checked against
//! Publr's signed checksums (the key Publr's and the command's updates trust) and against
//! the Developer ID it is signed with, then laid beside the app and swapped in. The running
//! Desktop carries on as it was; the next start is the new one, or now with Restart to
//! update. Nothing here ever waits on the network on the main thread.
//!
//! Finding, checking and unpacking a release is the shared core's (`core.desktop`, which
//! `publr desktop install` uses too); swapping it in for this app is here.
//!
//! An app Desktop cannot replace (in a folder this account cannot write, run from the disk
//! image, or moved aside by macOS) is told about the release and links to its download.

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform");
const core = @import("publr_cli");
const build_info = @import("build_info");

pub const version = build_info.version;
const desktop = core.desktop;

pub const State = enum {
    /// Not asked yet, or this build has no updates (one built from source).
    idle,
    checking,
    up_to_date,
    downloading,
    /// The newer release is in place: the next start runs it.
    ready,
    /// A newer release is out, and this app cannot be replaced from here.
    available,
    /// A newer release is out, but it needs a newer macOS than this Mac's: not installed.
    unsupported,
    failed,
};

pub const Updater = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    state: State = .idle,
    /// The newer release's version, once known.
    newer: []const u8 = "",
    /// What went wrong last, for the log.
    problem: []const u8 = "",
    /// The macOS the newer release needs, and this Mac's, when it needs a newer one.
    needs: []const u8 = "",
    has: []const u8 = "",
    /// This app's folder (`/Applications/Publr Desktop.app`); empty when not run as an app.
    bundle: []const u8 = "",
    /// Called on the main thread when the state changes.
    changed: *const fn () void,

    /// Finds this app's folder and clears what an earlier update left aside.
    pub fn init(self: *Updater) void {
        if (comptime builtin.os.tag != .macos) return;
        self.bundle = bundleOf(self.gpa, self.io) orelse "";
        if (self.bundle.len == 0) return;
        const aside = desktop.sibling(self.gpa, self.bundle, ".old") catch return;
        defer self.gpa.free(aside);
        std.Io.Dir.cwd().deleteTree(self.io, aside) catch {};
    }

    /// Whether this Desktop takes updates: a release build run as an app.
    /// Only a release updates: a build of the source (`0.1.5-dev+<commit>`, `0.0.0`) would
    /// otherwise take the release it was built after for newer and replace itself with it.
    pub fn enabled(self: *const Updater) bool {
        if (comptime builtin.os.tag != .macos) return false;
        return self.bundle.len > 0 and released(version);
    }

    /// Asks for the newest release, and takes it when it is newer.
    pub fn check(self: *Updater) void {
        if (comptime builtin.os.tag != .macos) return;
        if (!self.enabled()) return;
        switch (self.state) {
            .checking, .downloading, .ready => return,
            else => {},
        }
        self.state = .checking;
        platform.spawn(Job.run, .{self}) catch {
            self.state = .failed;
        };
    }

    /// Starts the new Desktop once this one has quit, then quits.
    pub fn restart(self: *Updater) void {
        if (comptime builtin.os.tag != .macos) return;
        if (self.state != .ready) return;
        var pid_buffer: [16]u8 = undefined;
        const pid = std.fmt.bufPrint(&pid_buffer, "{d}", .{std.c.getpid()}) catch return;
        // A shell of its own, in a process group of its own so it outlives this process
        // (and whatever started it): it waits for this one to end, then opens the app at the
        // same place.
        _ = std.process.spawn(self.io, .{
            .argv = &.{
                "/bin/sh",
                "-c",
                "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$2\"",
                "sh",
                pid,
                self.bundle,
            },
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
            .pgid = 0,
        }) catch return;
        platform.quit();
    }

    /// Where the release can be downloaded by hand.
    pub fn page(self: *const Updater) []const u8 {
        return desktop.page(self.env);
    }
};

const Job = struct {
    fn run(self: *Updater) void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const outcome = take(self, arena.allocator()) catch |e| blk: {
            self.problem = @errorName(e);
            std.debug.print("desktop: update: {t}\n", .{e});
            break :blk State.failed;
        };
        Done.post(self, outcome);
    }
};

/// The state handed back on the main thread.
const Done = struct {
    updater: *Updater,
    state: State,

    fn post(updater: *Updater, state: State) void {
        const done = updater.gpa.create(Done) catch return;
        done.* = .{
            .updater = updater,
            .state = state,
        };
        platform.runOnMain(done, finish);
    }

    fn finish(ctx: ?*anyopaque) callconv(.c) void {
        const self: *Done = @ptrCast(@alignCast(ctx));
        defer self.updater.gpa.destroy(self);
        self.updater.state = self.state;
        self.updater.changed();
    }
};

/// The newest release, and when newer: in place (`ready`), or only told of (`available`).
fn take(self: *Updater, arena: std.mem.Allocator) !State {
    const newest = try desktop.newest(self.io, arena, self.env);
    const mine = try std.SemanticVersion.parse(version);
    const theirs = std.SemanticVersion.parse(newest) catch return error.BadRelease;
    if (theirs.order(mine) != .gt) return .up_to_date;

    // Read on the main thread only once the state says so.
    self.newer = try self.gpa.dupe(u8, newest);
    if (!replaceable(self)) return .available;
    Done.post(self, .downloading);

    const image = try desktop.download(self.io, arena, self.env, newest);

    install(self, arena, image) catch |e| switch (e) {
        error.NeedsNewerMacOS => return .unsupported,
        else => return e,
    };
    return .ready;
}

/// The disk image's app laid beside this one, its signature checked, then swapped in: this
/// app moved aside (cleared at the next start), the new one renamed into its place.
fn install(self: *Updater, arena: std.mem.Allocator, image: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    const work = try desktop.sibling(arena, self.bundle, ".update");
    const fresh = try desktop.sibling(arena, self.bundle, ".new");
    var unsupported: ?desktop.Unsupported = null;

    desktop.unpack(self.io, arena, image, work, fresh, &unsupported) catch |e| {
        // Built for a newer macOS than this Mac's, it would not open: kept out, this app stays.
        if (unsupported) |u| {
            self.needs = try std.fmt.allocPrint(self.gpa, "{d}.{d}", .{ u.needs.major, u.needs.minor });
            self.has = try std.fmt.allocPrint(self.gpa, "{d}.{d}", .{ u.has.major, u.has.minor });
        }
        return e;
    };
    errdefer cwd.deleteTree(self.io, fresh) catch {};

    const aside = try desktop.sibling(arena, self.bundle, ".old");
    try cwd.deleteTree(self.io, aside);
    try cwd.rename(self.bundle, cwd, aside, self.io);
    cwd.rename(fresh, cwd, self.bundle, self.io) catch |e| {
        // Put back as it was.
        cwd.rename(aside, cwd, self.bundle, self.io) catch {};
        return e;
    };
}

/// Whether this app's folder can be swapped: its parent writable, not on the disk image.
fn replaceable(self: *Updater) bool {
    const parent = std.fs.path.dirname(self.bundle) orelse return false;
    // Run from the disk image, or moved aside by macOS (App Translocation): read-only.
    if (std.mem.startsWith(u8, parent, "/Volumes/") or std.mem.indexOf(u8, parent, "/AppTranslocation/") != null) return false;
    std.Io.Dir.cwd().access(self.io, parent, .{
        .write = true,
    }) catch return false;
    return true;
}

/// The app folder this executable is in (`…/Publr Desktop.app/Contents/MacOS/…`), or null.
fn bundleOf(gpa: std.mem.Allocator, io: std.Io) ?[]const u8 {
    const dir = std.process.executableDirPathAlloc(io, gpa) catch return null;
    defer gpa.free(dir);
    const suffix = "/Contents/MacOS";
    if (!std.mem.endsWith(u8, dir, suffix)) return null;
    const bundle = dir[0 .. dir.len - suffix.len];
    if (!std.mem.endsWith(u8, bundle, ".app")) return null;
    return gpa.dupe(u8, bundle) catch null;
}

/// Whether `v` is a release's version: no pre-release or build part, and not 0.0.0.
fn released(v: []const u8) bool {
    const parsed = std.SemanticVersion.parse(v) catch return false;
    if (parsed.pre != null or parsed.build != null) return false;
    return !(parsed.major == 0 and parsed.minor == 0 and parsed.patch == 0);
}

test "only a release's version updates" {
    try std.testing.expect(released("0.1.5"));
    try std.testing.expect(!released("0.1.5-dev+f325eca"));
    try std.testing.expect(!released("0.0.0"));
    try std.testing.expect(!released("nonsense"));
}
