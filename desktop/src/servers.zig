//! Sites on servers: self-hosted Publr sites, on their owners' servers, opened by address.
//! Desktop keeps their addresses (its state file `servers`, one a line); the sign-in is the
//! `publr` command's (`publr login <address> --scope admin`), its token in the command's
//! `credentials` beside every other sign-in, so agents in a terminal share it. Opening one
//! asks the site for a one-time link (`sign_on.issue`) that lands in its admin signed in.
//! Desktop never runs, updates or changes such a site.

const std = @import("std");
const platform = @import("platform");
const core = @import("publr_cli");
const remote = @import("remote.zig");
const syncing = @import("sync.zig");

/// The most sites kept on servers.
pub const listed_max: u32 = 256;
/// How long a sign-in waits for its person in the browser: core's ten minutes, and a little.
const login_s_max: i64 = 11 * 60;
const reply_bytes_max: u32 = 64 * 1024;

pub const Servers = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    /// The `publr` command Desktop carries.
    publr: []const u8,
    /// The state file holding the addresses.
    path: []const u8,
    /// Something Home shows changed.
    changed: *const fn () void,
    /// A sign-in finished: the site's address, to open its tab.
    added: *const fn (address: []const u8) void,
    /// Print the approve link instead of opening the browser (tests drive the browser).
    no_browser: bool = false,
    /// The sites' addresses, as the command keeps them (`https://shop.example.com`).
    list: std.ArrayList([]u8) = .empty,
    /// Which of them this computer holds a sign-in for, read with the list.
    signed: std.ArrayList(bool) = .empty,
    /// A sign-in waiting in the browser now: the address typed.
    adding: ?[]u8 = null,
    /// Why the last sign-in failed, as the sheet says it; null when it did not.
    problem: ?[]u8 = null,

    /// The list as it was kept, and which are signed in.
    pub fn load(self: *Servers) void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const saved = std.Io.Dir.cwd().readFileAlloc(self.io, self.path, arena.allocator(), .limited(64 * 1024)) catch "";
        var lines = std.mem.tokenizeScalar(u8, saved, '\n');
        while (lines.next()) |line| {
            const address = std.mem.trim(u8, line, " \r\t");
            if (address.len == 0 or self.find(address) != null) continue;
            if (self.list.items.len == listed_max) break;
            self.list.append(self.gpa, self.gpa.dupe(u8, address) catch return) catch return;
        }
        self.readSignIns();
    }

    /// Which sites hold a sign-in here: read again after the command changed `credentials`.
    pub fn readSignIns(self: *Servers) void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        self.signed.resize(self.gpa, self.list.items.len) catch return;
        for (self.list.items, self.signed.items) |address, *held| {
            held.* = remote.tokenFor(self.io, arena.allocator(), self.env, address) != null;
        }
    }

    pub fn find(self: *const Servers, address: []const u8) ?usize {
        for (self.list.items, 0..) |held, i| if (sameSite(held, address)) return i;
        return null;
    }

    pub fn signedIn(self: *const Servers, i: usize) bool {
        return i < self.signed.items.len and self.signed.items[i];
    }

    fn save(self: *Servers) void {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(self.gpa);
        for (self.list.items) |address| {
            out.appendSlice(self.gpa, address) catch return;
            out.append(self.gpa, '\n') catch return;
        }
        std.Io.Dir.cwd().writeFile(self.io, .{
            .sub_path = self.path,
            .data = out.items,
        }) catch |e| std.debug.print("desktop: keeping the servers' list: {t}\n", .{e});
    }

    fn keep(self: *Servers, address: []const u8) void {
        if (self.find(address) == null and self.list.items.len < listed_max) {
            const owned = self.gpa.dupe(u8, address) catch return;
            self.list.append(self.gpa, owned) catch return self.gpa.free(owned);
            self.save();
        }
        self.readSignIns();
    }

    /// Signs this computer in to the site at `typed` (an address as the person typed it):
    /// the site's approve page opens in the browser; `added` hears once it was approved,
    /// `problem` says why not otherwise.
    pub fn add(self: *Servers, typed: []const u8) void {
        if (self.adding != null) return;
        self.clearProblem();
        const address = std.mem.trim(u8, typed, " \t\r\n");
        if (address.len == 0) return;
        const job = self.gpa.create(Job) catch return;
        job.* = .{
            .servers = self,
            .command = .login,
            .address = self.gpa.dupe(u8, address) catch return self.gpa.destroy(job),
        };
        self.adding = self.gpa.dupe(u8, address) catch null;
        platform.spawn(Job.run, .{job}) catch {
            self.gpa.free(job.address);
            self.gpa.destroy(job);
            self.stopAdding();
        };
        self.changed();
    }

    /// Signs this computer out of the site (its device revoked there) and forgets it here.
    pub fn remove(self: *Servers, address: []const u8) void {
        const i = self.find(address) orelse return;
        const job = self.gpa.create(Job) catch return;
        job.* = .{
            .servers = self,
            .command = .logout,
            .address = self.gpa.dupe(u8, self.list.items[i]) catch return self.gpa.destroy(job),
        };
        self.gpa.free(self.list.orderedRemove(i));
        if (i < self.signed.items.len) _ = self.signed.orderedRemove(i);
        self.save();
        platform.spawn(Job.run, .{job}) catch {
            self.gpa.free(job.address);
            self.gpa.destroy(job);
        };
        self.changed();
    }

    /// A one-time link into the site's admin for this computer's device (`sign_on.issue`),
    /// given to `done` on the main thread; null when the site made none (an older Publr, the
    /// admin not allowed, the site unreachable): its own login then.
    pub fn link(self: *Servers, address: []const u8, done: *const fn (address: []const u8, url: ?[]const u8) void) void {
        const job = self.gpa.create(Job) catch return;
        job.* = .{
            .servers = self,
            .command = .link,
            .address = self.gpa.dupe(u8, address) catch return self.gpa.destroy(job),
            .linked = done,
        };
        platform.spawn(Job.run, .{job}) catch {
            self.gpa.free(job.address);
            self.gpa.destroy(job);
        };
    }

    pub fn clearProblem(self: *Servers) void {
        if (self.problem) |p| self.gpa.free(p);
        self.problem = null;
    }

    fn stopAdding(self: *Servers) void {
        if (self.adding) |a| self.gpa.free(a);
        self.adding = null;
    }
};

