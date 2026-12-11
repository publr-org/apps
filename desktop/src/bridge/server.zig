//! The terminal bridge the Publr extension's side panel connects to: a WebSocket server on
//! 127.0.0.1:7342 at `/pty`, a login shell on a real terminal for each session. Desktop starts
//! it as it opens and ends it, and every shell it started, as it quits.
//!
//! Sessions outlive sockets: connect with `?session=<id>` to reattach to a shell whose client
//! went away (a Chrome side panel is torn down on every tab switch; a page reload does the
//! same). Detached shells are kept for `grace_ms` and their recent output is replayed on
//! reattach. `?cwd=` is the folder a new shell opens in (else the home folder), `?cols=` and
//! `?rows=` its size.
//!
//! Wire protocol (browser -> bridge, text frames, JSON):
//!   {"t":"in","d":"<text>","src":"user"|"page"}   keystrokes, or text injected by the page
//!   {"t":"rs","c":<cols>,"r":<rows>}              resize
//!   {"t":"kill"}                                  end this shell now (agent switch / new shell)
//!   binary frames                                 raw input
//! (bridge -> browser):
//!   {"t":"hello","session":<id>,"resumed":<bool>} first frame
//!   binary frames                                 raw terminal output (replayed first when resumed)
//!   {"t":"busy","busy":<bool>}                    a command is running and producing output (busy.zig)
//!   {"t":"exit","code":<n>}                       the shell ended
//!
//! A shell is a real one on this Mac: only the Publr extension (`extension_ids`) may connect.
//! Any other origin, or none, is refused. A plain HTTP request gets a short answer, which is
//! how the extension sees that the bridge is up.
//!
//! One thread runs it all, around `poll`; nothing it holds is touched from another thread.

const std = @import("std");
const builtin = @import("builtin");
const websocket = @import("websocket.zig");
const Busy = @import("busy.zig").Busy;
const pty = @import("pty.zig");

const c = std.c;

pub const default_port: u16 = 7342;

/// The Publr extension's id: pinned by the `key` in its manifest.json, so an unpacked copy and
/// the published one have it alike.
pub const extension_ids = [_][]const u8{"pglbjgoogeeiidalmpnbicncmkplpfad"};

const grace_ms: i64 = 5 * 60_000;
const replay_max = 256 * 1024;
/// A message from the side panel: a prompt is at most 100,000 characters, escaped as JSON.
const message_max = 4 * 1024 * 1024;
const head_max = 16 * 1024;
/// A client this far behind is dropped.
const out_max = 16 * 1024 * 1024;
const handshake_ms: i64 = 10_000;
const clients_max = 64;
/// While the port is taken (an old publr-companion, or the last run's closing connections).
const retry_ms: i64 = 5_000;
/// How long a shell that was hung up on has to end before it is killed.
const end_ms: i64 = 3_000;

const supported = builtin.os.tag == .macos or builtin.os.tag == .linux;

const zdotdir_files = [_]struct {
    []const u8,
    []const u8,
}{
    .{ ".zshenv", @embedFile("zdotdir/.zshenv") },
    .{ ".zprofile", @embedFile("zdotdir/.zprofile") },
    .{ ".zshrc", @embedFile("zdotdir/.zshrc") },
    .{ ".zlogin", @embedFile("zdotdir/.zlogin") },
};

pub const Options = struct {
    port: u16 = default_port,
};

/// Whether a connection from `origin` may have a shell: the Publr extension's alone.
pub fn originAllowed(origin: ?[]const u8) bool {
    const o = origin orelse return false;
    const prefix = "chrome-extension://";
    if (!std.mem.startsWith(u8, o, prefix)) return false;
    const id = o[prefix.len..];
    for (extension_ids) |allowed| if (std.mem.eql(u8, id, allowed)) return true;
    return false;
}

var bridge: Bridge = undefined;
var thread: ?std.Thread = null;

/// Starts the bridge on its own thread. Its shells start with `env` (less the markers an agent
/// leaves) and the zdotdir written to `support_dir`.
pub fn start(gpa: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, support_dir: []const u8, options: Options) void {
    if (comptime !supported) return;
    bridge = Bridge.init(gpa, io, env, support_dir, options.port) catch |e| {
        std.debug.print("desktop: terminal bridge not started: {t}\n", .{e});
        return;
    };
    thread = std.Thread.spawn(.{}, Bridge.run, .{&bridge}) catch |e| {
        std.debug.print("desktop: terminal bridge not started: {t}\n", .{e});
        return;
    };
}

