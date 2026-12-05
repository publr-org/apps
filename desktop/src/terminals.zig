//! The terminal an AI tool that runs in one (Claude Code, Codex) is started in: the ones on
//! this Mac, the one the person chose (asked on the welcome's AI tool step, changed in
//! Settings), the one recommended when they did not (one running now; macOS has no default
//! terminal to read), and starting a script in each, its own way.

const std = @import("std");

pub const Terminal = enum {
    terminal,
    iterm,
    ghostty,
    warp,
    rex,

    pub fn name(t: Terminal) []const u8 {
        return switch (t) {
            .terminal => "Terminal",
            .iterm => "iTerm",
            .ghostty => "Ghostty",
            .warp => "Warp",
            .rex => "Rex",
        };
    }

    /// Where the app is.
    pub fn app(t: Terminal) []const u8 {
        return switch (t) {
            .terminal => "/System/Applications/Utilities/Terminal.app",
            .iterm => "/Applications/iTerm.app",
            .ghostty => "/Applications/Ghostty.app",
            .warp => "/Applications/Warp.app",
            .rex => "/Applications/Rex.app",
        };
    }
};

pub const all = [_]Terminal{ .ghostty, .iterm, .warp, .rex, .terminal };

/// Rex starts a command in a session of its own through its command line.
const rex_command = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex";

/// The terminals on this Mac, in `buf`: Terminal always, the others when their app is there.
pub fn found(io: std.Io, buf: *[all.len]Terminal) []const Terminal {
    var n: usize = 0;
    for (all) |t| {
        const there = t == .terminal or exists(io, t.app());
        if (!there) continue;
        buf[n] = t;
        n += 1;
    }
    return buf[0..n];
}

fn exists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

/// The one to offer first: one running now, others before Terminal; else the first found
/// that is not Terminal (installing one is a choice); else Terminal.
pub fn recommended(gpa: std.mem.Allocator, io: std.Io, list: []const Terminal) Terminal {
    for (list) |t| if (t != .terminal and running(gpa, io, t)) return t;
    for (list) |t| if (t != .terminal) return t;
    return .terminal;
}

/// Its app has a process now.
fn running(gpa: std.mem.Allocator, io: std.Io, t: Terminal) bool {
    var pattern: [256]u8 = undefined;
    const app_path = std.fmt.bufPrint(&pattern, "{s}/Contents/MacOS/", .{t.app()}) catch return false;
    const result = std.process.run(gpa, io, .{
        .argv = &.{ "/usr/bin/pgrep", "-f", app_path },
    }) catch return false;
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    return result.term == .exited and result.term.exited == 0;
}

/// `script` (a shell script that goes into `folder` and starts the tool) run in a new window
/// of `t`.
pub fn open(gpa: std.mem.Allocator, io: std.Io, t: Terminal, script: []const u8, folder: []const u8) !void {
    std.debug.assert(script.len > 0);
    std.debug.assert(folder.len > 0);

    switch (t) {
        .terminal, .iterm, .warp => try run(gpa, io, &.{ "/usr/bin/open", "-a", t.app(), script }),
        .ghostty => try run(gpa, io, &.{ "/usr/bin/open", "-na", t.app(), "--args", "-e", "/bin/sh", script }),
        .rex => {
            try run(gpa, io, &.{ "/usr/bin/open", "-a", t.app() });
            try run(gpa, io, &.{ rex_command, "new", "publr", "--cwd", folder, "--keep-open", "--shell", "/bin/zsh", "--", "/bin/sh", script });
        },
    }
}

fn run(gpa: std.mem.Allocator, io: std.Io, argv: []const []const u8) !void {
    const result = try std.process.run(gpa, io, .{
        .argv = argv,
    });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    if (result.term != .exited or result.term.exited != 0) {
        std.debug.print("desktop: {s}: {s}\n", .{ argv[0], result.stderr });
        return error.NotStarted;
    }
}

/// The choice kept in `path`, or null when none was made (or it names a terminal no longer
/// here).
pub fn load(io: std.Io, path: []const u8, list: []const Terminal) ?Terminal {
    var buf: [32]u8 = undefined;
    const text = std.Io.Dir.cwd().readFile(io, path, &buf) catch return null;
    const t = std.meta.stringToEnum(Terminal, std.mem.trim(u8, text, " \n")) orelse return null;
    for (list) |there| if (there == t) return t;
    return null;
}

pub fn save(io: std.Io, path: []const u8, t: Terminal) !void {
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = path,
        .data = @tagName(t),
    });
}
