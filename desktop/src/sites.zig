//! The sites on this Mac, through the `publr` command's core (`publr_cli`): every listed
//! folder's sites, their servers, signed-in links to their admins, new sites. Desktop and the
//! command read the same folders and config, so a site made by either is in both lists.

const std = @import("std");
const core = @import("publr_cli");

pub const Site = struct {
    name: []const u8,
    running: bool,
    /// The site's address ("http://shop.localhost"); empty until it first started.
    address: []const u8,
    /// Its folder, wherever it is.
    folder: []const u8,
    /// The entry of the list it was found under: a folder of sites, or its own folder.
    entry: []const u8,
    /// Deployed: the live site's and its Cloud admin's addresses (the folder's `cloud.json`).
    live: []const u8 = "",
    live_admin: []const u8 = "",
    /// The Publr version its `publr.zon` pins ("0.6.4"); empty when none or unreadable.
    pin: []const u8 = "",
    /// A build the project runs instead (`publr config publr <path> <name>`); empty: none.
    own_build: []const u8 = "",
    /// A build every project runs instead (`publr config publr <path>`); empty: none.
    shared_build: []const u8 = "",
    /// Where it stands against the Publr Cloud runs (`core.compat`); null until Cloud was
    /// first asked.
    standing: ?Standing = null,
};

/// A site against Cloud's release, its words owned by the list.
pub const Standing = struct {
    state: core.compat.State,
    /// What it runs: a release, or "development build".
    runs: []const u8,
    /// The release Cloud runs, which Update moves it to.
    cloud: []const u8,
    /// Why it is local only; empty otherwise.
    reason: []const u8,
};

/// How a new project starts: Publr's own starter page, no app, or a preset's app.
pub const Start = union(enum) {
    starter,
    no_app,
    preset: []const u8,
};

/// A project made: its preset's first message for an AI tool, in `gpa`; empty without one.
pub const Made = struct {
    message: []const u8 = "",
};

/// One thing a preset asks the person, and their answer to it.
pub const Input = core.presets.Input;
pub const Answer = core.presets.Answer;

/// A kind of app to start with, as Publr lists it.
pub const Preset = struct {
    name: []const u8,
    label: []const u8,
    description: []const u8,
    inputs: []const Input,
};