/// Ends every shell and the bridge (Desktop quits).
pub fn stop() void {
    if (comptime !supported) return;
    const t = thread orelse return;
    thread = null;
    _ = c.write(bridge.wake[1], "q", 1);
    t.join();
}

fn now() i64 {
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, @intCast(ts.sec)) * 1000 + @divTrunc(@as(i64, @intCast(ts.nsec)), 1_000_000);
}

fn setNonBlocking(fd: c.fd_t) void {
    _ = c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
    const flags = c.fcntl(fd, c.F.GETFL);
    _ = c.fcntl(fd, c.F.SETFL, flags | @as(c_int, @bitCast(c.O{
        .NONBLOCK = true,
    })));
}

fn wouldBlock(rc: isize) bool {
    const e = c.errno(rc);
    return e == .AGAIN or e == .INTR;
}

const Session = struct {
    id_buf: [64]u8,
    id_len: usize,
    pid: c.pid_t,
    /// -1 once the terminal is closed (the shell ended, or was ended).
    master: c.fd_t,
    /// The recent output, replayed on reattach: whole chunks, at most `replay_max` bytes but
    /// for the newest.
    chunks: std.ArrayList([]u8) = .empty,
    size: usize = 0,
    client: ?*Client = null,
    /// When a shell without a client is ended.
    grace_at: ?i64 = null,
    busy: Busy = .{},
    /// Input not yet taken by the terminal.
    input: std.ArrayList(u8) = .empty,
    /// Found by its id; false once it is being ended.
    listed: bool = true,
    /// When it was hung up on: killed if still there `end_ms` later.
    ending_since: ?i64 = null,

    fn id(s: *const Session) []const u8 {
        return s.id_buf[0..s.id_len];
    }
};

const Client = struct {
    fd: c.fd_t,
    opened_at: i64,
    /// The handshake is done.
    open: bool = false,
    in: std.ArrayList(u8) = .empty,
    out: std.ArrayList(u8) = .empty,
    /// A fragmented message so far.
    message: std.ArrayList(u8) = .empty,
    message_opcode: websocket.Opcode = .text,
    session: ?*Session = null,
    /// Closed once `out` is sent.
    closing: bool = false,
    dead: bool = false,
};

const Polled = union(enum) {
    wake,
    listener,
    client: *Client,
    session: *Session,
};

