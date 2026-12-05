//! Site thumbnails: Desktop loads each running site's home page out of sight, in a web view
//! behind Home, and keeps a picture of it, saved as a PNG beside Desktop's other state so
//! the next start shows it at once. One site at a time.
//!
//! A picture is taken again when the site changed: every Publr site says how far its built
//! pages are (`GET /_publr/published`, a revision that moves each time a page is written
//! anew or goes away, whatever wrote it). Each picture keeps the revision it shows; `check`
//! asks running sites, off the main thread, and takes again only those that moved on.

const std = @import("std");
const platform = @import("platform");
const ui = @import("ui");
const engine = @import("publr_engine");

/// The page as a 1280 x 960 browser window shows it, kept 640 pixels wide.
const page_width = 1280;
const page_height = 960;
const picture_width = 640;

/// Where a site says how far its built pages are.
const revision_path = "/_publr/published";
/// How often `poll`'s callback runs.
const poll_ms = 5000;

/// Sent by the page once it has loaded and painted.
const ready_message = "desktop:thumb-ready";
// The page never sets the cursor: this web view lies under Desktop's own drawing, and a page
// hiding it (a kiosk's screen, `cursor: none`) would hide it over the whole window.
const ready_script =
    \\addEventListener('DOMContentLoaded', () => {
    \\  const style = document.createElement('style');
    \\  style.textContent = '*, *::before, *::after { cursor: default !important; }';
    \\  document.documentElement.append(style);
    \\});
    \\addEventListener('load', () => requestAnimationFrame(() => setTimeout(() => {
    \\  webkit.messageHandlers.native.postMessage('desktop:thumb-ready');
    \\}, 400)));
;

/// A picture asked for: its name and the address of the page it shows.
pub const Want = struct {
    name: []const u8,
    address: []const u8,
};