/// One address, however it was written: scheme, case and a trailing slash aside.
pub fn sameSite(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(hostOf(a), hostOf(b));
}

/// `shop.example.com` (with its port, if any) from `https://shop.example.com/`.
pub fn hostOf(address: []const u8) []const u8 {
    const rest = if (std.mem.indexOf(u8, address, "://")) |at| address[at + 3 ..] else address;
    const end = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
    return rest[0..end];
}

/// The device's name on the site's Devices page: "Publr Desktop on Ada's MacBook", the
/// computer's name as its settings give it (a hostname can be a bare IP address).
fn deviceName(s: *const Servers, buf: []u8) []const u8 {
    var host_buf: [std.posix.HOST_NAME_MAX]u8 = undefined;
    var named: []const u8 = std.posix.gethostname(&host_buf) catch "this computer";
    var said: ?[]u8 = null;
    defer if (said) |text| s.gpa.free(text);
    if (@import("builtin").os.tag == .macos) if (std.process.run(s.gpa, s.io, .{
        .argv = &.{ "/usr/sbin/scutil", "--get", "ComputerName" },
    })) |result| {
        s.gpa.free(result.stderr);
        said = result.stdout;
        const own = std.mem.trim(u8, result.stdout, " \r\n\t");
        if (own.len > 0) named = own;
    } else |_| {};
    const trimmed = if (std.mem.endsWith(u8, named, ".local")) named[0 .. named.len - ".local".len] else named;
    return std.fmt.bufPrint(buf, "Publr Desktop on {s}", .{trimmed[0..@min(trimmed.len, 48)]}) catch "Publr Desktop";
}

/// The address `publr login` signed in to, from its `✓ email · address · scope` line.
fn signedAddress(out: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "✓ ")) continue;
        var parts = std.mem.splitSequence(u8, line["✓ ".len..], " · ");
        _ = parts.next() orelse continue;
        const address = parts.next() orelse continue;
        if (address.len > 0) return address;
    }
    return null;
}

/// What the sheet says for the command's last word.
fn problemOf(said: []const u8) []const u8 {
    const reason = syncing.reasonOf(said);
    if (std.mem.indexOf(u8, reason, "denied") != null) return "It was denied in the browser.";
    if (std.mem.indexOf(u8, reason, "expired") != null) return "Ten minutes passed without an answer. Add it again.";
    if (std.mem.indexOf(u8, said, "plain http") != null) return "That address answers plain http, not https.";
    if (std.mem.indexOf(u8, reason, "not an address") != null) return "That is not an address.";
    if (reason.len == 0) return "No Publr answered at that address.";
    return reason;
}