const Bridge = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    port: u16,
    shell: [:0]const u8,
    home: [:0]const u8,
    envp: std.process.Environ.PosixBlock,
    wake: [2]c.fd_t,
    listener: c.fd_t = -1,
    next_bind: i64 = 0,
    said_taken: bool = false,
    clients: std.ArrayList(*Client) = .empty,
    sessions: std.ArrayList(*Session) = .empty,

    fn init(gpa: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, support_dir: []const u8, port: u16) !Bridge {
        const home = env.get("HOME") orelse return error.NoHome;
        const zdotdir = try std.fs.path.join(gpa, &.{ support_dir, "shell", "zdotdir" });
        defer gpa.free(zdotdir);
        try writeZdotdir(io, gpa, zdotdir);

        // Drop the markers an agent CLI leaves in the environment when Desktop itself is
        // started from inside Claude Code or Codex, or nested sessions get confused.
        var shell_env = try env.clone(gpa);
        defer shell_env.deinit();
        var drop: std.ArrayList([]const u8) = .empty;
        defer drop.deinit(gpa);
        for (shell_env.keys()) |key| {
            if (std.mem.startsWith(u8, key, "CLAUDE") or std.mem.startsWith(u8, key, "CODEX")) try drop.append(gpa, key);
        }
        for (drop.items) |key| _ = shell_env.swapRemove(key);
        try shell_env.put("TERM", "xterm-256color");
        try shell_env.put("COLORTERM", "truecolor");
        try shell_env.put("PUBLR_TERMINAL", "ghostty-web");
        try shell_env.put("PUBLR_USER_ZDOTDIR", env.get("ZDOTDIR") orelse home);
        try shell_env.put("ZDOTDIR", zdotdir);
        // Agents in this terminal run the publr command Desktop ships, the one its sites expect
        // (beside Desktop's own binary in the app), ahead of any other on the PATH.
        const exe = try std.process.executablePathAlloc(io, gpa);
        defer gpa.free(exe);
        try shell_env.put("PUBLR_COMMAND_DIR", std.fs.path.dirname(exe) orelse "");

        var wake: [2]c.fd_t = undefined;
        if (c.pipe(&wake) != 0) return error.NoPipe;
        setNonBlocking(wake[0]);
        setNonBlocking(wake[1]);
        return .{
            .gpa = gpa,
            .io = io,
            .port = port,
            .shell = try gpa.dupeSentinel(u8, env.get("SHELL") orelse "/bin/zsh", 0),
            .home = try gpa.dupeSentinel(u8, home, 0),
            .envp = try shell_env.createPosixBlock(gpa, .{}),
            .wake = wake,
        };
    }

    fn writeZdotdir(io: std.Io, gpa: std.mem.Allocator, dir: []const u8) !void {
        const cwd = std.Io.Dir.cwd();
        try cwd.createDirPath(io, dir);
        for (zdotdir_files) |file| {
            const path = try std.fs.path.join(gpa, &.{ dir, file[0] });
            defer gpa.free(path);
            try cwd.writeFile(io, .{
                .sub_path = path,
                .data = file[1],
            });
        }
    }

    fn run(b: *Bridge) void {
        var polled: std.ArrayList(Polled) = .empty;
        var fds: std.ArrayList(c.pollfd) = .empty;
        while (true) {
            const t = now();
            if (b.listener < 0 and t >= b.next_bind) b.bind(t);
            b.timers(t);
            b.sweep();

            polled.clearRetainingCapacity();
            fds.clearRetainingCapacity();
            b.watch(&polled, &fds) catch {
                std.debug.print("desktop: terminal bridge: out of memory\n", .{});
                break;
            };
            _ = c.poll(fds.items.ptr, @intCast(fds.items.len), b.timeout(now()));

            if (fds.items[0].revents != 0) break;
            for (polled.items, fds.items) |p, fd| {
                if (fd.revents == 0) continue;
                switch (p) {
                    .wake => {},
                    .listener => b.accept(),
                    .client => |cl| b.serveClient(cl, fd.revents),
                    .session => |s| b.serveSession(s, fd.revents),
                }
            }
        }
        polled.deinit(b.gpa);
        fds.deinit(b.gpa);
        b.shutdown();
    }

    fn watch(b: *Bridge, polled: *std.ArrayList(Polled), fds: *std.ArrayList(c.pollfd)) !void {
        try polled.append(b.gpa, .wake);
        try fds.append(b.gpa, .{
            .fd = b.wake[0],
            .events = c.POLL.IN,
            .revents = 0,
        });
        if (b.listener >= 0 and b.clients.items.len < clients_max) {
            try polled.append(b.gpa, .listener);
            try fds.append(b.gpa, .{
                .fd = b.listener,
                .events = c.POLL.IN,
                .revents = 0,
            });
        }
        for (b.clients.items) |cl| {
            try polled.append(b.gpa, .{
                .client = cl,
            });
            try fds.append(b.gpa, .{
                .fd = cl.fd,
                .events = if (cl.out.items.len > 0) c.POLL.IN | c.POLL.OUT else c.POLL.IN,
                .revents = 0,
            });
        }
        for (b.sessions.items) |s| {
            if (s.master < 0) continue;
            try polled.append(b.gpa, .{
                .session = s,
            });
            try fds.append(b.gpa, .{
                .fd = s.master,
                .events = if (s.input.items.len > 0) c.POLL.IN | c.POLL.OUT else c.POLL.IN,
                .revents = 0,
            });
        }
    }

    /// Milliseconds until the next timer, at most a second.
    fn timeout(b: *Bridge, t: i64) c_int {
        var next: i64 = t + 1000;
        if (b.listener < 0) next = @min(next, b.next_bind);
        for (b.sessions.items) |s| {
            if (s.busy.deadline()) |d| next = @min(next, d);
            if (s.grace_at) |d| next = @min(next, d);
            // An ended shell is waited for.
            if (s.master < 0) next = @min(next, t + 50);
        }
        for (b.clients.items) |cl| {
            if (!cl.open) next = @min(next, cl.opened_at + handshake_ms);
        }
        return @intCast(std.math.clamp(next - t, 0, 1000));
    }

    fn bind(b: *Bridge, t: i64) void {
        const fd = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
        if (fd < 0) {
            b.next_bind = t + retry_ms;
            return;
        }
        // No SO_REUSEADDR: an old bridge listening on every address keeps its port.
        if (builtin.os.tag == .macos) {
            const one: c_int = 1;
            _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.NOSIGPIPE, &one, @sizeOf(c_int));
        }
        var addr: c.sockaddr.in = .{
            .port = std.mem.nativeToBig(u16, b.port),
            .addr = std.mem.nativeToBig(u32, 0x7f000001),
        };
        if (c.bind(fd, @ptrCast(&addr), @sizeOf(c.sockaddr.in)) != 0 or c.listen(fd, 16) != 0) {
            const e = c.errno(@as(c_int, -1));
            _ = c.close(fd);
            b.next_bind = t + retry_ms;
            if (!b.said_taken) {
                b.said_taken = true;
                if (e == .ADDRINUSE) {
                    std.debug.print("desktop: terminal bridge: 127.0.0.1:{d} is taken (an old publr-companion `npm start`?); the extension's terminal talks to that one until it is free\n", .{b.port});
                } else {
                    std.debug.print("desktop: terminal bridge: cannot listen on 127.0.0.1:{d}: {t}; trying again\n", .{ b.port, e });
                }
            }
            return;
        }
        setNonBlocking(fd);
        b.listener = fd;
        std.debug.print("desktop: terminal bridge on ws://127.0.0.1:{d}/pty\n", .{b.port});
    }

    fn accept(b: *Bridge) void {
        while (b.clients.items.len < clients_max) {
            const fd = c.accept(b.listener, null, null);
            if (fd < 0) return;
            setNonBlocking(fd);
            if (builtin.os.tag == .macos) {
                const one: c_int = 1;
                _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.NOSIGPIPE, &one, @sizeOf(c_int));
            }
            const cl = b.gpa.create(Client) catch {
                _ = c.close(fd);
                return;
            };
            cl.* = .{
                .fd = fd,
                .opened_at = now(),
            };
            b.clients.append(b.gpa, cl) catch {
                b.gpa.destroy(cl);
                _ = c.close(fd);
                return;
            };
        }
    }

    // ---- timers -------------------------------------------------------------------------

    fn timers(b: *Bridge, t: i64) void {
        // From the end: a shell reaped here leaves the list.
        var i = b.sessions.items.len;
        while (i > 0) {
            i -= 1;
            const s = b.sessions.items[i];
            if (s.busy.tick(t)) b.sendBusy(s);
            if (s.grace_at) |at| if (t >= at) {
                std.debug.print("desktop: terminal session {s} idle {d}s, ending shell {d}\n", .{ s.id()[0..@min(8, s.id_len)], @divTrunc(grace_ms, 1000), s.pid });
                s.grace_at = null;
                b.end(s);
            };
            if (s.ending_since) |since| if (t - since >= end_ms) {
                pty.forceEnd(s.pid);
                s.ending_since = t;
            };
            if (s.master < 0) b.reap(s);
        }
        for (b.clients.items) |cl| {
            if (!cl.open and !cl.closing and t - cl.opened_at >= handshake_ms) cl.dead = true;
        }
    }

    /// Frees what has gone: clients closed, shells ended and reported.
    fn sweep(b: *Bridge) void {
        var i: usize = 0;
        while (i < b.clients.items.len) {
            const cl = b.clients.items[i];
            if (cl.closing and cl.out.items.len == 0) cl.dead = true;
            if (!cl.dead) {
                i += 1;
                continue;
            }
            _ = b.clients.swapRemove(i);
            b.detach(cl);
            _ = c.close(cl.fd);
            cl.in.deinit(b.gpa);
            cl.out.deinit(b.gpa);
            cl.message.deinit(b.gpa);
            b.gpa.destroy(cl);
        }
    }

    // ---- sessions -----------------------------------------------------------------------

    fn find(b: *Bridge, id: []const u8) ?*Session {
        for (b.sessions.items) |s| if (s.listed and std.mem.eql(u8, s.id(), id)) return s;
        return null;
    }

    fn spawnSession(b: *Bridge, id: []const u8, cols: u16, rows: u16, cwd: []const u8) !*Session {
        const cwd_z = try b.gpa.dupeSentinel(u8, cwd, 0);
        defer b.gpa.free(cwd_z);
        const argv = [_:null]?[*:0]const u8{ b.shell.ptr, "-l" };
        const p = try pty.spawn(&argv, b.envp.slice.ptr, cwd_z.ptr, b.home.ptr, cols, rows);
        const s = b.gpa.create(Session) catch |e| {
            pty.hangUp(p.pid);
            _ = c.close(p.master);
            return e;
        };
        s.* = .{
            .id_buf = undefined,
            .id_len = id.len,
            .pid = p.pid,
            .master = p.master,
        };
        @memcpy(s.id_buf[0..id.len], id);
        try b.sessions.append(b.gpa, s);
        std.debug.print("desktop: terminal session {s} shell {d} started ({d}x{d}) in {s}\n", .{ id[0..8], p.pid, cols, rows, cwd });
        return s;
    }

    /// Hangs up on the shell; it is reaped (and its client told) once it has ended.
    fn end(b: *Bridge, s: *Session) void {
        _ = b;
        s.listed = false;
        s.grace_at = null;
        if (s.ending_since != null) return;
        pty.hangUp(s.pid);
        s.ending_since = now();
        if (s.master >= 0) {
            _ = c.close(s.master);
            s.master = -1;
        }
    }

    fn reap(b: *Bridge, s: *Session) void {
        const code = pty.reap(s.pid) orelse return;
        std.debug.print("desktop: terminal session {s} shell {d} ended {d}\n", .{ s.id()[0..8], s.pid, code });
        if (s.client) |cl| {
            var buf: [64]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "{{\"t\":\"exit\",\"code\":{d}}}", .{code}) catch unreachable;
            b.send(cl, .text, msg);
            b.sendClose(cl);
            cl.session = null;
        }
        for (b.sessions.items, 0..) |x, i| if (x == s) {
            _ = b.sessions.swapRemove(i);
            break;
        };
        for (s.chunks.items) |chunk| b.gpa.free(chunk);
        s.chunks.deinit(b.gpa);
        s.input.deinit(b.gpa);
        b.gpa.destroy(s);
    }

    fn serveSession(b: *Bridge, s: *Session, revents: i16) void {
        if (revents & c.POLL.OUT != 0) b.flushInput(s);
        if (revents & (c.POLL.IN | c.POLL.HUP | c.POLL.ERR) == 0) return;
        var buf: [64 * 1024]u8 = undefined;
        var rounds: usize = 0;
        while (s.master >= 0 and rounds < 16) : (rounds += 1) {
            const n = c.read(s.master, &buf, buf.len);
            if (n < 0 and wouldBlock(n)) return;
            if (n <= 0) {
                // The shell is gone (or going): wait for it.
                _ = c.close(s.master);
                s.master = -1;
                s.listed = false;
                s.grace_at = null;
                return;
            }
            b.output(s, buf[0..@intCast(n)]);
        }
    }

    fn output(b: *Bridge, s: *Session, data: []const u8) void {
        if (b.gpa.dupe(u8, data)) |chunk| {
            if (s.chunks.append(b.gpa, chunk)) {
                s.size += chunk.len;
                while (s.size > replay_max and s.chunks.items.len > 1) {
                    const old = s.chunks.orderedRemove(0);
                    s.size -= old.len;
                    b.gpa.free(old);
                }
            } else |_| b.gpa.free(chunk);
        } else |_| {}
        if (s.client) |cl| b.send(cl, .binary, data);
        if (s.busy.output(now(), data)) b.sendBusy(s);
    }

    fn write(b: *Bridge, s: *Session, data: []const u8) void {
        if (s.master < 0) return;
        s.input.appendSlice(b.gpa, data) catch return;
        b.flushInput(s);
    }

    fn flushInput(b: *Bridge, s: *Session) void {
        _ = b;
        while (s.input.items.len > 0 and s.master >= 0) {
            const n = c.write(s.master, s.input.items.ptr, s.input.items.len);
            if (n < 0) {
                if (wouldBlock(n)) return;
                s.input.clearRetainingCapacity();
                return;
            }
            const sent: usize = @intCast(n);
            std.mem.copyForwards(u8, s.input.items[0 .. s.input.items.len - sent], s.input.items[sent..]);
            s.input.shrinkRetainingCapacity(s.input.items.len - sent);
        }
    }

    fn sendBusy(b: *Bridge, s: *Session) void {
        const cl = s.client orelse return;
        b.send(cl, .text, if (s.busy.busy) "{\"t\":\"busy\",\"busy\":true}" else "{\"t\":\"busy\",\"busy\":false}");
    }

    // ---- clients ------------------------------------------------------------------------

    /// The client went: its shell waits `grace_ms` for another.
    fn detach(b: *Bridge, cl: *Client) void {
        _ = b;
        const s = cl.session orelse return;
        cl.session = null;
        if (s.client != cl) return;
        s.client = null;
        if (s.listed) s.grace_at = now() + grace_ms;
    }

    fn serveClient(b: *Bridge, cl: *Client, revents: i16) void {
        if (revents & c.POLL.OUT != 0) b.flush(cl);
        if (revents & (c.POLL.IN | c.POLL.HUP | c.POLL.ERR) == 0) return;
        var buf: [64 * 1024]u8 = undefined;
        const n = c.read(cl.fd, &buf, buf.len);
        if (n < 0 and wouldBlock(n)) return;
        if (n <= 0) {
            cl.dead = true;
            return;
        }
        if (cl.closing) return;
        cl.in.appendSlice(b.gpa, buf[0..@intCast(n)]) catch {
            cl.dead = true;
            return;
        };
        if (!cl.open) {
            b.handshake(cl);
            if (!cl.open) return;
        }
        b.frames(cl);
    }

    fn handshake(b: *Bridge, cl: *Client) void {
        const end_at = websocket.headEnd(cl.in.items) orelse {
            if (cl.in.items.len > head_max) b.answer(cl, "431 Request Header Fields Too Large", "");
            return;
        };
        const r = websocket.parseRequest(cl.in.items[0..end_at]) catch return b.answer(cl, "400 Bad Request", "");
        if (!r.isUpgrade()) {
            // The extension asks whether the bridge is up with a plain request.
            if (std.mem.eql(u8, r.method, "GET") or std.mem.eql(u8, r.method, "HEAD")) return b.answer(cl, "200 OK", "Publr Desktop terminal bridge\n");
            return b.answer(cl, "405 Method Not Allowed", "");
        }
        if (!std.mem.eql(u8, r.path(), "/pty") or !originAllowed(r.origin)) {
            std.debug.print("desktop: terminal bridge refused {s} from {s}\n", .{ r.path(), r.origin orelse "no origin" });
            return b.answer(cl, "403 Forbidden", "");
        }
        var accept_buf: [28]u8 = undefined;
        const accept_key = websocket.acceptKey(r.key.?, &accept_buf);
        var head: [256]u8 = undefined;
        const response = std.fmt.bufPrint(&head, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\n\r\n", .{accept_key}) catch unreachable;
        b.queue(cl, response);
        cl.open = true;

        var target_buf: [4096]u8 = undefined;
        const target_len = @min(r.target.len, target_buf.len);
        @memcpy(target_buf[0..target_len], r.target[0..target_len]);
        const rest = cl.in.items.len - end_at;
        std.mem.copyForwards(u8, cl.in.items[0..rest], cl.in.items[end_at..]);
        cl.in.shrinkRetainingCapacity(rest);
        b.attach(cl, target_buf[0..target_len]);
    }

    /// A plain HTTP answer, then the connection is closed.
    fn answer(b: *Bridge, cl: *Client, status: []const u8, body: []const u8) void {
        var head: [256]u8 = undefined;
        const text = std.fmt.bufPrint(&head, "HTTP/1.1 {s}\r\nContent-Type: text/plain\r\nContent-Length: {d}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n", .{ status, body.len }) catch unreachable;
        b.queue(cl, text);
        b.queue(cl, body);
        cl.closing = true;
    }

    fn attach(b: *Bridge, cl: *Client, target: []const u8) void {
        var buf: [4096]u8 = undefined;
        const cols = size(websocket.queryValue(target, "cols", &buf), 100);
        const rows = size(websocket.queryValue(target, "rows", &buf), 30);
        var wanted_buf: [64]u8 = undefined;
        const wanted = websocket.queryValue(target, "session", &wanted_buf) orelse "";
        const t = now();

        var resumed = false;
        const s = if (b.find(wanted)) |found| s: {
            resumed = true;
            found.grace_at = null;
            // A second client takes over; the shell has one screen.
            if (found.client) |old| {
                old.session = null;
                b.sendClose(old);
            }
            found.busy.resized(t);
            if (found.master >= 0) pty.resize(found.master, cols, rows);
            break :s found;
        } else s: {
            var id_buf: [36]u8 = undefined;
            const id = if (validId(wanted)) wanted else uuid(b.io, &id_buf);
            const cwd_param = websocket.queryValue(target, "cwd", &buf) orelse "";
            const cwd = if (std.fs.path.isAbsolute(cwd_param)) cwd_param else b.home;
            break :s b.spawnSession(id, cols, rows, cwd) catch |e| {
                std.debug.print("desktop: terminal bridge: no shell: {t}\n", .{e});
                b.send(cl, .text, "{\"t\":\"exit\",\"code\":127}");
                b.sendClose(cl);
                return;
            };
        };
        s.client = cl;
        cl.session = s;

        var hello: [128]u8 = undefined;
        b.send(cl, .text, std.fmt.bufPrint(&hello, "{{\"t\":\"hello\",\"session\":\"{s}\",\"resumed\":{s}}}", .{ s.id(), if (resumed) "true" else "false" }) catch unreachable);
        if (resumed) for (s.chunks.items) |chunk| b.send(cl, .binary, chunk);
        if (s.busy.busy) b.sendBusy(s);
    }

    fn frames(b: *Bridge, cl: *Client) void {
        var at: usize = 0;
        defer {
            const rest = cl.in.items.len - at;
            std.mem.copyForwards(u8, cl.in.items[0..rest], cl.in.items[at..]);
            cl.in.shrinkRetainingCapacity(rest);
        }
        while (!cl.closing and !cl.dead) {
            const parsed = websocket.parseFrame(cl.in.items[at..], message_max) catch {
                b.sendClose(cl);
                return;
            };
            const f = parsed orelse return;
            at += f.len;
            switch (f.opcode) {
                .ping => b.send(cl, .pong, f.payload),
                .pong => {},
                .close => b.sendClose(cl),
                .text, .binary => {
                    cl.message.clearRetainingCapacity();
                    cl.message_opcode = f.opcode;
                    if (f.fin) {
                        b.message(cl, f.opcode, f.payload);
                    } else {
                        cl.message.appendSlice(b.gpa, f.payload) catch return b.sendClose(cl);
                    }
                },
                .continuation => {
                    if (cl.message.items.len + f.payload.len > message_max) return b.sendClose(cl);
                    cl.message.appendSlice(b.gpa, f.payload) catch return b.sendClose(cl);
                    if (f.fin) {
                        b.message(cl, cl.message_opcode, cl.message.items);
                        cl.message.clearRetainingCapacity();
                    }
                },
                _ => b.sendClose(cl),
            }
        }
    }

    fn message(b: *Bridge, cl: *Client, opcode: websocket.Opcode, payload: []const u8) void {
        const s = cl.session orelse return;
        if (opcode == .binary) return b.write(s, payload);
        const parsed = std.json.parseFromSlice(std.json.Value, b.gpa, payload, .{}) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) return;
        const msg = parsed.value.object;
        const t = msg.get("t") orelse return;
        if (t != .string) return;
        if (std.mem.eql(u8, t.string, "kill")) {
            // The client is done with this shell (agent switch / new shell): ended now rather
            // than after the grace period; the client hears `exit` once it has.
            std.debug.print("desktop: terminal session {s} ended by its client (shell {d})\n", .{ s.id()[0..8], s.pid });
            b.end(s);
        } else if (std.mem.eql(u8, t.string, "in")) {
            const d = msg.get("d") orelse return;
            if (d != .string) return;
            const src = msg.get("src");
            const from_page = src != null and src.? == .string and std.mem.eql(u8, src.?.string, "page");
            if (!from_page) s.busy.typed(now());
            b.write(s, d.string);
        } else if (std.mem.eql(u8, t.string, "rs")) {
            const cols = number(msg.get("c")) orelse return;
            const rows = number(msg.get("r")) orelse return;
            s.busy.resized(now());
            if (s.master >= 0) pty.resize(s.master, cols, rows);
        }
    }

    fn send(b: *Bridge, cl: *Client, opcode: websocket.Opcode, payload: []const u8) void {
        if (!cl.open or cl.closing or cl.dead) return;
        var head: [10]u8 = undefined;
        b.queue(cl, websocket.frameHeader(&head, opcode, payload.len));
        b.queue(cl, payload);
    }

    fn sendClose(b: *Bridge, cl: *Client) void {
        b.send(cl, .close, &.{ 0x03, 0xe8 });
        cl.closing = true;
    }

    fn queue(b: *Bridge, cl: *Client, bytes: []const u8) void {
        if (cl.dead) return;
        if (cl.out.items.len + bytes.len > out_max) {
            cl.dead = true;
            return;
        }
        cl.out.appendSlice(b.gpa, bytes) catch {
            cl.dead = true;
            return;
        };
        b.flush(cl);
    }

    fn flush(b: *Bridge, cl: *Client) void {
        _ = b;
        while (cl.out.items.len > 0) {
            const n = c.write(cl.fd, cl.out.items.ptr, cl.out.items.len);
            if (n < 0) {
                if (!wouldBlock(n)) cl.dead = true;
                return;
            }
            const sent: usize = @intCast(n);
            std.mem.copyForwards(u8, cl.out.items[0 .. cl.out.items.len - sent], cl.out.items[sent..]);
            cl.out.shrinkRetainingCapacity(cl.out.items.len - sent);
        }
    }

    /// Desktop quits: every shell is hung up on, and killed if it has not ended in a moment.
    fn shutdown(b: *Bridge) void {
        if (b.listener >= 0) _ = c.close(b.listener);
        for (b.clients.items) |cl| _ = c.close(cl.fd);
        for (b.sessions.items) |s| {
            pty.hangUp(s.pid);
            if (s.master >= 0) _ = c.close(s.master);
            s.master = -1;
        }
        const deadline = now() + 1000;
        while (now() < deadline) {
            var left: usize = 0;
            for (b.sessions.items) |s| {
                if (s.pid == 0) continue;
                if (pty.reap(s.pid) != null) s.pid = 0 else left += 1;
            }
            if (left == 0) break;
            var none: [1]c.pollfd = undefined;
            _ = c.poll(&none, 0, 20);
        }
        for (b.sessions.items) |s| if (s.pid != 0) {
            pty.forceEnd(s.pid);
            _ = pty.reap(s.pid);
        };
    }
};