pub const Thumbs = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    dir: []const u8,
    web: *platform.WebView,
    ui: *ui.Ui,
    /// Sites waiting for a picture: name and address.
    queue: std.ArrayList(Job) = .empty,
    current: ?Job = null,
    /// The revision each picture shows, by name (names owned); none for a site that does
    /// not say.
    revisions: std.StringHashMapUnmanaged(u64) = .empty,
    /// A `check` is out: the next waits for it.
    checking: bool = false,
    /// Called when a picture changed (the app redraws).
    changed: *const fn () void,

    const Job = struct {
        name: []const u8,
        address: [:0]const u8,
        /// The site's revision before its page was loaded.
        revision: ?u64,
    };

    pub fn init(gpa: std.mem.Allocator, io: std.Io, support_dir: []const u8, window: *platform.Window, u: *ui.Ui, changed: *const fn () void) !Thumbs {
        const dir = try std.fs.path.join(gpa, &.{ support_dir, "thumbnails" });
        std.Io.Dir.cwd().createDirPath(io, dir) catch {};
        const web = try window.addWebView();
        web.sendToBack(page_width, page_height);
        web.addUserScript(ready_script);
        return .{
            .gpa = gpa,
            .io = io,
            .dir = dir,
            .web = web,
            .ui = u,
            .changed = changed,
        };
    }

    /// The picture's name in the `ui` for site `name` (null: none yet).
    pub fn key(self: *Thumbs, buf: []u8, name: []const u8) ?[]const u8 {
        const k = std.fmt.bufPrint(buf, "thumb:{s}", .{name}) catch return null;
        return if (self.ui.hasImage(k)) k else null;
    }

    /// Shows the pictures saved last time for `names`.
    pub fn loadSaved(self: *Thumbs, names: []const []const u8) void {
        for (names) |name| {
            var pb: [1024]u8 = undefined;
            const path = std.fmt.bufPrint(&pb, "{s}/{s}.png", .{ self.dir, name }) catch continue;
            const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, path, self.gpa, .limited(16 << 20)) catch continue;
            defer self.gpa.free(bytes);
            var img = engine.png.decode(self.gpa, bytes) catch continue;
            defer img.deinit(self.gpa);
            var kb: [256]u8 = undefined;
            const k = std.fmt.bufPrint(&kb, "thumb:{s}", .{name}) catch continue;
            self.ui.setImage(k, &img) catch continue;
            if (!self.revisions.contains(name)) self.noteRevision(name, readRevision(self, name));
        }
    }

    /// Takes a picture of the site at `address` (after any already waiting), whatever
    /// revision the one shown is of.
    pub fn take(self: *Thumbs, name: []const u8, address: []const u8) void {
        self.ask(&.{.{
            .name = name,
            .address = address,
        }}, true);
    }

    /// Takes again the pictures in `wants` whose site moved on since: each site asked off
    /// the main thread. One check at a time; asked while one is out, nothing happens.
    pub fn check(self: *Thumbs, wants: []const Want) void {
        if (self.checking or wants.len == 0) return;
        self.checking = true;
        self.ask(wants, false);
    }

    /// `tick` on the main thread every few seconds, for as long as Desktop runs.
    pub fn poll(self: *Thumbs, tick: *const fn () void) void {
        platform.spawn(pollLoop, .{ self.io, tick }) catch {};
    }

    fn ask(self: *Thumbs, wants: []const Want, force: bool) void {
        const probe = Probe.create(self, wants, force) catch {
            if (!force) self.checking = false;
            return;
        };
        platform.spawn(Probe.run, .{probe}) catch {
            probe.destroy();
            if (!force) self.checking = false;
        };
    }

    /// `name`'s page waits for its picture, unless it already does.
    fn enqueue(self: *Thumbs, name: []const u8, address: []const u8, revision: ?u64) void {
        for (self.queue.items) |*j| if (std.mem.eql(u8, j.name, name)) {
            j.revision = revision;
            return;
        };
        const job: Job = .{
            .name = self.gpa.dupe(u8, name) catch return,
            .address = self.gpa.dupeSentinel(u8, address, 0) catch return,
            .revision = revision,
        };
        self.queue.append(self.gpa, job) catch return;
        if (self.current == null) self.next();
    }

    fn next(self: *Thumbs) void {
        // Nothing left: a blank page, so the last site's page stops running (its scripts, a
        // live island's connection) and its cursor never reaches the window.
        if (self.queue.items.len == 0) return self.web.loadHtml("<!doctype html>");
        const job = self.queue.orderedRemove(0);
        self.current = job;
        // From the site, never the web view's cache: pages are served with `max-age`.
        self.web.loadUrlFresh(job.address);
    }

    /// A page message: true when it was this one's (the page loaded and painted).
    pub fn onMessage(self: *Thumbs, web: *platform.WebView, text: []const u8) bool {
        if (web != self.web or !std.mem.eql(u8, text, ready_message)) return false;
        if (self.current == null) return true;
        self.web.snapshot(picture_width, self, taken);
        return true;
    }

    fn taken(ctx: ?*anyopaque, pic: ?platform.Picture) void {
        const self: *Thumbs = @ptrCast(@alignCast(ctx));
        const job = self.current orelse return;
        defer {
            self.gpa.free(job.name);
            self.gpa.free(job.address);
            self.current = null;
            self.next();
        }
        const p = pic orelse return;
        self.noteRevision(job.name, job.revision);
        // Saved for the next start off the main thread (encoding a PNG takes long enough to
        // stall the window, one picture after another at every start), shown here at once.
        const shown = self.gpa.dupe(u8, p.pixels) catch null;
        save(self, job.name, p, job.revision);
        var img: engine.Image = .{
            .width = p.width,
            .height = p.height,
            .pixels = shown orelse return,
        };
        defer img.deinit(self.gpa);
        var kb: [256]u8 = undefined;
        const k = std.fmt.bufPrint(&kb, "thumb:{s}", .{job.name}) catch return;
        self.ui.setImage(k, &img) catch return;
        self.changed();
    }

    fn noteRevision(self: *Thumbs, name: []const u8, revision: ?u64) void {
        if (revision == null) {
            if (self.revisions.fetchRemove(name)) |kv| self.gpa.free(kv.key);
            return;
        }
        const slot = self.revisions.getOrPut(self.gpa, name) catch return;
        if (!slot.found_existing) {
            slot.key_ptr.* = self.gpa.dupe(u8, name) catch {
                self.revisions.removeByPtr(slot.key_ptr);
                return;
            };
        }
        slot.value_ptr.* = revision.?;
    }

    /// The picture as a PNG at `<dir>/<name>.png`, and the revision it shows at
    /// `<dir>/<name>.revision`, on a thread of its own, which takes `pic.pixels` (the C
    /// allocator's, freed there).
    fn save(self: *Thumbs, name: []const u8, pic: platform.Picture, revision: ?u64) void {
        const job = self.gpa.create(Save) catch return std.heap.c_allocator.free(pic.pixels);
        job.* = .{
            .gpa = self.gpa,
            .io = self.io,
            .dir = self.dir,
            .name = self.gpa.dupe(u8, name) catch {
                self.gpa.destroy(job);
                return std.heap.c_allocator.free(pic.pixels);
            },
            .pic = pic,
            .revision = revision,
        };
        platform.spawn(Save.run, .{job}) catch job.run();
    }
};

