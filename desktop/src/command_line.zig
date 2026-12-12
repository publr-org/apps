//! Terminal's `publr`: Desktop carries the command and puts it on the PATH each time it
//! starts, the way its install script does (`cli/install.sh`): `~/.local/bin/publr` a link to
//! the one inside the app, and that folder added to the shell's profile once. Nothing to
//! press. One `publr` per machine: a copy of the command put there another way (install.sh)
//! is replaced by the link, silently: `publr` works as before and updates with Desktop.

const std = @import("std");

const profile_bytes_max = 1 << 20;

pub fn ensure(gpa: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) void {
    const home = env.get("HOME") orelse return;
    const dir = std.process.executableDirPathAlloc(io, gpa) catch return;
    defer gpa.free(dir);
    const bundled = std.fs.path.join(gpa, &.{ dir, "publr" }) catch return;
    defer gpa.free(bundled);
    // Run from a build with no command beside it: nothing to put on the PATH.
    std.Io.Dir.cwd().access(io, bundled, .{}) catch return;
    const bin = std.fs.path.join(gpa, &.{ home, ".local", "bin" }) catch return;
    defer gpa.free(bin);

    link(gpa, io, bundled, bin) catch |e| std.debug.print("desktop: linking publr: {t}\n", .{e});
    addToProfile(gpa, io, env, home, bin) catch |e| {
        std.debug.print("desktop: adding publr to the PATH: {t}\n", .{e});
    };
}

/// `bin/publr` a link to `bundled`: made, moved there from an older Desktop, or put in place of
/// a copy of the command.
fn link(gpa: std.mem.Allocator, io: std.Io, bundled: []const u8, bin: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    const at = try std.fs.path.join(gpa, &.{ bin, "publr" });
    defer gpa.free(at);
    var buffer: [std.fs.max_path_bytes]u8 = undefined;

    if (cwd.readLink(io, at, &buffer)) |length| {
        if (std.mem.eql(u8, buffer[0..length], bundled)) return;
        try cwd.deleteFile(io, at);
    } else |err| switch (err) {
        error.FileNotFound => {},
        // A `publr` put there another way: the command, as the install script copies it, is
        // replaced (nothing would update it); a Publr server binary there (an old install)
        // hides the command, so it is moved aside as `publr-<its version>`. Either way the
        // command is linked in its place.
        error.NotLink => if (isCommand(gpa, io, at)) {
            try cwd.deleteFile(io, at);
        } else {
            try moveAside(gpa, io, at, bin);
        },
        else => return err,
    }

    try cwd.createDirPath(io, bin);
    try cwd.symLink(io, bundled, at, .{});
}

/// The program at `path` is the `publr` command, not a Publr server: its help says so. One that
/// cannot be run is taken for the command, so nothing is moved on a doubt.
fn isCommand(gpa: std.mem.Allocator, io: std.Io, path: []const u8) bool {
    const result = std.process.run(gpa, io, .{
        .argv = &.{ path, "--help" },
    }) catch return true;
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    const said = if (result.stdout.len > 0) result.stdout else result.stderr;
    return std.mem.indexOf(u8, said, "Usage: publr [--db") == null;
}

/// The Publr server at `at` renamed `publr-<version>` beside it, kept, not deleted.
fn moveAside(gpa: std.mem.Allocator, io: std.Io, at: []const u8, bin: []const u8) !void {
    const result = try std.process.run(gpa, io, .{
        .argv = &.{ at, "--version" },
    });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    // `publr 0.4.1`
    const words = std.mem.trim(u8, result.stdout, " \n");
    const version = if (std.mem.lastIndexOfScalar(u8, words, ' ')) |space| words[space + 1 ..] else "old";
    const name = try std.fmt.allocPrint(gpa, "publr-{s}", .{version});
    defer gpa.free(name);
    const to = try std.fs.path.join(gpa, &.{ bin, name });
    defer gpa.free(to);
    try std.Io.Dir.cwd().rename(at, std.Io.Dir.cwd(), to, io);
    std.debug.print("desktop: a Publr server binary was where the publr command goes; kept as {s}\n", .{to});
}

/// The line the install script adds, added to the shell's profile once: zsh's `.zshrc` or
/// bash's `.bashrc`; one that already names `.local/bin` is left as it is.
fn addToProfile(
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    home: []const u8,
    bin: []const u8,
) !void {
    const shell = env.get("SHELL") orelse return;
    const name = if (std.mem.endsWith(u8, shell, "/zsh"))
        ".zshrc"
    else if (std.mem.endsWith(u8, shell, "/bash"))
        ".bashrc"
    else
        return;
    const cwd = std.Io.Dir.cwd();
    const path = try std.fs.path.join(gpa, &.{ home, name });
    defer gpa.free(path);
    const text = cwd.readFileAlloc(io, path, gpa, .limited(profile_bytes_max)) catch |err| switch (err) {
        error.FileNotFound => try gpa.dupe(u8, ""),
        else => return err,
    };
    defer gpa.free(text);

    if (std.mem.indexOf(u8, text, ".local/bin") != null) return;

    const added = try std.fmt.allocPrint(gpa, "{s}\n# publr\nexport PATH=\"{s}:$PATH\"\n", .{
        text,
        bin,
    });
    defer gpa.free(added);

    try cwd.writeFile(io, .{
        .sub_path = path,
        .data = added,
    });
}
