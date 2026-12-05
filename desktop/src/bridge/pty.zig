//! A shell on a pseudo-terminal, through libc alone: `posix_openpt`, then a child that starts
//! a session of its own with the terminal as its controlling one. macOS first; Linux differs
//! only in the two requests below.

const std = @import("std");
const builtin = @import("builtin");
const c = std.c;

extern "c" fn posix_openpt(oflag: c_int) c_int;
extern "c" fn grantpt(fd: c_int) c_int;
extern "c" fn unlockpt(fd: c_int) c_int;
extern "c" fn ptsname(fd: c_int) ?[*:0]const u8;
extern "c" fn getdtablesize() c_int;
extern "c" fn signal(sig: c_int, handler: ?*const anyopaque) ?*const anyopaque;
extern "c" fn sigprocmask(how: c_int, set: ?*const anyopaque, old: ?*anyopaque) c_int;
// `request` is an unsigned long, and the third argument is variadic (on the stack on Apple's
// arm64): declared as libc has it.
const ioctl = @extern(*const fn (c_int, c_ulong, ...) callconv(.c) c_int, .{
    .name = "ioctl",
});

const is_linux = builtin.os.tag == .linux;
const TIOCSWINSZ: c_ulong = if (is_linux) 0x5414 else 0x80087467;
const TIOCSCTTY: c_ulong = if (is_linux) 0x540E else 0x20007461;
const SIG_SETMASK: c_int = if (is_linux) 2 else 3;

pub const Pty = struct {
    /// The terminal's controlling side, non-blocking.
    master: c.fd_t,
    /// The shell, leader of its own session and process group.
    pid: c.pid_t,
};

/// Starts `argv` (its first entry the program's path) with `envp` in `cwd` (else in `home`) on
/// a new terminal of `cols` by `rows`.
pub fn spawn(
    argv: [*:null]const ?[*:0]const u8,
    envp: [*:null]const ?[*:0]const u8,
    cwd: [*:0]const u8,
    home: [*:0]const u8,
    cols: u16,
    rows: u16,
) !Pty {
    const master = posix_openpt(@bitCast(c.O{
        .ACCMODE = .RDWR,
        .NOCTTY = true,
    }));
    if (master < 0) return error.NoTerminal;
    errdefer _ = c.close(master);
    if (grantpt(master) != 0 or unlockpt(master) != 0) return error.NoTerminal;
    // ptsname's answer is static: only this thread opens terminals, and it is copied at once.
    var name: [128:0]u8 = @splat(0);
    const found = ptsname(master) orelse return error.NoTerminal;
    const len = std.mem.len(found);
    if (len >= name.len) return error.NoTerminal;
    @memcpy(name[0..len], found[0..len]);
    _ = c.fcntl(master, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
    // Opened here first, as openpty does: on macOS the terminal takes a size only once its
    // other side is open. The child makes it its controlling terminal.
    const slave = c.open(&name, .{
        .ACCMODE = .RDWR,
        .NOCTTY = true,
        .CLOEXEC = true,
    });
    if (slave < 0) return error.NoTerminal;
    defer _ = c.close(slave);
    resize(master, cols, rows);

    const pid = c.fork();
    if (pid < 0) return error.NoProcess;
    if (pid == 0) child(slave, argv, envp, cwd, home);

    const flags = c.fcntl(master, c.F.GETFL);
    _ = c.fcntl(master, c.F.SETFL, flags | @as(c_int, @bitCast(c.O{
        .NONBLOCK = true,
    })));
    return .{
        .master = master,
        .pid = pid,
    };
}

/// In the child, before `execve`: only calls that are safe between fork and exec.
fn child(
    slave: c.fd_t,
    argv: [*:null]const ?[*:0]const u8,
    envp: [*:null]const ?[*:0]const u8,
    cwd: [*:0]const u8,
    home: [*:0]const u8,
) noreturn {
    // Desktop's signal mask and ignored signals (SIGPIPE) are not the shell's.
    const empty: [128]u8 = @splat(0);
    _ = sigprocmask(SIG_SETMASK, &empty, null);
    var sig: c_int = 1;
    while (sig < 32) : (sig += 1) _ = signal(sig, null);

    _ = c.setsid();
    if (ioctl(slave, TIOCSCTTY, @as(c_int, 0)) != 0) c._exit(126);
    _ = c.dup2(slave, 0);
    _ = c.dup2(slave, 1);
    _ = c.dup2(slave, 2);
    // Nothing of Desktop's stays open in the shell.
    const top = @min(getdtablesize(), 65536);
    var fd: c_int = 3;
    while (fd < top) : (fd += 1) _ = c.close(fd);
    if (c.chdir(cwd) != 0) _ = c.chdir(home);
    _ = c.execve(argv[0].?, argv, envp);
    c._exit(127);
}

pub fn resize(master: c.fd_t, cols: u16, rows: u16) void {
    var size: std.posix.winsize = .{
        .row = rows,
        .col = cols,
        .xpixel = 0,
        .ypixel = 0,
    };
    _ = ioctl(master, TIOCSWINSZ, &size);
}

/// Hangs up on the shell's process group (the shell passes it on to its jobs).
pub fn hangUp(pid: c.pid_t) void {
    _ = c.kill(-pid, .HUP);
    _ = c.kill(pid, .HUP);
}

pub fn forceEnd(pid: c.pid_t) void {
    _ = c.kill(-pid, .KILL);
    _ = c.kill(pid, .KILL);
}

/// The shell's exit code once it has ended (128 + the signal when one ended it), else null.
pub fn reap(pid: c.pid_t) ?i32 {
    var status: c_int = 0;
    const r = c.waitpid(pid, &status, 1); // WNOHANG
    if (r == 0) return null;
    if (r < 0) return -1; // Not ours to wait for any more.
    const s: u32 = @bitCast(status);
    if (s & 0x7f == 0) return @intCast((s >> 8) & 0xff);
    return 128 + @as(i32, @intCast(s & 0x7f));
}

test "a shell on a terminal: output, size, exit" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", "stty size; echo hi; exit 3" };
    const envp = [_:null]?[*:0]const u8{"PATH=/usr/bin:/bin"};
    const p = try spawn(&argv, &envp, "/", "/", 77, 11);
    defer _ = c.close(p.master);
    var out: [4096]u8 = undefined;
    var n: usize = 0;
    var tries: usize = 0;
    var code: ?i32 = null;
    while (tries < 400) : (tries += 1) {
        const r = c.read(p.master, out[n..].ptr, out.len - n);
        if (r > 0) n += @intCast(r);
        if (code == null) code = reap(p.pid);
        if (code != null and r <= 0) break;
        var pfd = [_]c.pollfd{.{
            .fd = p.master,
            .events = c.POLL.IN,
            .revents = 0,
        }};
        _ = c.poll(&pfd, 1, 10);
    }
    try std.testing.expect(std.mem.indexOf(u8, out[0..n], "11 77") != null);
    try std.testing.expect(std.mem.indexOf(u8, out[0..n], "hi") != null);
    try std.testing.expectEqual(@as(?i32, 3), code);
}