/// The revision the saved picture `name` shows; null without one.
fn readRevision(self: *Thumbs, name: []const u8) ?u64 {
    var pb: [1024]u8 = undefined;
    const path = std.fmt.bufPrint(&pb, "{s}/{s}.revision", .{ self.dir, name }) catch return null;
    var buf: [32]u8 = undefined;
    const text = std.Io.Dir.cwd().readFile(self.io, path, &buf) catch return null;
    return std.fmt.parseInt(u64, std.mem.trim(u8, text, " \n"), 10) catch null;
}

fn pollLoop(io: std.Io, tick: *const fn () void) void {
    while (true) {
        std.Io.sleep(io, .fromMilliseconds(poll_ms), .awake) catch return;
        platform.runOnMain(@ptrCast(@constCast(tick)), runTick);
    }
}

fn runTick(ctx: ?*anyopaque) callconv(.c) void {
    const tick: *const fn () void = @ptrCast(@alignCast(ctx));
    tick();
}

/// Sites asked for their revision off the main thread; what moved on is taken on the main.
const Probe = struct {
    thumbs: *Thumbs,
    arena: std.heap.ArenaAllocator,
    wants: []Want,
    /// Each want's site's revision; null where it did not say.
    revisions: []?u64,
    /// Taken whatever the revision (`take`), not only when it moved on (`check`).
    force: bool,

    fn create(thumbs: *Thumbs, wants: []const Want, force: bool) !*Probe {
        const self = try thumbs.gpa.create(Probe);
        errdefer thumbs.gpa.destroy(self);
        self.* = .{
            .thumbs = thumbs,
            .arena = .init(thumbs.gpa),
            .wants = &.{},
            .revisions = &.{},
            .force = force,
        };
        errdefer self.arena.deinit();
        const a = self.arena.allocator();
        self.wants = try a.alloc(Want, wants.len);
        self.revisions = try a.alloc(?u64, wants.len);
        for (wants, self.wants, self.revisions) |w, *mine, *r| {
            mine.* = .{
                .name = try a.dupe(u8, w.name),
                .address = try a.dupe(u8, w.address),
            };
            r.* = null;
        }
        return self;
    }

    fn destroy(self: *Probe) void {
        const gpa = self.thumbs.gpa;
        self.arena.deinit();
        gpa.destroy(self);
    }

    fn run(self: *Probe) void {
        var scratch: std.heap.ArenaAllocator = .init(self.thumbs.gpa);
        defer scratch.deinit();
        // Several pictures of one site (its card, its apps) ask it once.
        for (self.wants, self.revisions, 0..) |w, *r, k| {
            const origin = originOf(w.address) orelse continue;
            r.* = for (self.wants[0..k], self.revisions[0..k]) |earlier, seen| {
                if (std.mem.eql(u8, originOf(earlier.address) orelse "", origin)) break seen;
            } else revisionOf(self.thumbs.io, scratch.allocator(), origin);
        }
        platform.runOnMain(self, apply);
    }

    fn apply(ctx: ?*anyopaque) callconv(.c) void {
        const self: *Probe = @ptrCast(@alignCast(ctx));
        const t = self.thumbs;
        defer self.destroy();
        if (!self.force) t.checking = false;
        for (self.wants, self.revisions) |w, r| {
            if (!self.force) {
                // A site that does not say is never taken again on its own.
                const now = r orelse continue;
                var kb: [256]u8 = undefined;
                const shown = t.key(&kb, w.name) != null;
                if (shown and t.revisions.get(w.name) == now) continue;
                if (t.current) |c| if (std.mem.eql(u8, c.name, w.name) and c.revision == now) continue;
            }
            t.enqueue(w.name, w.address, r);
        }
    }
};