fn size(text: ?[]const u8, default: u16) u16 {
    const n = std.fmt.parseInt(u16, text orelse return default, 10) catch return default;
    if (n == 0) return default;
    return @min(n, 1000);
}

fn number(v: ?std.json.Value) ?u16 {
    const n: f64 = switch (v orelse return null) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => return null,
    };
    if (!(n >= 1)) return null;
    return @intFromFloat(@min(n, 1000));
}

/// A session id a client may choose: 8 to 64 letters, digits, `_` and `-`.
fn validId(id: []const u8) bool {
    if (id.len < 8 or id.len > 64) return false;
    for (id) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '-') return false;
    return true;
}

fn uuid(io: std.Io, out: *[36]u8) []const u8 {
    var r: [16]u8 = undefined;
    io.random(&r);
    r[6] = (r[6] & 0x0f) | 0x40;
    r[8] = (r[8] & 0x3f) | 0x80;
    const hex = std.fmt.bytesToHex(r, .lower);
    _ = std.fmt.bufPrint(out, "{s}-{s}-{s}-{s}-{s}", .{ hex[0..8], hex[8..12], hex[12..16], hex[16..20], hex[20..32] }) catch unreachable;
    return out;
}

const testing = std.testing;

test "only the Publr extension may have a shell" {
    try testing.expect(originAllowed("chrome-extension://pglbjgoogeeiidalmpnbicncmkplpfad"));
    try testing.expect(!originAllowed(null));
    try testing.expect(!originAllowed(""));
    try testing.expect(!originAllowed("null"));
    try testing.expect(!originAllowed("chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"));
    try testing.expect(!originAllowed("chrome-extension://pglbjgoogeeiidalmpnbicncmkplpfadx"));
    try testing.expect(!originAllowed("chrome-extension://pglbjgoogeeiidalmpnbicncmkplpfa"));
    try testing.expect(!originAllowed("http://localhost:7342"));
    try testing.expect(!originAllowed("http://127.0.0.1:7342"));
    try testing.expect(!originAllowed("https://evil.example"));
    try testing.expect(!originAllowed("moz-extension://pglbjgoogeeiidalmpnbicncmkplpfad"));
}

test "session ids and sizes from the query" {
    try testing.expect(validId("0b6e7c1a-1234-4bcd-8def-0123456789ab"));
    try testing.expect(validId("abc_defg"));
    try testing.expect(!validId("short"));
    try testing.expect(!validId("has space in it"));
    try testing.expect(!validId("../../etc/passwd"));
    try testing.expectEqual(@as(u16, 100), size(null, 100));
    try testing.expectEqual(@as(u16, 100), size("0", 100));
    try testing.expectEqual(@as(u16, 100), size("x", 100));
    try testing.expectEqual(@as(u16, 80), size("80", 100));
    try testing.expectEqual(@as(u16, 1000), size("5000", 100));
    try testing.expectEqual(@as(?u16, 80), number(.{
        .integer = 80,
    }));
    try testing.expectEqual(@as(?u16, 24), number(.{
        .float = 24.7,
    }));
    try testing.expectEqual(null, number(.{
        .integer = 0,
    }));
}

test {
    _ = websocket;
    _ = @import("busy.zig");
    _ = pty;
}
