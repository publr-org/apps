//! Deploying a local site to Publr Cloud, off the main thread: `publr deploy`, the command
//! Desktop carries, run in the site's folder. It makes the project on Cloud first (Cloud shows
//! it arriving), exports the site with its own Publr, uploads it, and links the folder
//! (`cloud.json`); its `--progress json` records say how far it is (`move.zig`).

const std = @import("std");
const platform = @import("platform");
const moving = @import("move.zig");
const i18n = @import("i18n.zig");
const translated = i18n.translated;

pub const Job = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    /// The `publr` command Desktop carries.
    publr: []const u8,
    site_dir: []const u8,
    base: []const u8,
    token: []const u8,
    space: []const u8,
    /// The site's name on this Mac: the key its steps are told by.
    name: []const u8,
    slug: []const u8,
    /// The live site's and its admin's addresses, or what went wrong.
    address: []const u8 = "",
    admin: []const u8 = "",
    problem: ?[]const u8 = null,
    project: []const u8 = "",
    project_id: []const u8 = "",
    arena: std.heap.ArenaAllocator,
    /// Each step and its bytes, on the main thread.
    told: *const fn (name: []const u8, state: moving.State) void,
    /// The end, on the main thread.
    done: *const fn (job: *Job) void,

    pub fn start(self: *Job) !void {
        try platform.spawn(run, .{self});
    }

    fn run(self: *Job) void {
        self.steps() catch |e| {
            if (self.problem == null) self.problem = switch (e) {
                error.OutOfMemory => translated("Desktop ran out of memory."),
                else => translated("Publr Cloud could not be reached."),
            };
        };
        platform.runOnMain(self, finish);
    }

    fn finish(ctx: ?*anyopaque) callconv(.c) void {
        const self: *Job = @ptrCast(@alignCast(ctx));
        self.done(self);
    }

    /// `publr deploy --progress json --no-open` in the site's folder, the command Desktop
    /// carries; its records drive the dashboard, its last one says how it ended.
    fn steps(self: *Job) !void {
        const a = self.arena.allocator();
        var env = try self.env.clone(a);
        try env.put("PUBLR_CLOUD_TOKEN", self.token);

        var child = try std.process.spawn(self.io, .{
            .argv = &.{
                self.publr,   "deploy",
                "--space",    self.space,
                "--slug",     self.slug,
                "--name",     self.name,
                "--cloud",    self.base,
                "--progress", "json",
                "--no-open",
            },
            .cwd = .{
                .path = self.site_dir,
            },
            .environ_map = &env,
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .pipe,
        });
        var buffer: [4096]u8 = undefined;
        var reader = child.stdout.?.readerStreaming(self.io, &buffer);
        const last = moving.follow(self.gpa, a, &reader.interface, self.name, self.told);
        var errors: [4096]u8 = undefined;
        var err_reader = child.stderr.?.readerStreaming(self.io, &errors);
        const said = err_reader.interface.allocRemaining(a, .limited(1 << 16)) catch "";
        const term = try child.wait(self.io);
        if (last) |record| if (std.mem.eql(u8, record.phase, "ready")) {
            self.address = record.address;
            self.admin = record.admin;
            self.project = record.project;
            self.project_id = record.project_id;
        };
        if (term == .exited and term.exited == 0 and self.address.len > 0) return;
        if (said.len > 0) std.debug.print("desktop: publr deploy: {s}\n", .{said});
        if (last) |record| if (record.problem.len > 0) {
            const known = problemFor(record.problem);
            self.problem = if (known.len > 0) known else record.problem;
            return;
        };
        // The command's first line says why; its last only names the error.
        var lines = std.mem.tokenizeScalar(u8, said, '\n');
        const first = std.mem.trim(u8, lines.next() orelse "", " \r\t");
        self.problem = if (first.len > 0) first else translated("The site could not be deployed.");
    }
};

/// Cloud's reason in Desktop's words, in the language spoken now; empty for one it does not
/// name.
fn problemFor(code: []const u8) []const u8 {
    const Code = enum {
        Conflict,
        Invalid,
        NotFound,
        NoUpload,
        NotASite,
        NewerSite,
        Unverified,
        Unavailable,
    };
    const known = std.meta.stringToEnum(Code, code) orelse return "";
    return switch (known) {
        .Conflict => translated("That address was just taken. Pick another."),
        .Invalid => translated("That address cannot be used. Pick another."),
        .NotFound => translated("That space is not yours any more."),
        .NoUpload => translated("The upload was lost. Try again."),
        .NotASite => translated("Publr Cloud could not read the packed site."),
        .NewerSite => translated("This site was made by a newer Publr than Publr Cloud runs."),
        .Unverified => translated("Verify your email address first (Publr Cloud sent you a link)."),
        .Unavailable => translated("Publr Cloud cannot start sites right now. Try again in a moment."),
    };
}

/// A job run with `publr` standing in as a script that prints `records` and exits `code`.
fn tryDeploy(records: []const u8, code: u8) !struct {
    Job,
    std.heap.ArenaAllocator,
} {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    const script = try std.fmt.allocPrint(std.testing.allocator, "#!/bin/sh\ncat <<'END'\n{s}END\nexit {d}\n", .{ records, code });
    defer std.testing.allocator.free(script);
    try tmp.dir.writeFile(io, .{
        .sub_path = "publr",
        .data = script,
        .flags = .{
            .permissions = .executable_file,
        },
    });
    const folder = try tmp.dir.realPathFileAlloc(io, ".", std.testing.allocator);
    defer std.testing.allocator.free(folder);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    const a = arena.allocator();
    const env = try a.create(std.process.Environ.Map);
    env.* = .init(a);
    var job: Job = .{
        .gpa = std.testing.allocator,
        .io = io,
        .env = env,
        .publr = try std.fs.path.join(a, &.{ folder, "publr" }),
        .site_dir = try a.dupe(u8, folder),
        .base = "http://cloud.test",
        .token = "t",
        .space = "s",
        .name = "n",
        .slug = "x",
        .arena = .init(a),
        .told = undefined,
        .done = undefined,
    };
    job.steps() catch {};
    return .{ job, arena };
}

test "a deploy ends with the project its last record names" {
    const job, var arena = try tryDeploy(
        \\Deploying n
        \\{"direction":"up","name":"n","phase":"ready","address":"https://x.publr.app","admin":"https://x--admin.publr.app/admin","slug":"x","project":"p","project_id":"q","enter":"https://x--admin.publr.app/auth/sign-on?code=c"}
        \\
    , 0);
    defer arena.deinit();
    try std.testing.expect(job.problem == null);
    try std.testing.expectEqualStrings("https://x.publr.app", job.address);
    try std.testing.expectEqualStrings("q", job.project_id);
}

test "a refused deploy says why, in Desktop's words when Cloud named the reason" {
    const job, var arena = try tryDeploy(
        \\{"direction":"up","name":"n","phase":"failed","problem":"Conflict"}
        \\
    , 1);
    defer arena.deinit();
    try std.testing.expectEqualStrings("That address was just taken. Pick another.", job.problem.?);
}