/// `scheme://host[:port]` of `address`; null when it has none.
fn originOf(address: []const u8) ?[]const u8 {
    const scheme_end = std.mem.indexOf(u8, address, "://") orelse return null;
    const host_start = scheme_end + 3;
    const path_start = std.mem.indexOfScalarPos(u8, address, host_start, '/') orelse address.len;
    if (path_start == host_start) return null;
    return address[0..path_start];
}

/// The site's revision (`GET <origin>/_publr/published`); null when it does not answer
/// with one (stopped, or a Publr from before it said).
fn revisionOf(io: std.Io, a: std.mem.Allocator, origin: []const u8) ?u64 {
    var client: std.http.Client = .{
        .allocator = a,
        .io = io,
    };
    defer client.deinit();
    var body: std.Io.Writer.Allocating = .init(a);
    const url = std.fmt.allocPrint(a, "{s}{s}", .{ origin, revision_path }) catch return null;
    const result = client.fetch(.{
        .location = .{
            .url = url,
        },
        .method = .GET,
        .keep_alive = false,
        .response_writer = &body.writer,
    }) catch return null;
    if (result.status != .ok) return null;
    const Answer = struct {
        revision: u64,
    };
    const answer = std.json.parseFromSliceLeaky(Answer, a, body.written(), .{
        .ignore_unknown_fields = true,
    }) catch return null;
    return answer.revision;
}

const Save = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    dir: []const u8,
    name: []const u8,
    pic: platform.Picture,
    revision: ?u64,

    fn run(self: *Save) void {
        defer {
            std.heap.c_allocator.free(self.pic.pixels);
            self.gpa.free(self.name);
            self.gpa.destroy(self);
        }
        var pb: [1024]u8 = undefined;
        var rb: [1024]u8 = undefined;
        const path = std.fmt.bufPrint(&pb, "{s}/{s}.png", .{ self.dir, self.name }) catch return;
        const revision_path_ = std.fmt.bufPrint(&rb, "{s}/{s}.revision", .{ self.dir, self.name }) catch return;
        const bytes = engine.png.encode(self.gpa, self.pic.width, self.pic.height, self.pic.pixels) catch return;
        defer self.gpa.free(bytes);
        const cwd = std.Io.Dir.cwd();
        cwd.writeFile(self.io, .{
            .sub_path = path,
            .data = bytes,
        }) catch return;
        // After the picture, so a revision on disk never names a picture not yet written.
        if (self.revision) |r| {
            var nb: [32]u8 = undefined;
            cwd.writeFile(self.io, .{
                .sub_path = revision_path_,
                .data = std.fmt.bufPrint(&nb, "{d}\n", .{r}) catch return,
            }) catch {};
        } else cwd.deleteFile(self.io, revision_path_) catch {};
    }
};

test "a site's origin is its address up to the path" {
    try std.testing.expectEqualStrings("http://localhost:8100", originOf("http://localhost:8100/").?);
    try std.testing.expectEqualStrings("http://localhost:8100", originOf("http://localhost:8100/blog").?);
    try std.testing.expectEqualStrings("https://shop.publr.app", originOf("https://shop.publr.app").?);
    try std.testing.expect(originOf("localhost:8100") == null);
    try std.testing.expect(originOf("http:///x") == null);
}