pub const Sites = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    /// The `publr` command Desktop runs: its own, beside its executable, or `$DESKTOP_PUBLR`
    /// for a development build; never another one on the PATH.
    command_path: []const u8,
    list: std.ArrayList(Site) = .empty,
    /// The default folder, where New project puts sites.
    folder: []const u8 = "",
    /// Sites Desktop started since it opened, from any thread: stopped again as it quits. A
    /// site started any other way (the `publr` command, before Desktop opened) is left running.
    started: std.ArrayList([]const u8) = .empty,
    started_lock: std.Io.Mutex = .init,

    /// Lists the sites again.
    pub fn refresh(self: *Sites) void {
        for (self.list.items) |s| self.free(s);
        self.list.clearRetainingCapacity();
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var config = core.Config.load(self.io, a, self.env) catch |e| {
            std.debug.print("desktop: the command's config: {t}\n", .{e});
            return;
        };
        if (self.folder.len > 0) self.gpa.free(self.folder);
        self.folder = self.gpa.dupe(u8, config.folder) catch "";
        config.command = self.command_path;
        // Sites running since before an update get their name.localhost address here.
        if (core.router.ensure(&config, self.command_path, .some_running)) |_| {} else |e| {
            std.debug.print("desktop: the address router: {t}\n", .{e});
        }
        const found = core.Sites.find(&config) catch |e| {
            std.debug.print("desktop: listing sites: {t}\n", .{e});
            return;
        };
        for (found.all) |s| {
            const port = s.local.port;
            var site: Site = .{
                .name = self.gpa.dupe(u8, s.name) catch continue,
                .running = core.server.running(self.io, s),
                .address = self.gpa.dupe(u8, if (port > 0) core.server.site_url(a, s) catch "" else "") catch continue,
                .folder = self.gpa.dupe(u8, s.folder) catch continue,
                .entry = self.gpa.dupe(u8, s.entry) catch continue,
                .pin = self.gpa.dupe(u8, pinOf(&config, s)) catch continue,
                .own_build = self.gpa.dupe(u8, s.local.publr) catch continue,
                .shared_build = self.gpa.dupe(u8, config.publr) catch continue,
            };
            if (core.compat.of(&config, s, .{ .wait = false })) |v| {
                site.standing = .{
                    .state = v.state,
                    .runs = self.gpa.dupe(u8, v.runs) catch "",
                    .cloud = self.gpa.dupe(u8, v.cloud) catch "",
                    .reason = self.gpa.dupe(u8, v.reason) catch "",
                };
            } else |_| {}
            readLink(self, a, &site);
            self.list.append(self.gpa, site) catch {};
        }
    }

    fn free(self: *Sites, s: Site) void {
        self.gpa.free(s.name);
        self.gpa.free(s.address);
        self.gpa.free(s.folder);
        self.gpa.free(s.entry);
        self.gpa.free(s.pin);
        self.gpa.free(s.own_build);
        self.gpa.free(s.shared_build);
        if (s.live.len > 0) self.gpa.free(s.live);
        if (s.live_admin.len > 0) self.gpa.free(s.live_admin);
        if (s.standing) |st| {
            self.gpa.free(st.runs);
            self.gpa.free(st.cloud);
            self.gpa.free(st.reason);
        }
    }

    /// The folder's Cloud link, if it was deployed (`cloud.json`, as `publr deploy` and
    /// Desktop write it), else the site it was cloned from (`.publr/clone.json`).
    fn readLink(self: *Sites, a: std.mem.Allocator, site: *Site) void {
        const path = std.fs.path.join(a, &.{ site.folder, "cloud.json" }) catch return;
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, path, a, .limited(64 * 1024)) catch {
            return self.readClone(a, site);
        };
        const Link = struct {
            address: []const u8 = "",
            admin: []const u8 = "",
        };
        const link = std.json.parseFromSliceLeaky(Link, a, bytes, .{
            .ignore_unknown_fields = true,
        }) catch return;
        site.live = self.gpa.dupe(u8, link.address) catch "";
        site.live_admin = self.gpa.dupe(u8, link.admin) catch "";
    }

    /// Takes a site's Cloud link off in this listing only; its `cloud.json` stays as it is.
    pub fn forgetLink(self: *Sites, site: *Site) void {
        if (site.live.len > 0) self.gpa.free(site.live);
        if (site.live_admin.len > 0) self.gpa.free(site.live_admin);
        site.live = "";
        site.live_admin = "";
    }

    /// A folder cloned from a site (`publr clone`) is that site's working copy too.
    fn readClone(self: *Sites, a: std.mem.Allocator, site: *Site) void {
        const path = std.fs.path.join(a, &.{ site.folder, ".publr", "clone.json" }) catch return;
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, path, a, .limited(64 * 1024)) catch return;
        const Link = struct {
            site: []const u8 = "",
        };
        const link = std.json.parseFromSliceLeaky(Link, a, bytes, .{
            .ignore_unknown_fields = true,
        }) catch return;
        if (link.site.len > 0) site.live = self.gpa.dupe(u8, link.site) catch "";
    }

    /// The site named `name`. Two folders may hold sites of one name; the first listed wins.
    pub fn find(self: *const Sites, name: []const u8) ?Site {
        for (self.list.items) |s| if (std.mem.eql(u8, s.name, name)) return s;
        return null;
    }

    /// The site whose folder is `folder`.
    pub fn atFolder(self: *const Sites, folder: []const u8) ?Site {
        const clean = std.mem.trimEnd(u8, folder, "/");
        for (self.list.items) |s| if (std.mem.eql(u8, s.folder, clean)) return s;
        return null;
    }

    /// The site's folder; empty when there is no such site.
    pub fn folderOf(self: *const Sites, name: []const u8) []const u8 {
        const s = self.find(name) orelse return "";
        return s.folder;
    }

    /// A one-use link that signs into the site's admin at `path`, starting the site's
    /// server when it is stopped (which takes a moment: call it off the main thread). Reads
    /// the list from disk, not `list`, so it is safe beside a refresh.
    pub fn signInLink(self: *Sites, name: []const u8, path: []const u8) ![:0]u8 {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        var config = try core.Config.load(self.io, arena.allocator(), self.env);
        config.command = self.command_path;
        var site = try locate(&config, name);
        const publr = try core.versions.binary_for(&config, site);
        const was_running = core.server.running(self.io, site);
        try core.server.start(&config, &site, publr);
        if (!was_running) self.noteStarted(name);
        try core.helper.ensure(&config, self.command_path);
        return self.gpa.dupeSentinel(u8, try core.sign_on.entry(&config, &site, publr, path), 0);
    }

    /// Opens the site's admin at `path` in the person's browser, signed in there.
    pub fn openInBrowser(self: *Sites, name: []const u8, path: []const u8) void {
        const link = self.signInLink(name, path) catch |e| {
            std.debug.print("desktop: signing in to {s}: {t}\n", .{ name, e });
            return;
        };
        defer self.gpa.free(link);
        var child = std.process.spawn(self.io, .{
            .argv = &.{ "open", link },
            .stdout = .ignore,
            .stderr = .ignore,
        }) catch return;
        _ = child.wait(self.io) catch {};
    }

    /// Makes a site in the default folder, set up and started, on the newest Publr
    /// (fetched when this Mac has none yet); null when it failed.
    /// `admin` is its first admin, signed in from Desktop; empty leaves it to the setup page.
    /// `how` is how it starts: Publr's own starter page, no app at all, or a preset's app,
    /// whose first message for an AI tool comes back in `gpa`, with the person's `answers`.
    /// `tool` ("Claude Code"), when it is handed to one, is signed in on it as it is made: its
    /// person made it here, so there is nothing to approve again.
    pub fn make(self: *Sites, name: []const u8, admin: []const u8, how: Start, answers: []const Answer, tool: []const u8) ?Made {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        var config = core.Config.load(self.io, arena.allocator(), self.env) catch return null;
        config.command = self.command_path;
        const site = core.project.new(&config, name, self.command_path, .{
            .admin = admin,
            .admin_only = how != .starter,
        }) catch |e| {
            std.debug.print("desktop: new site {s}: {t}\n", .{ name, e });
            return null;
        };
        self.noteStarted(name);
        if (tool.len > 0) approve: {
            const publr = core.versions.binary_for(&config, site) catch break :approve;
            const kept = site.local.email;
            _ = core.tool_device.approve(&config, site, publr, if (kept.len > 0) kept else admin, tool) catch |e| {
                // The tool asks the person in the browser instead, as for any other site.
                std.debug.print("desktop: signing {s} in on {s}: {t}\n", .{ tool, name, e });
            };
        }
        const preset = switch (how) {
            .preset => |given| given,
            .starter, .no_app => return .{},
        };
        const applied = core.presets.apply(&config, site, preset, answers) catch |e| {
            std.debug.print("desktop: preset {s} in {s}: {t}\n", .{ preset, name, e });
            return null;
        };
        return .{
            .message = self.gpa.dupe(u8, applied.message) catch return null,
        };
    }

    /// The kinds of app a new project may start with, from the Publr it would run, each
    /// string in `gpa`; null when that Publr cannot say (a release before presets).
    pub fn presets(self: *Sites) ?[]Preset {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const config = core.Config.load(self.io, arena.allocator(), self.env) catch return null;
        const found = core.presets.list(&config) catch |e| {
            std.debug.print("desktop: presets: {t}\n", .{e});
            return null;
        };
        const kept = self.gpa.alloc(Preset, found.len) catch return null;
        for (found, kept) |preset, *one| {
            const inputs = self.gpa.alloc(Input, preset.inputs.len) catch return null;
            for (preset.inputs[0..inputs.len], inputs) |input, *copy| copy.* = .{
                .name = self.gpa.dupe(u8, input.name) catch "",
                .label = self.gpa.dupe(u8, input.label) catch "",
                .placeholder = self.gpa.dupe(u8, input.placeholder) catch "",
                .required = input.required,
                .multiline = input.multiline,
            };
            one.* = .{
                .name = self.gpa.dupe(u8, preset.name) catch "",
                .label = self.gpa.dupe(u8, preset.label) catch "",
                .description = self.gpa.dupe(u8, preset.description) catch "",
                .inputs = inputs,
            };
        }
        return kept;
    }

    /// The admin new sites get (`publr config admin`), in `a`; empty when none is set.
    pub fn defaultAdmin(self: *Sites, a: std.mem.Allocator) []const u8 {
        const config = core.Config.load(self.io, a, self.env) catch return "";
        return config.admin;
    }

    /// The admin new sites get from now on; empty forgets it. False when it was not saved.
    pub fn setDefaultAdmin(self: *Sites, email: []const u8) bool {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        var config = core.Config.load(self.io, arena.allocator(), self.env) catch return false;
        config.admin = email;
        config.admin_name = "";
        config.save() catch return false;
        return true;
    }

    /// The site's server started (its Publr fetched first when missing).
    pub fn start(self: *Sites, name: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        var config = core.Config.load(self.io, arena.allocator(), self.env) catch return;
        config.command = self.command_path;
        var site = locate(&config, name) catch return;
        const publr = core.versions.binary_for(&config, site) catch |e| {
            return std.debug.print("desktop: {s}'s Publr: {t}\n", .{ name, e });
        };
        const was_running = core.server.running(self.io, site);
        core.server.start(&config, &site, publr) catch |e| {
            return std.debug.print("desktop: starting {s}: {t}\n", .{ name, e });
        };
        if (!was_running) self.noteStarted(name);
        core.helper.ensure(&config, self.command_path) catch {};
    }

    fn noteStarted(self: *Sites, name: []const u8) void {
        self.started_lock.lockUncancelable(self.io);
        defer self.started_lock.unlock(self.io);
        for (self.started.items) |held| if (std.mem.eql(u8, held, name)) return;
        const owned = self.gpa.dupe(u8, name) catch return;
        self.started.append(self.gpa, owned) catch self.gpa.free(owned);
    }

    /// Stops every site Desktop started, as it quits.
    pub fn stopStarted(self: *Sites) void {
        self.started_lock.lockUncancelable(self.io);
        defer self.started_lock.unlock(self.io);
        for (self.started.items) |name| self.stop(name);
    }

    /// Whether `name`'s server answers now. Reads the list from disk, not `list`: call it off
    /// the main thread.
    pub fn isUp(self: *Sites, name: []const u8) bool {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const config = core.Config.load(self.io, arena.allocator(), self.env) catch return false;
        const site = locate(&config, name) catch return false;
        return core.server.running(self.io, site);
    }

    pub fn stop(self: *Sites, name: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const config = core.Config.load(self.io, arena.allocator(), self.env) catch return;
        var site = locate(&config, name) catch return;
        core.server.stop(&config, &site) catch |e| std.debug.print("desktop: stopping {s}: {t}\n", .{ name, e });
    }

    /// The Publr `name` runs (or every site, when `name` is null) set to the binary at `path`;
    /// an empty `path` goes back to the site's own release (or each site's). A running site
    /// restarts on it at once; others pick it up when they next start. Reads and writes the
    /// config on disk, not `list`: call it off the main thread.
    pub fn choosePublr(self: *Sites, name: ?[]const u8, path: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        var config = try core.Config.load(self.io, arena.allocator(), self.env);
        config.command = self.command_path;
        const chosen = if (path.len > 0) try core.versions.resolve(&config, path) else "";
        const named = name orelse {
            config.publr = chosen;
            return config.save();
        };
        var site = try locate(&config, named);
        const running = core.server.running(self.io, site);
        if (running) try core.server.stop(&config, &site);
        site.local.publr = chosen;
        try core.sites.save(&config, site);
        if (running) {
            try core.server.start(&config, &site, try core.versions.binary_for(&config, site));
            try core.helper.ensure(&config, self.command_path);
        }
    }

    /// Every site measured against Cloud's release again, waiting as it must: Cloud asked
    /// for its release, a development build's database checked by Cloud's Publr. What it
    /// finds is kept for `refresh`. Call it off the main thread.
    pub fn checkStandings(self: *Sites) void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const config = core.Config.load(self.io, arena.allocator(), self.env) catch return;
        const found = core.Sites.find(&config) catch return;
        for (found.all) |s| _ = core.compat.of(&config, s, .{}) catch {};
    }

    /// What updating `name` to Cloud's release would do (`publr upgrade --check`), in `a`.
    /// Call it off the main thread.
    pub fn planUpgrade(self: *Sites, a: std.mem.Allocator, name: []const u8) !core.upgrade.Plan {
        const config = try a.create(core.Config);
        config.* = try core.Config.load(self.io, a, self.env);
        return core.upgrade.plan(config, try locate(config, name));
    }

    /// What the release `plan` moves `name` to says of a copy of it, in `a`: every plugin
    /// started, every page built. Null for a release from before releases had a check, and for
    /// a site whose database is repaired first. Call it off the main thread.
    pub fn checkUpgrade(self: *Sites, a: std.mem.Allocator, name: []const u8, plan: core.upgrade.Plan) !?core.site_check.Report {
        if (plan.repair or !plan.needed()) return null;
        const config = try a.create(core.Config);
        config.* = try core.Config.load(self.io, a, self.env);
        return core.site_check.run(config, try locate(config, name), plan.to, .{});
    }

    pub const UpgradeOptions = struct {
        /// The person agreed to what the plan keeps aside.
        accept_left_out: bool = false,
        /// The person saw what would stop working and moves all the same.
        anyway: bool = false,
    };

    /// `name` moved to the newest release its host runs (`publr upgrade`). Call it off the main
    /// thread.
    pub fn upgrade(self: *Sites, name: []const u8, options: UpgradeOptions) !void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const config = try core.Config.load(self.io, arena.allocator(), self.env);
        var site = try locate(&config, name);
        const chosen = try core.upgrade.plan(&config, site);
        try core.upgrade.run(&config, &site, chosen, .{
            .accept_left_out = options.accept_left_out,
            .anyway = options.anyway,
        });
    }

    /// `name` moved to Cloud's release with nobody asked, unless the command's helper did it
    /// meanwhile. Call it off the main thread.
    pub fn autoUpdate(self: *Sites, name: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const config = try core.Config.load(self.io, arena.allocator(), self.env);
        var site = try locate(&config, name);
        _ = try core.auto_update.update(&config, &site);
    }

    /// Stopped and moved to its folder's `.trash`, as `publr rm` does; a single site's own
    /// entry goes off the list with it.
    /// The site `name` renamed `new_name`: its folder moved, a running server restarted, as
    /// `publr rename` does (the command's core). Reads and writes the disk, not `list`: call
    /// it off the main thread.
    pub fn rename(self: *Sites, name: []const u8, new_name: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        var config = try core.Config.load(self.io, arena.allocator(), self.env);
        const site = try locate(&config, name);
        _ = try core.rename.rename(&config, site, new_name);
    }

    pub fn remove(self: *Sites, name: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var config = core.Config.load(self.io, a, self.env) catch return;
        var site = locate(&config, name) catch return;
        core.server.stop(&config, &site) catch {};
        const parent = std.fs.path.dirname(site.folder) orelse return;
        const trash = std.fs.path.join(a, &.{ parent, ".trash" }) catch return;
        const kept = std.fmt.allocPrint(a, "{s}-{d}", .{ site.name, core.server.now_ms(self.io) }) catch return;
        const cwd = std.Io.Dir.cwd();
        cwd.createDirPath(self.io, trash) catch return;
        cwd.rename(site.folder, cwd, std.fs.path.join(a, &.{ trash, kept }) catch return, self.io) catch |e| {
            return std.debug.print("desktop: removing {s}: {t}\n", .{ name, e });
        };
        if (std.mem.eql(u8, site.entry, site.folder) and (config.remove(site.folder) catch false)) config.save() catch {};
    }
};