const Job = struct {
    servers: *Servers,
    command: enum { login, logout, link },
    address: []u8,
    linked: ?*const fn (address: []const u8, url: ?[]const u8) void = null,
    ok: bool = false,
    /// `login`: the address the command signed in to; `link`: the link.
    result: []u8 = &.{},
    why: []u8 = &.{},

    fn run(job: *Job) void {
        job.exec() catch |e| std.debug.print("desktop: server {s} {t}: {t}\n", .{ job.address, job.command, e });
        platform.runOnMain(job, finish);
    }

    fn exec(job: *Job) !void {
        const s = job.servers;
        switch (job.command) {
            .login => {
                var nb: [160]u8 = undefined;
                const name = deviceName(s, &nb);
                const argv: []const []const u8 = if (s.no_browser)
                    &.{ s.publr, "login", job.address, "--scope", "admin", "--name", name, "--no-browser" }
                else
                    &.{ s.publr, "login", job.address, "--scope", "admin", "--name", name };
                const result = try std.process.run(s.gpa, s.io, .{
                    .argv = argv,
                    .environ_map = s.env,
                    .timeout = .{
                        .duration = .{
                            .raw = .fromSeconds(login_s_max),
                            .clock = .awake,
                        },
                    },
                });
                defer s.gpa.free(result.stdout);
                defer s.gpa.free(result.stderr);
                if (s.no_browser) std.debug.print("desktop: publr login: {s}", .{result.stdout});
                const exited = result.term == .exited and result.term.exited == 0;
                if (exited) if (signedAddress(result.stdout)) |address| {
                    job.result = try s.gpa.dupe(u8, address);
                    job.ok = true;
                    return;
                };
                std.debug.print("desktop: publr login {s}: {s}{s}\n", .{ job.address, result.stdout, result.stderr });
                job.why = try s.gpa.dupe(u8, problemOf(result.stderr));
            },
            .logout => {
                const result = try std.process.run(s.gpa, s.io, .{
                    .argv = &.{ s.publr, "logout", job.address },
                    .environ_map = s.env,
                });
                s.gpa.free(result.stdout);
                s.gpa.free(result.stderr);
                job.ok = true;
            },
            .link => {
                var arena: std.heap.ArenaAllocator = .init(s.gpa);
                defer arena.deinit();
                const a = arena.allocator();
                const token = remote.tokenFor(s.io, a, s.env, job.address) orelse return;
                const base = std.mem.trimEnd(u8, job.address, "/");
                const reply = try core.remote.post(s.io, a, .{
                    .url = try std.fmt.allocPrint(a, "{s}/api/sign_on.issue", .{base}),
                    .payload = "{}",
                    .token = token,
                });
                if (reply.status != .ok or reply.body.len > reply_bytes_max) {
                    std.debug.print("desktop: {s} made no sign-in link: {d}\n", .{ job.address, @intFromEnum(reply.status) });
                    return;
                }
                // `{ "result": { "path", "expires_at" }, "meta": {} }`, as `/api/` answers.
                const Issued = struct {
                    result: struct {
                        path: []const u8 = "",
                    } = .{},
                };
                const issued = try std.json.parseFromSliceLeaky(Issued, a, reply.body, .{
                    .ignore_unknown_fields = true,
                });
                if (!std.mem.startsWith(u8, issued.result.path, "/auth/sign-on?code=")) return;
                job.result = try std.fmt.allocPrint(s.gpa, "{s}{s}", .{ base, issued.result.path });
                job.ok = true;
            },
        }
    }

    fn finish(ctx: ?*anyopaque) callconv(.c) void {
        const job: *Job = @ptrCast(@alignCast(ctx));
        const s = job.servers;
        defer {
            s.gpa.free(job.address);
            s.gpa.free(job.result);
            s.gpa.free(job.why);
            s.gpa.destroy(job);
        }
        switch (job.command) {
            .login => {
                s.stopAdding();
                if (job.ok) {
                    s.keep(job.result);
                    s.added(job.result);
                } else {
                    s.clearProblem();
                    s.problem = s.gpa.dupe(u8, if (job.why.len > 0) job.why else "No Publr answered at that address.") catch null;
                }
                s.changed();
            },
            .logout => {
                s.readSignIns();
                s.changed();
            },
            .link => if (job.linked) |done| done(job.address, if (job.ok) job.result else null),
        }
    }
};

test "the address a sign-in names, and one site however it is written" {
    try std.testing.expectEqualStrings(
        "https://shop.example.com",
        signedAddress("✓ ada@example.com · https://shop.example.com · admin\n").?,
    );
    try std.testing.expect(signedAddress("Open https://x/admin to sign in.\n") == null);
    try std.testing.expect(sameSite("https://Shop.example.com/", "shop.example.com"));
    try std.testing.expect(!sameSite("https://shop.example.com:8443", "shop.example.com"));
    try std.testing.expectEqualStrings("shop.example.com:8443", hostOf("http://shop.example.com:8443/admin"));
}