/// What Publr `site` runs, in words: its own choice, the one for every site, else its pin.
fn pinOf(config: *const core.Config, site: core.Site) []const u8 {
    const pin = core.versions.pin_of(config, site.folder) catch return "";
    return pin orelse "";
}

/// The site named `name` as the core lists it; the first of that name, as `find` picks.
fn locate(config: *const core.Config, name: []const u8) !core.Site {
    const found = try core.Sites.find(config);
    for (found.all) |s| if (std.mem.eql(u8, s.name, name)) return s;
    return error.NoSuchSite;
}

/// The `publr` command for Desktop to run: its own, beside its executable (inside the app,
/// `Contents/MacOS/publr`), or `$DESKTOP_PUBLR` for a development build. Never another `publr`
/// on the PATH: one command per machine, the one this Desktop carries and updates. A build with
/// neither gets the path its own would have, and running it says the command is missing.
pub fn commandPath(gpa: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) []const u8 {
    const dir = std.process.executableDirPathAlloc(io, gpa) catch return env.get("DESKTOP_PUBLR") orelse "publr";
    defer gpa.free(dir);
    const beside = std.fs.path.join(gpa, &.{ dir, "publr" }) catch return env.get("DESKTOP_PUBLR") orelse "publr";
    if (std.Io.Dir.cwd().access(io, beside, .{})) |_| return beside else |_| {}
    if (env.get("DESKTOP_PUBLR")) |given| {
        gpa.free(beside);
        return given;
    }
    return beside;
}

/// A folder as people read it: the home folder as `~`.
pub fn shortPath(buf: []u8, home: []const u8, folder: []const u8) []const u8 {
    if (home.len > 0 and std.mem.startsWith(u8, folder, home) and
        (folder.len == home.len or folder[home.len] == '/'))
    {
        return std.fmt.bufPrint(buf, "~{s}", .{folder[home.len..]}) catch folder;
    }
    return folder;
}

test "folders read with the home folder as ~" {
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("~/Publr", shortPath(&buf, "/Users/a", "/Users/a/Publr"));
    try std.testing.expectEqualStrings("/srv/sites", shortPath(&buf, "/Users/a", "/srv/sites"));
    try std.testing.expectEqualStrings("/Users/ab", shortPath(&buf, "/Users/a", "/Users/ab"));
}
