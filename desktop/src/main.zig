//! Publr Desktop: one window, a tab per open project. The bar, Home (every site, laid out as
//! PublrDesign's file browser) and each project's dashboard are drawn by Desktop itself with
//! the native `ui`; every page of a site, its admin and its front end alike, opens in the
//! person's browser, signed in where Desktop can sign it in. Local sites, their servers and
//! the signed-in links come from the `publr` command's core (`publr_cli`), the same folders
//! the command lists (`.agents/specs/publr-cli.md`).

const std = @import("std");
const platform = @import("platform");
const ui = @import("ui");
const bar = @import("bar.zig");
const home = @import("home.zig");
const syncing = @import("sync.zig");
const project = @import("project.zig");
const themes = @import("theme.zig");
const core = @import("publr_cli");
const sites_module = @import("sites.zig");
const remote = @import("remote.zig");
const servers_module = @import("servers.zig");
const Sites = sites_module.Sites;
const Thumbs = @import("thumbs.zig").Thumbs;
const ThumbWant = @import("thumbs.zig").Want;
const sheet = @import("sheet.zig");
const settings = @import("settings.zig");
const command_line = @import("command_line.zig");
const welcome = @import("welcome.zig");
const handoff = @import("handoff.zig");
const terminal_bridge = @import("bridge/server.zig");
const links = @import("links.zig");
const ai_tools = @import("ai_tools.zig");
const i18n = @import("i18n.zig");
const translated = i18n.translated;
const translated_count = i18n.translated_count;
const fill = i18n.fill;
const Cloud = @import("cloud.zig").Cloud;
const deploying = @import("deploy.zig");
const moving = @import("move.zig");
const updating = @import("update.zig");

const Io = std.Io;

const app_name = "Publr Desktop";

/// App menu tags.
const Tag = struct {
    const reload = 1;
    const open_in_browser = 2;
    const home = 3;
    const close_tab = 4;
    const refresh_sites = 5;
    const settings = 6;
    const updates = 7;
    /// File › Add Self-Hosted Site…
    const add_server = 8;
    /// Command-1 to Command-9.
    const tab = 10;
};

/// A site's menu (on Home).
const Action = struct {
    const open = 1;
    const view_site = 2;
    const deploy = 3;
    const finder = 4;
    const stop = 5;
    const start = 6;
    const trash = 7;
    const copy_path = 16;
    /// Update, or Make Cloud compatible: moved to the Publr Cloud runs (`publr upgrade`).
    const upgrade = 17;
    /// A shared site's copy brings the site's media files down (`publr pull --media`).
    const download_media = 18;
    const view_live_local = 8;
    const send_changes = 10;
    const open_review = 15;
    // A Cloud project's.
    const open_project = 11;
    const view_live = 12;
    /// Any project's admin, in the browser.
    const open_admin = 27;
    const project_dashboard = 13;
    // The account's.
    const open_dashboard = 21;
    const sign_out = 22;
    const settings = 23;
    // Any project's: its name on Cloud, or its folder's on this Mac.
    const rename = 24;
    // A site on a server's.
    const copy_address = 25;
    const sign_out_server = 26;
};

/// What a Home item is.
const Ref = union(enum) {
    local: []const u8,
    /// A site on a server, by its place in `servers.list`.
    server: usize,
    cloud: struct {
        space: usize,
        project: usize,
    },
};

/// A project's tab: its dashboard.
const Tab = struct {
    name: []const u8,
    project: *ProjectTab,
};

/// What a project's tab is: its folder on this Mac and its address on Cloud (either may be
/// empty), and what its dashboard shows.
const ProjectTab = struct {
    arena: std.heap.ArenaAllocator,
    folder: []const u8 = "",
    /// Its address elsewhere: on Cloud, or on its owner's server (`server`).
    live: []const u8 = "",
    /// A self-hosted site: opened in the browser at its own address, never through Cloud.
    server: bool = false,
    space: []const u8 = "",
    apps: []const project.App = &.{},
    /// Its apps could not be read from where it lives (a proxy in front, say).
    apps_unread: bool = false,
    /// Its "more" menu is open.
    menu_open: bool = false,
    /// Its folder's path was just copied.
    copied: bool = false,
    /// How far its dashboard is scrolled.
    scroll: f32 = 0,
    /// Its Advanced details are unfolded (for this run only).
    advanced: bool = false,
    /// A move going on or just ended (Clone to this Mac, Share on Cloud); its problem in
    /// `arena`.
    move: ?moving.State = null,
    /// Its apps being asked of the Publr it lives on.
    apps_loading: bool = false,
    /// A self-hosted site ended this computer's sign-in: it offers signing in again.
    signed_out: bool = false,
    /// Work on it pressed with no copy here: the copy, once cloned, goes to the agent.
    work_after_clone: bool = false,
    /// Its tests: asked of the command once the tab shows them, and after every run.
    tests_asked: bool = false,
    /// The command answered: what follows is known.
    tests_known: bool = false,
    /// It has test files.
    tests_have: bool = false,
    /// The Publr it runs has `publr test`.
    tests_runnable: bool = false,
    /// The last run in words, and the first test that failed in it; both in `gpa`.
    tests_said: []const u8 = "",
    tests_failed: []const u8 = "",
    /// A run going on, in words; empty for none.
    tests_busy: []const u8 = "",
};

const Hover = union(enum) {
    none,
    bar: bar.Target,
    home: home.Target,
    project: project.Target,
    settings: settings.Target,
};

var gpa: std.mem.Allocator = undefined;
var io: Io = undefined;
var sites: Sites = undefined;
var support_dir: []const u8 = "";

var window: *platform.Window = undefined;
var gpu: platform.gpu.Gpu = undefined;
var surface: platform.gpu.Surface = undefined;
var u: *ui.Ui = undefined;
var thumbs: Thumbs = undefined;
/// Set once `thumbs` is made: the window is focused while it is being created, before.
var thumbs_ready = false;
var theme: *const themes.Theme = &themes.light;
var theme_forced = false;

var tabs: std.ArrayList(Tab) = .empty;
var active: ?usize = null;
var hover: Hover = .none;
var view: home.View = .all;
var layout: home.Layout = .grid;
var scroll: f32 = 0;
var cloud: Cloud = undefined;
var servers: servers_module.Servers = undefined;
/// The address typed in Add site.
var server_field: ui.TextField = undefined;
var updater: updating.Updater = undefined;
/// `updater` is set up (the menus are built once before it is).
var updater_ready = false;
/// The open menu: whose, and where it shows.
var menu: ?struct {
    of: union(enum) {
        item: Ref,
        account,
    },
    x: f32,
    y: f32,
} = null;
/// The sheet open over Home, if any.
var open_sheet: ?enum {
    /// New project: on this Mac or on Cloud (`new_where`).
    new_project,
    deploy,
    /// Settings' admin for new sites.
    admin,
    /// The first time Desktop opens: Publr Cloud, or an email of your own.
    welcome,
    /// Settings' language: Desktop's own, or new projects' (`language_of`).
    language,
    /// A project's new name, from its menu's Rename.
    rename,
    /// Update, or Make Cloud compatible: a site moved to the Publr Cloud runs.
    upgrade,
    /// A plain message and Close (`notice_title`, `notice_text`): why a link did nothing.
    notice,
    /// Add site: a site on a server, by its address.
    add_server,
} = null;
/// What the rename sheet renames: a project on Cloud (its slug; a folder linked to it is
/// renamed there), a site only on this Mac (its folder's name), or an app (its own name in
/// the project `rename_app_of`). Owned by `gpa`.
var rename_target: union(enum) {
    cloud: []const u8,
    local: []const u8,
    app: []const u8,
} = .{
    .local = "",
};
/// The project of the app being renamed. Owned by `gpa`.
var rename_app_of: struct {
    /// Its folder's name on this Mac; empty for one that is only elsewhere.
    folder: []const u8 = "",
    live: []const u8 = "",
} = .{};
/// Its name when the sheet opened, for the title and to tell a change.
var rename_current: []const u8 = "";
var rename_field: ui.TextField = undefined;
/// Which language the language sheet chooses, and the option picked in it.
var language_of: enum { app, projects } = .app;
var language_pick: usize = 0;
/// Desktop's language, as chosen (`support_dir/language`).
var app_language: i18n.Choice = .system;
/// New projects' languages, in the order the sheet offers them.
const project_languages = [_]struct {
    code: []const u8,
    label: []const u8,
}{
    .{
        .code = "",
        .label = "English",
    },
    .{
        .code = "pl",
        .label = "Polski",
    },
};
/// `DESKTOP_OPEN=deploy:<site>:auto`: Share pressed at once and each step printed (tests).
var auto_deploy = false;
var deploy_job: ?*deploying.Job = null;
var env_map: *const std.process.Environ.Map = undefined;
var home_dir: []const u8 = "";
/// Deploy: the site going up, its address field, and what Cloud said of the address.
var deploy_site: []const u8 = "";
var address_field: ui.TextField = undefined;
/// The address last asked about, and when the field last changed (asked after a pause).
/// A site to deploy once the sign-in it started finishes.
var deploy_after_sign_in: ?[]const u8 = null;
var sheet_hover: sheet.Target = .none;
/// What the sheet's work said went wrong, or what it is doing.
var sheet_error: ?[]const u8 = null;
/// `sheet_error` is why Cloud listed no spaces: cleared once it lists them.
var sheet_error_listing = false;
/// Cloud's reason a project was not made, kept for `sheet_error`.
var problem_text: []const u8 = "";
var sheet_busy: ?[]const u8 = null;
var name_field: ui.TextField = undefined;
/// New project's address, made from the name until it is typed in.
var slug_field: ui.TextField = undefined;
var slug_edited = false;
/// The six characters after a Cloud project's address, made here so the address shown is
/// the one kept, as the dashboard's New project does.
var new_suffix: [6]u8 = undefined;
/// The sheet's field that has the keyboard.
var sheet_focus: usize = 0;
/// A new site's first admin (an email), and Settings' admin for new sites.
var admin_field: ui.TextField = undefined;
/// The welcome's project name (empty: the kind's).
var project_field: ui.TextField = undefined;
/// The admin set for new sites, read when a sheet opens that asks for one.
var saved_admin: []u8 = "";

fn loadSavedAdmin() void {
    if (saved_admin.len > 0) gpa.free(saved_admin);
    saved_admin = gpa.dupe(u8, sites.defaultAdmin(frame_arena.allocator())) catch "";
}

/// The default account email: the one set in Settings, else the Cloud account signed in;
/// empty leaves a new site's admin to its setup page.
fn defaultAccount() []const u8 {
    if (saved_admin.len > 0) return saved_admin;
    return if (cloud.status == .signed_in) cloud.account_email else "";
}
/// Site names, most recently opened first.
var recents: std.ArrayList([]const u8) = .empty;

var dirty = true;

/// The items Home shows, made each frame from the view (and the strings they point at).
var frame_arena: std.heap.ArenaAllocator = undefined;
var items: std.ArrayList(home.Item) = .empty;
var item_refs: std.ArrayList(Ref) = .empty;

var self_test = false;

pub fn main(init: std.process.Init) !void {
    gpa = std.heap.c_allocator;
    io = init.io;
    frame_arena = .init(gpa);
    const env = init.environ_map;
    home_dir = env.get("HOME") orelse return error.NoHome;
    env_map = env;
    self_test = env.get("SELF_TEST") != null;
    sites = .{
        .gpa = gpa,
        .io = io,
        .env = env,
        .command_path = sites_module.commandPath(gpa, io, env),
    };
    // `DESKTOP_SUPPORT_DIR`: another folder (a Desktop started fresh beside the usual one).
    support_dir = if (env.get("DESKTOP_SUPPORT_DIR")) |given| try gpa.dupe(u8, given) else try std.fs.path.join(gpa, &.{ home_dir, "Library/Application Support/Publr Desktop" });
    Io.Dir.cwd().createDirPath(io, support_dir) catch {};
    loadAppLanguage();
    loadTerminal();
    platform.spawn(command_line.ensure, .{ gpa, io, env }) catch {};
    // The Publr extension's side-panel terminal: a shell on this Mac, ended as Desktop quits.
    // `DESKTOP_BRIDGE_PORT`: another port (tests, beside a Desktop that has 7342).
    terminal_bridge.start(gpa, io, env, support_dir, .{
        .port = bridgePort(env),
    });

    platform.init(app_name);
    platform.onMenu(null, onMenu);
    platform.onQuit(stopStartedHere);
    buildMenus();
    theme = themeFor(platform.appearance());
    // `DESKTOP_THEME=light|dark`: one look whatever the system says (for screenshots).
    const forced = env.get("DESKTOP_THEME");
    if (forced) |f| theme = if (std.mem.eql(u8, f, "dark")) &themes.dark else &themes.light;
    theme_forced = forced != null;

    refreshSites();
    loadRecents();
    tools = .{
        .gpa = gpa,
        .io = io,
        .env = env,
        .home = home_dir,
        .publr = sites.command_path,
        .changed = redrawAll,
    };
    tools.check();
    name_field = .init(gpa);
    slug_field = .init(gpa);
    rename_field = .init(gpa);
    address_field = .init(gpa);
    server_field = .init(gpa);
    admin_field = .init(gpa);
    project_field = .init(gpa);
    adoptUpdatesChoice();
    cloud = .init(gpa, io, env, env.get("DESKTOP_CLOUD") orelse core.cloud_login.dashboard_of(env), cloudChanged);
    cloud.no_browser = env.get("DESKTOP_NO_BROWSER") != null;
    servers = .{
        .gpa = gpa,
        .io = io,
        .env = env,
        .publr = sites.command_path,
        .dashboard = cloud.base,
        .changed = serversChanged,
        .added = serverAdded,
        .no_browser = cloud.no_browser,
    };
    _ = servers.read();
    cloud.refresh();
    updater = .{
        .gpa = gpa,
        .io = io,
        .env = env,
        .changed = updaterChanged,
    };
    updater.init();
    updater_ready = true;
    // The app menu again, now that it knows whether this build takes updates.
    buildMenus();
    updater.check();
    syncing.init(.{
        .gpa = gpa,
        .io = io,
        .env = env,
        .publr = sites.command_path,
        .sign_on = syncSignOn,
        .changed = syncChanged,
        .running = siteRunning,
    });
    u = try ui.Ui.create(gpa);
    gpu = try platform.gpu.Gpu.init();
    window = try platform.Window.create(.{
        .on_event = onEvent,
        .on_message = onMessage,
    }, .{
        .title = app_name,
        .titlebar = .custom,
        .width = 1360,
        .height = 880,
        .content = .web,
        .bar_height = bar.height,
        .min_width = 720,
        .min_height = 480,
    });
    surface = try gpu.surface(window);
    try u.attachGpu(&gpu, surface.format);
    thumbs = try Thumbs.init(gpa, io, support_dir, window, u, redrawAll);
    thumbs_ready = true;
    var names: [256][]const u8 = undefined;
    const n = @min(sites.list.items.len, names.len);
    for (sites.list.items[0..n], 0..) |s, i| names[i] = s.name;
    thumbs.loadSaved(names[0..n]);
    thumbs.loadSaved(cloudThumbNames());
    // Running sites asked now, and every few seconds while Desktop is in front: a picture
    // is taken again once its site changed.
    checkThumbs();
    thumbs.poll(pollThumbs);
    takeServerThumbs();
    // Where every site stands against Cloud's release, asked off the main thread.
    checkStandings(true);

    if (env.get("DESKTOP_VIEW")) |v| if (std.mem.eql(u8, v, "list")) {
        layout = .list;
    };
    showHome();
    // `DESKTOP_OPEN=new-site[:text]`: the sheet open with that typed (for screenshots).
    if (env.get("DESKTOP_OPEN")) |o| {
        const arg = if (std.mem.indexOfScalar(u8, o, ':')) |c| o[c + 1 ..] else "";
        if (std.mem.startsWith(u8, o, "new-site")) {
            openNewSite();
            name_field.set(arg);
        }
        // `deploy:<site>[:auto]`: the sheet once the listing is in (signed in already);
        // `auto` presses Deploy at once and prints each step (tests).
        if (std.mem.startsWith(u8, o, "deploy")) {
            const site = if (std.mem.indexOfScalar(u8, arg, ':')) |c| arg[0..c] else arg;
            auto_deploy = std.mem.endsWith(u8, arg, ":auto");
            if (sites.find(site) != null) deploy_after_sign_in = gpa.dupe(u8, site) catch null;
        }
        // `add-server[:<address>[:auto]]`: Self hosted with Add site open, the address typed;
        // `auto` presses Add site at once (tests; `DESKTOP_NO_BROWSER` prints the approve link).
        if (std.mem.startsWith(u8, o, "add-server")) {
            const auto = std.mem.endsWith(u8, arg, ":auto");
            setView(.servers);
            openAddServer();
            server_field.set(if (auto) arg[0 .. arg.len - ":auto".len] else arg);
            if (auto) servers.add(server_field.value());
        }
        // `project:<site>`: the site's page open, as a click on its card opens it.
        if (std.mem.startsWith(u8, o, "project:")) openLocal(arg);
        // `rename-app:<site>[:<name>]`: its first app's Rename open; with a name, saved (tests).
        if (std.mem.startsWith(u8, o, "rename-app:")) {
            const colon = std.mem.indexOfScalar(u8, arg, ':');
            openLocal(if (colon) |c| arg[0..c] else arg);
            if (active) |i| if (tabs.items[i].project.apps.len > 0) {
                renameApp(tabs.items[i].project, tabs.items[i].project.apps[0]);
                if (colon) |c| {
                    rename_field.set(arg[c + 1 ..]);
                    saveRename();
                }
            };
        }
        // `menu:<site>`: the site card's menu open, as a right click opens it.
        if (std.mem.startsWith(u8, o, "menu")) {
            if (sites.find(arg) != null) menu = .{
                .of = .{
                    .item = .{
                        .local = gpa.dupe(u8, arg) catch arg,
                    },
                },
                .x = 900,
                .y = 420,
            };
        }
    }
    // `DESKTOP_VIEW=settings[-advanced]`: Home on its Settings page (for screenshots).
    if (env.get("DESKTOP_VIEW")) |v| if (std.mem.startsWith(u8, v, "settings")) {
        if (active == null) showHome();
        openSettings();
        settings_advanced = std.mem.endsWith(u8, v, "-advanced");
    };
    // `DESKTOP_OPEN_LIVE=<address>`: a project elsewhere opened, as a Cloud project is (tests).
    // A self-hosted site among Desktop's opens as its own (`servers`).
    if (env.get("DESKTOP_OPEN_LIVE")) |live| {
        if (servers.find(live)) |i| openServerTab(i) else openProjectTab(hostOf(live), "", live, "");
        // `DESKTOP_VIEW=clone`: its Clone to this Mac pressed.
        if (env.get("DESKTOP_VIEW")) |v| if (std.mem.eql(u8, v, "clone")) {
            if (active) |i| startClone(tabs.items[i].project);
        };
    }
    // `DESKTOP_VIEW=project-advanced`: the opened project's Advanced unfolded (screenshots).
    if (env.get("DESKTOP_VIEW")) |v| if (std.mem.eql(u8, v, "project-advanced")) {
        if (active) |i| {
            const pt = tabs.items[i].project;
            pt.advanced = true;
            pt.scroll = project.maxScroll(projectPage(i), u);
        }
    };
    if (env.get("DESKTOP_SIGN_IN") != null and cloud.status == .signed_out) cloud.signIn();
    welcomeIfNew();
    // `publr://` links: the one that opened Desktop, and each after.
    platform.onOpenUrl(onOpenUrl);
    if (self_test) std.debug.print("desktop: window {d}, {d} sites, {d} tabs\n", .{ window.number(), sites.list.items.len, tabs.items.len });
    platform.run();
}

fn themeFor(a: platform.Appearance) *const themes.Theme {
    return if (a == .dark) &themes.dark else &themes.light;
}

fn buildMenus() void {
    // Titles in the person's language, made again when it changes (the menus copy them).
    var names: [5][128]u8 = undefined;
    const settings_item: platform.MenuItem = .{
        .title = menuTitle(&names[0], translated("Settings…")),
        .key = ",",
        .tag = Tag.settings,
    };
    // Check for Updates… under About, as macOS apps put it (Restart to Update once one is
    // in place); a build from source takes none.
    if (updater_ready and updater.enabled()) {
        platform.setAppMenuItems(&.{
            .{
                .title = menuTitle(&names[1], if (updater.state == .ready) translated("Restart to Update") else translated("Check for Updates…")),
                .tag = Tag.updates,
            },
            .{
                .separator = true,
            },
            settings_item,
        });
    } else {
        platform.setAppMenuItems(&.{settings_item});
    }
    platform.setMenu("File", &.{
        .{
            .title = menuTitle(&names[0], translated("Home")),
            .key = "t",
            .tag = Tag.home,
        },
        .{
            .title = menuTitle(&names[1], translated("Close Tab")),
            .key = "w",
            .tag = Tag.close_tab,
        },
        .{
            .separator = true,
        },
        .{
            .title = menuTitle(&names[2], translated("Add Self-Hosted Site\u{2026}")),
            .tag = Tag.add_server,
        },
    });
    platform.setMenu("View", &.{
        .{
            .title = menuTitle(&names[0], translated("Reload")),
            .key = "r",
            .tag = Tag.reload,
        },
        .{
            .title = menuTitle(&names[1], translated("Open in Browser")),
            .key = "B",
            .tag = Tag.open_in_browser,
        },
        .{
            .separator = true,
        },
        .{
            .title = menuTitle(&names[2], translated("Refresh Sites")),
            .tag = Tag.refresh_sites,
        },
    });
    var tab_items: [9]platform.MenuItem = undefined;
    var tab_names: [9][128]u8 = undefined;
    const digits = [_][:0]const u8{ "1", "2", "3", "4", "5", "6", "7", "8", "9" };
    for (&tab_items, 0..) |*it, i| {
        var words: [128]u8 = undefined;
        it.* = .{
            .title = menuTitle(&tab_names[i], fill(&words, translated("Tab {number}"), .{
                .number = i + 1,
            })),
            .key = digits[i],
            .tag = @intCast(Tag.tab + i),
        };
    }
    platform.setMenu("Tabs", &tab_items);
}

/// `text` with its `{name}`s filled (`i18n.fill`), in `a`.
fn filled(a: std.mem.Allocator, text: []const u8, values: anytype) ![]const u8 {
    const buf = try a.alloc(u8, text.len + 1024);
    return fill(buf, text, values);
}

/// `text` ended with a zero, as a menu takes it, in `buf`.
fn menuTitle(buf: *[128]u8, text: []const u8) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}", .{text}, 0) catch "";
}

// What is drawn: the bar's and Home's states, made from Desktop's.

fn barState(titles: *[64][]const u8) bar.State {
    const n = @min(tabs.items.len, titles.len);
    for (tabs.items[0..n], 0..) |t, i| titles[i] = t.name;
    return .{
        .titles = titles[0..n],
        .active = active,
        .hover = switch (hover) {
            .bar => |b| b,
            else => .none,
        },
        .width = @floatCast(window.size().w),
    };
}

/// The projects the filter shows, as Home items, each once (rebuilt every call; valid until
/// the next). A folder on this Mac deployed to a Cloud project is one item with it.
fn viewItems() []const home.Item {
    _ = frame_arena.reset(.retain_capacity);
    const a = frame_arena.allocator();
    items.clearRetainingCapacity();
    item_refs.clearRetainingCapacity();
    switch (view) {
        // A self-hosted site's copy is that site's card, as a shared site's copy is its own.
        .recents => for (recents.items) |name| {
            const s = sites.find(name) orelse continue;
            if (serverOf(s)) |i| addServer(a, i) else addLocal(a, name);
        },
        .all => {
            // Each folder's sites, then everything on Cloud as one section.
            for (sites.list.items) |s| if (s.live.len == 0 and serverOf(s) == null) addLocal(a, s.name);
            for (sites.list.items) |s| if (s.live.len > 0 and serverOf(s) == null) addLocal(a, s.name);
            addUnlinked(a, null);
            addServers(a);
            groupItems(a);
        },
        .servers => addServers(a),
        // On this Mac: sites no one else sees. A shared site's copy is the shared site's.
        .local => {
            for (sites.list.items) |s| if (s.live.len == 0) addLocal(a, s.name);
            groupItems(a);
        },
        .folder => |i| {
            const folders = folderList();
            if (i < folders.len) for (sites.list.items) |s| {
                if (s.live.len == 0 and std.mem.eql(u8, siteWhere(s), folder_paths[i])) addLocal(a, s.name);
            };
        },
        .dev => for (sites.list.items) |s| if (isDevBuild(s)) addLocal(a, s.name),
        .cloud => {
            for (sites.list.items) |s| {
                if (s.live.len > 0 and serverOf(s) == null) addLocal(a, s.name);
            }
            addUnlinked(a, null);
        },
        .space => |i| {
            for (sites.list.items) |s| if (linkedProject(s)) |at| if (at.space == i) addLocal(a, s.name);
            addUnlinked(a, i);
        },
        .settings => {},
    }
    return items.items;
}

/// Each item's section: the folder its site is in (a folder of sites, or the folder that
/// holds a single site), Cloud's projects under On Cloud. The site list comes by folder
/// already, the default one first.
fn groupItems(a: std.mem.Allocator) void {
    for (items.items, item_refs.items) |*it, ref| switch (ref) {
        .local => |name| {
            const s = sites.find(name) orelse continue;
            it.group = if (s.live.len > 0) translated("Shared on Cloud") else shortFolder(a, siteWhere(s));
        },
        .cloud => it.group = translated("Shared on Cloud"),
        .server => it.group = translated("Self hosted"),
    };
}

/// "Download media · 120 MB": the size said before anything comes down; "Downloading media…"
/// while it does.
fn mediaTitle(m: syncing.Media) []const u8 {
    if (m.downloading) return translated("Downloading media\u{2026}");
    if (m.bytes == 0) return translated("Download media");
    const mib = @as(f64, @floatFromInt(m.bytes)) / (1024 * 1024);
    const size = if (mib >= 1024)
        std.fmt.allocPrint(frame_arena.allocator(), "{d:.1} GB", .{mib / 1024}) catch ""
    else
        std.fmt.allocPrint(frame_arena.allocator(), "{d:.0} MB", .{@max(1, mib)}) catch "";
    return filled(frame_arena.allocator(), translated("Download media \u{00b7} {size}"), .{
        .size = size,
    }) catch translated("Download media");
}

/// A site a development build of Publr made: Cloud's Publr cannot open it until it is
/// converted to a regular build.
fn isDevBuild(s: @import("sites.zig").Site) bool {
    const st = s.standing orelse return false;
    return s.live.len == 0 and st.state == .local_only;
}

/// A shared site's card line: its address, or what needs the person (a review waiting, a
/// failure). Its copy on this Mac follows Cloud by itself and is not spoken of.
fn sharedDetail(s: @import("sites.zig").Site, state: syncing.State, buf: []u8) []const u8 {
    if (state == .waiting and syncing.reviewOf(s.name) != null) return translated("Review waiting");
    if (state == .failed) return syncing.labelOf(s.name, state, buf, serverOf(s) != null);
    return hostOf(s.live);
}

/// The self-hosted site a folder on this Mac is a copy of (`publr clone <address>`), by its
/// place in `servers.list`; null for any other folder.
fn serverOf(s: @import("sites.zig").Site) ?usize {
    if (s.live.len == 0) return null;
    return servers.find(s.live);
}

/// The copy on this Mac of the self-hosted site at `address`, if there is one.
fn serverCopy(address: []const u8) ?@import("sites.zig").Site {
    for (sites.list.items) |s| {
        if (s.live.len > 0 and servers_module.sameSite(s.live, address)) return s;
    }
    return null;
}

/// Sites whose update failed, with why: their card says so until one succeeds.
var update_failed: std.StringHashMapUnmanaged([]const u8) = .empty;

/// The folder a site on this Mac is in: its folder of sites, or the folder that holds a
/// single site.
fn siteWhere(s: @import("sites.zig").Site) []const u8 {
    return if (std.mem.eql(u8, s.entry, s.folder)) std.fs.path.dirname(s.folder) orelse s.folder else s.entry;
}

var folder_list: [32]home.Space = undefined;
/// The folders' full paths, beside `folder_list` (valid until the site list is read again).
var folder_paths: [32][]const u8 = undefined;
var folder_names: [32][1024]u8 = undefined;

/// The folders sites on this Mac are in, in the list's order (the default one first), each
/// with its count.
fn folderList() []const home.Space {
    var n: usize = 0;
    outer: for (sites.list.items) |s| {
        if (s.live.len > 0) continue;
        const where = siteWhere(s);
        for (folder_paths[0..n], 0..) |p, k| if (std.mem.eql(u8, p, where)) {
            folder_list[k].count += 1;
            continue :outer;
        };
        if (n == folder_list.len) continue;
        folder_paths[n] = where;
        folder_list[n] = .{
            .name = sites_module.shortPath(&folder_names[n], home_dir, where),
            .count = 1,
        };
        n += 1;
    }
    return folder_list[0..n];
}

const ProjectAt = struct {
    space: usize,
    project: usize,
};

/// The Cloud project a folder on this Mac was deployed to: the one live at its address.
fn linkedProject(s: @import("sites.zig").Site) ?ProjectAt {
    if (s.live.len == 0) return null;
    for (cloud.spaces, 0..) |sp, i| for (sp.projects, 0..) |p, k| {
        if (std.mem.eql(u8, hostOf(p.address), hostOf(s.live))) return .{
            .space = i,
            .project = k,
        };
    };
    return null;
}

/// Whether a folder on this Mac is the working copy of the project.
fn hasLocalCopy(p: @import("cloud.zig").Project) bool {
    for (sites.list.items) |s| {
        if (s.live.len > 0 and std.mem.eql(u8, hostOf(s.live), hostOf(p.address))) return true;
    }
    return false;
}

/// Cloud's projects with no copy on this Mac: every space's, or one's.
fn addUnlinked(a: std.mem.Allocator, only: ?usize) void {
    for (cloud.spaces, 0..) |sp, i| {
        if (only) |o| if (o != i) continue;
        for (sp.projects, 0..) |p, k| if (!hasLocalCopy(p)) addProject(a, i, k);
    }
}

fn addLocal(a: std.mem.Allocator, name: []const u8) void {
    const s = sites.find(name) orelse return;
    // A folder linked to a Cloud project is that project: one card, marked as both, saying
    // whether this Mac is in sync with Cloud. `sync.zig` keeps the folder so.
    const linked = s.live.len > 0;
    var state: syncing.State = .checking;
    if (linked) {
        var db: [512]u8 = undefined;
        syncing.check(s.name, siteDir(&db, s.name), s.live, nowMs(), false);
        state = syncing.stateOf(s.name) orelse .checking;
    }
    const label_buf = a.alloc(u8, 128) catch return;
    const coming_up = !s.running and isStarting(s.name);
    const detail = if (coming_up) translated("Starting\u{2026}") else if (linked) sharedDetail(s, state, label_buf) else if (s.running) translated("Running") else translated("Stopped");
    var kb: [256]u8 = undefined;
    // A linked folder's card is the Cloud site: always Cloud's picture, never this Mac's
    // copy's (none until Cloud's is taken).
    const key = if (linked) blk: {
        const at = linkedProject(s) orelse break :blk null;
        var nb: [256]u8 = undefined;
        const tname = std.fmt.bufPrint(&nb, "cloud-{s}", .{cloud.spaces[at.space].projects[at.project].slug}) catch break :blk null;
        break :blk thumbs.key(&kb, tname);
    } else thumbs.key(&kb, s.name);
    const thumb = if (key) |k| a.dupe(u8, k) catch null else null;
    items.append(gpa, .{
        .name = shownName(s),
        .detail = detail,
        .kind = if (linked) .both else .local,
        .running = if (linked) state != .failed else s.running,
        // The amber dot: a review waiting, or a server coming up.
        .changed = coming_up or (linked and state == .waiting and syncing.reviewOf(s.name) != null),
        .thumb = thumb,
        .badge = if (update_failed.get(s.name) != null) .update_failed else if (isDevBuild(s)) .dev_build else .none,
    }) catch return;
    item_refs.append(gpa, .{
        .local = intern(s.name),
    }) catch {};
}

/// Site names kept for as long as Desktop runs: what a card or an open menu holds stays
/// valid when the site list is read again (which frees the list's own copies).
var interned: std.StringHashMapUnmanaged(void) = .empty;

fn intern(name: []const u8) []const u8 {
    if (interned.getKey(name)) |kept| return kept;
    const kept = gpa.dupe(u8, name) catch return "";
    interned.put(gpa, kept, {}) catch return kept;
    return kept;
}

/// The site's folder, copied into `buf` (the list's own copy is freed when it is read again).
fn siteDir(buf: []u8, name: []const u8) []const u8 {
    const folder = sites.folderOf(name);
    if (folder.len > buf.len) return "";
    @memcpy(buf[0..folder.len], folder);
    return buf[0..folder.len];
}

/// A folder as people read it (`~/Publr/shop`), in `a`.
/// A failure's reason as the project's callout says it: a capital first.
fn whyText(a: std.mem.Allocator, why: []const u8) []const u8 {
    if (why.len == 0) return "";
    const copy = a.dupe(u8, why) catch return why;
    copy[0] = std.ascii.toUpper(copy[0]);
    return copy;
}

fn shortFolder(a: std.mem.Allocator, folder: []const u8) []const u8 {
    var buf: [1024]u8 = undefined;
    return a.dupe(u8, sites_module.shortPath(&buf, home_dir, folder)) catch "";
}

/// A build's path as people read it; empty stays empty (no build chosen).
fn shortBuild(a: std.mem.Allocator, path: []const u8) []const u8 {
    return if (path.len == 0) "" else shortFolder(a, path);
}

/// The site's folder in the Finder.
fn showInFinder(name: []const u8) void {
    var buf: [1024]u8 = undefined;
    const folder = sites.folderOf(name);
    if (folder.len == 0) return;
    platform.openInBrowser(std.fmt.bufPrintSentinel(&buf, "file://{s}", .{folder}, 0) catch return);
}

/// The site's folder, whole, on the clipboard: `cd` there in Terminal and start an agent.
fn copyPath(name: []const u8) void {
    const folder = sites.folderOf(name);
    if (folder.len > 0) platform.setClipboardText(folder);
}

fn siteRunning(name: []const u8) bool {
    const s = sites.find(name) orelse return false;
    return s.running;
}

/// A folder's sync needs a sign-on token for its project; Cloud gives one when signed in. A
/// self-hosted site's copy has none to be had: its sign-in is the command's (`publr login`).
fn syncSignOn(site: []const u8) void {
    if (cloud.token == null or servers.find(site) != null) return syncing.cannotSignIn(site);
    cloud.signOnTo(syncing.slugOf(site), syncSignedOn);
}

fn syncSignedOn(signed: @import("cloud.zig").SignedOn) void {
    syncing.signedOn(signed.slug, if (signed.problem == null and signed.token.len > 0) signed.token else null);
}

fn syncChanged() void {
    refreshSites();
    redrawAll();
}

/// How many projects each filter holds, each once.
fn counts() struct {
    all: usize,
    local: usize,
    cloud: usize,
    dev: usize,
} {
    var mine: usize = 0;
    var dev: usize = 0;
    // A self-hosted site's copy is counted once, as that site.
    var copies: usize = 0;
    for (sites.list.items) |s| {
        if (s.live.len == 0) mine += 1;
        if (isDevBuild(s)) dev += 1;
        if (serverOf(s) != null) copies += 1;
    }
    var unlinked: usize = 0;
    var on_cloud: usize = 0;
    for (cloud.spaces) |sp| for (sp.projects) |p| {
        on_cloud += 1;
        if (!hasLocalCopy(p)) unlinked += 1;
    };
    return .{
        .all = sites.list.items.len - copies + unlinked + servers.list.items.len,
        .local = mine,
        .cloud = on_cloud,
        .dev = dev,
    };
}

fn hostOf(address: []const u8) []const u8 {
    const h = if (std.mem.indexOf(u8, address, "://")) |i| address[i + 3 ..] else address;
    return std.mem.trimEnd(u8, h, "/");
}

fn addProject(a: std.mem.Allocator, space: usize, k: usize) void {
    const p = cloud.spaces[space].projects[k];
    const detail = std.fmt.allocPrint(a, "{s}\u{00a0}\u{00b7}\u{00a0}{s}", .{ hostOf(p.address), if (p.preview) translated("Preview") else translated("Live") }) catch return;
    var kb: [256]u8 = undefined;
    var nb: [256]u8 = undefined;
    const tname = std.fmt.bufPrint(&nb, "cloud-{s}", .{p.slug}) catch return;
    const thumb = if (thumbs.key(&kb, tname)) |key| a.dupe(u8, key) catch null else null;
    items.append(gpa, .{
        .name = p.name,
        .detail = detail,
        .kind = .cloud,
        .running = std.mem.eql(u8, p.state, "ready"),
        .thumb = thumb,
    }) catch return;
    item_refs.append(gpa, .{
        .cloud = .{
            .space = space,
            .project = k,
        },
    }) catch {};
}

/// Thumbnail names of the Cloud projects listed ("cloud-<slug>").
fn cloudThumbNames() []const []const u8 {
    const a = frame_arena.allocator();
    var names: std.ArrayList([]const u8) = .empty;
    for (cloud.spaces) |sp| for (sp.projects) |p| {
        names.append(a, std.fmt.allocPrint(a, "cloud-{s}", .{p.slug}) catch continue) catch {};
    };
    return names.items;
}

/// The Cloud listing changed (signed in or out, listed again).
fn cloudChanged() void {
    if (cloud.problem) |pr| std.debug.print("desktop: cloud: {s}\n", .{pr});
    if (sheet_error_listing and cloud.spaces.len > 0) {
        sheet_error = null;
        sheet_error_listing = false;
    }
    // Links are read again from disk so each is judged against this listing.
    sites.refresh();
    noteRemovedOnCloud();
    forgetRemovedLinks();
    syncTabs();
    thumbs.loadSaved(cloudThumbNames());
    // Pictures of the live sites; previews are private.
    for (cloud.spaces) |sp| for (sp.projects) |p| if (!p.preview) {
        var nb: [256]u8 = undefined;
        thumbs.take(std.fmt.bufPrint(&nb, "cloud-{s}", .{p.slug}) catch continue, p.address);
    };
    // A filter that is no longer offered falls back to the whole list.
    switch (view) {
        .cloud => if (cloud.status != .signed_in) {
            view = .all;
        },
        .space => |i| if (cloud.spaces.len < 2 or i >= cloud.spaces.len) {
            view = if (cloud.status == .signed_in) .cloud else .all;
        },
        else => {},
    }
    if (open_sheet == .welcome and welcome_step == .start and cloud.status == .signed_in) showWelcomeStep(.tools);
    if (deploy_after_sign_in) |name| if (cloud.status != .signing_in) {
        deploy_after_sign_in = null;
        if (cloud.status == .signed_in) deploy(name);
        gpa.free(name);
    };
    redrawAll();
}

fn homeState() home.State {
    const size = window.size();
    // A folder no longer listed (or the only one left) falls back to On this Mac.
    switch (view) {
        .folder => |i| if (folderList().len < 2 or i >= folderList().len) {
            view = .local;
        },
        else => {},
    }
    const its = viewItems();
    const folders = folderList();
    const counted = counts();
    var st: home.State = .{
        .top = bar.height,
        .width = @floatCast(size.w),
        .height = @floatCast(size.h),
        .view = view,
        .layout = layout,
        .items = its,
        .all_count = counted.all,
        .local_count = counted.local,
        .dev_count = counted.dev,
        .servers_count = servers.list.items.len,
        .cloud_count = counted.cloud,
        .spaces = spaceList(),
        .folders = folders,
        .account = switch (cloud.status) {
            .signed_out => .signed_out,
            .signing_in => .signing_in,
            .signed_in => .{
                .signed_in = if (cloud.account.len > 0) cloud.account else "Publr Cloud",
            },
        },
        .hover = switch (hover) {
            .home => |h| h,
            else => .none,
        },
        .scroll = scroll,
        .menu = null,
        .title = switch (view) {
            .recents => translated("Recent"),
            .all => translated("All projects"),
            .local => translated("On this Mac"),
            .folder => |i| if (i < folders.len) folders[i].name else translated("On this Mac"),
            .cloud => translated("Shared on Cloud"),
            .dev => translated("Dev builds"),
            .servers => translated("Self hosted"),
            .space => |i| if (i < cloud.spaces.len) cloud.spaces[i].name else translated("On Cloud"),
            .settings => translated("Settings"),
        },
    };
    st.start_all = startAllState();
    if (menu) |m| st.menu = .{
        .x = m.x,
        .y = if (m.of == .account) home.accountMenuBottom(st) else m.y,
        .items = menuItems(m.of),
        .above = m.of == .account,
    };
    return st;
}

var space_list: [32]home.Space = undefined;

fn spaceList() []const home.Space {
    const n = @min(cloud.spaces.len, space_list.len);
    for (cloud.spaces[0..n], 0..) |sp, i| space_list[i] = .{
        .name = sp.name,
        .count = sp.projects.len,
    };
    return space_list[0..n];
}

fn menuItems(of: @FieldType(@typeInfo(@TypeOf(menu)).optional.child, "of")) []const home.MenuItem {
    return switch (of) {
        .item => |r| switch (r) {
            .local => |name| siteMenu(name),
            .cloud => projectMenu(),
            .server => serverMenu(),
        },
        .account => accountMenu(),
    };
}

fn projectMenu() []const home.MenuItem {
    const list = [_]home.MenuItem{
        .{
            .title = translated("Open"),
            .tag = Action.open_project,
        },
        .{
            .title = translated("Open admin"),
            .tag = Action.open_admin,
        },
        .{
            .title = translated("View live site"),
            .tag = Action.view_live,
        },
        .{
            .separator = true,
        },
        .{
            .title = translated("Rename\u{2026}"),
            .tag = Action.rename,
        },
        .{
            .title = translated("Open in dashboard"),
            .tag = Action.project_dashboard,
        },
    };
    @memcpy(menu_items[0..list.len], &list);
    return menu_items[0..list.len];
}

fn accountMenu() []const home.MenuItem {
    const list = [_]home.MenuItem{
        .{
            .title = translated("Open dashboard"),
            .tag = Action.open_dashboard,
        },
        .{
            .title = translated("Settings…"),
            .tag = Action.settings,
        },
        .{
            .separator = true,
        },
        .{
            .title = translated("Sign out"),
            .tag = Action.sign_out,
        },
    };
    @memcpy(menu_items[0..list.len], &list);
    return menu_items[0..list.len];
}

var menu_items: [12]home.MenuItem = undefined;

fn siteMenu(name: []const u8) []const home.MenuItem {
    const s = sites.find(name) orelse return &.{};
    if (s.live.len > 0) {
        // Shared: the Cloud site is the site and is worked on there; this folder is a copy for
        // agents, kept equal to Cloud by Desktop. People never send anything from it.
        var n: usize = 0;
        for ([_]?home.MenuItem{
            .{
                .title = translated("Open"),
                .tag = Action.open,
            },
            .{
                .title = translated("Open admin"),
                .tag = Action.open_admin,
            },
            .{
                .title = translated("View site"),
                .tag = Action.view_live_local,
            },
            if (syncing.reviewOf(name) != null) .{
                .title = translated("Open review"),
                .tag = Action.open_review,
            } else null,
            if (syncing.mediaOf(name)) |m| if (m.held) null else .{
                .title = mediaTitle(m),
                .tag = Action.download_media,
                .enabled = !m.downloading,
            } else null,
            .{
                .separator = true,
            },
            .{
                .title = translated("Show in Finder"),
                .tag = Action.finder,
            },
            .{
                .title = translated("Copy path"),
                .tag = Action.copy_path,
            },
            .{
                .title = translated("Rename\u{2026}"),
                .tag = Action.rename,
            },
            .{
                .separator = true,
            },
            .{
                .title = translated("Remove copy from this Mac"),
                .tag = Action.trash,
            },
        }) |item| if (item) |it| {
            menu_items[n] = it;
            n += 1;
        };
        return menu_items[0..n];
    }
    // A dev build is converted to a regular build where Share on Cloud would be; a site on
    // this Mac updates by itself, so no update is offered.
    const dev = isDevBuild(s);
    var n: usize = 0;
    for ([_]?home.MenuItem{
        .{
            .title = translated("Open"),
            .tag = Action.open,
        },
        .{
            .title = translated("Open admin"),
            .tag = Action.open_admin,
        },
        .{
            .title = translated("View site"),
            .tag = Action.view_site,
        },
        if (dev) .{
            .title = translated("Convert to regular build\u{2026}"),
            .tag = Action.upgrade,
        } else .{
            .title = translated("Share on Cloud\u{2026}"),
            .tag = Action.deploy,
        },
        .{
            .separator = true,
        },
        .{
            .title = translated("Show in Finder"),
            .tag = Action.finder,
        },
        .{
            .title = translated("Copy path"),
            .tag = Action.copy_path,
        },
        .{
            .title = translated("Rename\u{2026}"),
            .tag = Action.rename,
        },
        if (s.running) .{
            .title = translated("Stop"),
            .tag = Action.stop,
        } else .{
            .title = translated("Start"),
            .tag = Action.start,
        },
        .{
            .separator = true,
        },
        .{
            .title = translated("Move to Trash"),
            .tag = Action.trash,
        },
    }) |item| if (item) |it| {
        menu_items[n] = it;
        n += 1;
    };
    return menu_items[0..n];
}

// Events.

/// When the last key or click reached a field, by the wall clock: the caret stays on after it.
var typed_ms: i64 = 0;
/// How long the caret is on, then off, while a field takes typing.
const blink_ms: i64 = 530;

/// The caret blinks while a field takes typing, steady for a moment after each key or click.
fn blink(win: *platform.Window, event: platform.Event) void {
    const now = std.Io.Timestamp.now(io, .real).toMilliseconds();
    switch (event) {
        .text, .text_command, .mouse_down => {
            typed_ms = now;
            u.caret_off = false;
        },
        .frame => if (win.text_input) {
            const off = @mod(@divFloor(now - typed_ms, blink_ms), 2) == 1;
            if (off != u.caret_off) {
                u.caret_off = off;
                redrawAll();
            }
        },
        else => {},
    }
}

fn onEvent(_: ?*anyopaque, win: *platform.Window, event: platform.Event) void {
    blink(win, event);
    // Back from installing a tool, or from Cursor's own Install.
    if (event == .focus) focused = event.focus;
    if (event == .focus and event.focus) {
        tools.check();
        freshenSites();
        checkThumbs();
        readShared();
        redrawAll();
    }
    if (open_sheet != null) switch (event) {
        .frame, .resize, .appearance => {},
        else => return sheetEvent(win, event),
    };
    switch (event) {
        .frame => if (dirty) draw(),
        .resize => redrawAll(),
        .appearance => |a| if (!theme_forced) {
            theme = themeFor(a);
            redrawAll();
        },
        .mouse_move => |m| setHover(win, hitAt(m.x, m.y)),
        .mouse_leave => setHover(win, .none),
        .scroll => |sc| if (active) |i| {
            const pt = tabs.items[i].project;
            if (pt.menu_open) return;
            const dy: f32 = @floatCast(if (sc.precise) sc.dy else sc.dy * 10);
            const next = std.math.clamp(pt.scroll - dy, 0, project.maxScroll(projectPage(i), u));
            if (next != pt.scroll) {
                pt.scroll = next;
                redrawAll();
            }
        } else if (menu == null) {
            const max = if (view == .settings) settings.maxScroll(settingsState(), u) else home.maxScroll(homeState());
            const dy: f32 = @floatCast(if (sc.precise) sc.dy else sc.dy * 10);
            const next = std.math.clamp(scroll - dy, 0, max);
            if (next != scroll) {
                scroll = next;
                redrawAll();
            }
        },
        .key_down => |k| if (k.code == .escape) {
            if (active) |i| tabs.items[i].project.menu_open = false;
            menu = null;
            redrawAll();
        },
        .mouse_down => |m| click(win, m),
        else => {},
    }
}

fn hitAt(x: f64, y: f64) Hover {
    var titles: [64][]const u8 = undefined;
    if (y < bar.height and menu == null) {
        const t = bar.hit(barState(&titles), x, y);
        return if (t == .none) .none else .{
            .bar = t,
        };
    }
    if (active) |i| {
        const pt = project.hit(projectPage(i), u, x, y);
        return if (pt == .none) .none else .{
            .project = pt,
        };
    }
    if (view == .settings and x >= home.sidebar_width and menu == null) {
        const st = settings.hit(settingsState(), u, x, y);
        return if (st == .none) .none else .{
            .settings = st,
        };
    }
    const t = home.hit(homeState(), u, x, y);
    return if (t == .none) .none else .{
        .home = t,
    };
}

fn setHover(win: *platform.Window, h: Hover) void {
    if (std.meta.eql(h, hover)) return;
    // "Copied" lasts while the pointer stays on it.
    if (std.meta.eql(hover, Hover{ .project = .copy_path })) if (active) |i| {
        tabs.items[i].project.copied = false;
    };
    markHover(hover, h);
    hover = h;
    win.setCursor(switch (h) {
        .bar => |b| switch (b) {
            .home, .tab, .tab_close, .plus => .pointer,
            else => .arrow,
        },
        .home => |t| switch (t) {
            .none, .outside_menu => .arrow,
            else => .pointer,
        },
        .project, .settings => .pointer,
        .none => .arrow,
    });
}

fn click(win: *platform.Window, m: platform.event.Mouse) void {
    switch (hitAt(m.x, m.y)) {
        .none => if (m.y < bar.height) {
            // The bar's empty part (or the lights' corner).
            if (m.clicks == 2) win.titlebarDoubleClick() else win.dragWindow();
        },
        .bar => |b| switch (b) {
            .bar => if (m.clicks == 2) win.titlebarDoubleClick() else win.dragWindow(),
            .home => showHome(),
            .plus => openNewSite(),
            .tab => |i| showTab(i),
            .tab_close => |i| closeTab(i),
            .none => {},
        },
        .home => |t| clickHome(t, m),
        .project => |t| if (active) |i| clickProject(i, t),
        .settings => |t| clickSettings(t),
    }
}

fn clickHome(t: home.Target, m: platform.event.Mouse) void {
    switch (t) {
        .outside_menu => menu = null,
        .menu_item => |k| {
            const of = menu.?.of;
            const tag = menuItems(of)[k].tag;
            menu = null;
            switch (of) {
                .item => |r| switch (r) {
                    .local => |name| act(name, tag),
                    .cloud => |c| actProject(c.space, c.project, tag),
                    .server => |i| actServer(i, tag),
                },
                .account => actAccount(tag),
            }
        },
        .recents => setView(.recents),
        .all => setView(.all),
        .local => setView(.local),
        .dev => setView(.dev),
        .servers => setView(.servers),
        .folder => |i| setView(.{
            .folder = i,
        }),
        .cloud => setView(.cloud),
        .space => |i| setView(.{
            .space = i,
        }),
        .settings => openSettings(),
        .show_grid => layout = .grid,
        .show_list => layout = .list,
        .refresh => refreshAll(),
        .item => |i| {
            const r = item_refs.items[i];
            if (m.button == .right) {
                menu = .{
                    .of = .{
                        .item = r,
                    },
                    .x = @floatCast(m.x),
                    .y = @floatCast(m.y),
                };
            } else if (m.mods.command) switch (r) {
                // Command-click: the site itself, in the browser, not its tab.
                .local => |name| viewInBrowser(name),
                .cloud => |c| actProject(c.space, c.project, Action.view_live),
                .server => |k| actServer(k, Action.view_site),
            } else switch (r) {
                .local => |name| openLocal(name),
                .cloud => |c| openProject(c.space, c.project),
                .server => |k| openServerTab(k),
            }
        },
        .item_menu => |i| menu = .{
            .of = .{
                .item = item_refs.items[i],
            },
            .x = @floatCast(m.x),
            .y = @floatCast(m.y + 8),
        },
        .new_site => if (view == .servers) openAddServer() else openNewSite(),
        .start_all => startAll(),
        .sign_in => if (cloud.status == .signed_out) cloud.signIn(),
        .empty_action => switch (home.emptyAction(homeState())) {
            .new_project => openNewSite(),
            .add_site => openAddServer(),
            .sign_in => if (cloud.status == .signed_out) cloud.signIn(),
            .none => {},
        },
        .account => menu = .{
            .of = .account,
            .x = 8,
            .y = 0,
        },
        .none => {},
    }
    hover = .none;
    redrawAll();
}

fn actProject(space: usize, k: usize, tag: u32) void {
    if (space >= cloud.spaces.len or k >= cloud.spaces[space].projects.len) return;
    const p = cloud.spaces[space].projects[k];
    var buf: [512]u8 = undefined;
    switch (tag) {
        Action.open_project => openProject(space, k),
        Action.open_admin => openInBrowserAt("", p.address, "/admin"),
        Action.view_live => platform.openInBrowser(std.fmt.bufPrintSentinel(&buf, "{s}", .{p.address}, 0) catch return),
        Action.project_dashboard => platform.openInBrowser(std.fmt.bufPrintSentinel(&buf, "{s}/projects/{s}", .{ cloud.base, p.slug }, 0) catch return),
        Action.rename => openRename(.{
            .cloud = p.slug,
        }, p.name),
        else => {},
    }
}

fn actAccount(tag: u32) void {
    var buf: [512]u8 = undefined;
    switch (tag) {
        Action.open_dashboard => platform.openInBrowser(std.fmt.bufPrintSentinel(&buf, "{s}", .{cloud.base}, 0) catch return),
        Action.sign_out => {
            cloud.signOut();
            if (view == .space or view == .cloud) view = .all;
        },
        Action.settings => openSettings(),
        else => {},
    }
}

/// A Cloud project's own tab: its dashboard.
fn openProject(space: usize, k: usize) void {
    // The list may have been read again since Home was drawn.
    if (space >= cloud.spaces.len or k >= cloud.spaces[space].projects.len) return;
    const p = cloud.spaces[space].projects[k];
    var folder: []const u8 = "";
    for (sites.list.items) |s| if (s.live.len > 0 and std.mem.eql(u8, hostOf(s.live), hostOf(p.address))) {
        folder = s.name;
    };
    openProjectTab(p.name, folder, p.address, cloud.spaces[space].name);
}

/// A project's tab (its tab again when open), its dashboard: `folder` is its folder on
/// this Mac and `live` its Cloud address, either empty.
fn openProjectTab(name: []const u8, folder: []const u8, live: []const u8, space: []const u8) void {
    if (projectTabOf(folder, live)) |i| return showTab(i);
    const pt = gpa.create(ProjectTab) catch return;
    pt.* = .{
        .arena = .init(gpa),
    };
    const a = pt.arena.allocator();
    pt.folder = a.dupe(u8, folder) catch "";
    pt.live = a.dupe(u8, live) catch "";
    pt.space = a.dupe(u8, space) catch "";
    if (folder.len > 0) {
        var db: [512]u8 = undefined;
        const local = sites.find(folder);
        // The tab's own copies: the site list's are freed whenever it is read again.
        const base = if (pt.live.len > 0) pt.live else if (local) |s| a.dupe(u8, s.address) catch "" else "";
        pt.apps = project.readApps(io, a, siteDir(&db, folder), base);
        rememberRecent(folder);
        takeAppThumbs(folder, pt.apps);
    } else if (pt.live.len > 0) {
        pt.apps_loading = true;
        startRemote(.apps, pt.live, "");
    }
    tabs.append(gpa, .{
        .name = gpa.dupe(u8, name) catch return,
        .project = pt,
    }) catch return;
    showTab(tabs.items.len - 1);
}

// A project's Rename: one on Cloud (or a folder linked to it) is renamed on Cloud, its address
// unchanged, and reads its new name from there; a site only on this Mac takes the new name as
// its folder's, as `publr rename` does.

/// The Cloud project a folder on this Mac is the working copy of, while Cloud lists it.
fn cloudProjectOf(live: []const u8) ?@import("cloud.zig").Project {
    if (live.len == 0) return null;
    for (cloud.spaces) |sp| for (sp.projects) |p| {
        if (std.mem.eql(u8, hostOf(p.address), hostOf(live))) return p;
    };
    return null;
}

/// A site's name as people see it: a linked folder's is its Cloud project's.
fn shownName(s: sites_module.Site) []const u8 {
    const p = cloudProjectOf(s.live) orelse return s.name;
    return p.name;
}

/// Rename for the site `name` on this Mac: on Cloud when it is linked there.
fn renameLocal(name: []const u8) void {
    const s = sites.find(name) orelse return;
    if (s.live.len == 0) return openRename(.{
        .local = name,
    }, name);
    // A linked folder Cloud does not list (signed out, or another account's): nothing to
    // rename it on.
    const p = cloudProjectOf(s.live) orelse return;
    openRename(.{
        .cloud = p.slug,
    }, p.name);
}

/// Rename on an app's card: the name people read for it, as Settings, Apps in the admin does.
fn renameApp(pt: *const ProjectTab, app: project.App) void {
    for ([_][]const u8{ rename_app_of.folder, rename_app_of.live }) |held| if (held.len > 0) gpa.free(held);
    rename_app_of = .{};
    rename_app_of.folder = gpa.dupe(u8, pt.folder) catch return;
    rename_app_of.live = gpa.dupe(u8, pt.live) catch return;
    openRename(.{
        .app = app.name,
    }, app.label);
}

fn openRename(target: @TypeOf(rename_target), current: []const u8) void {
    switch (rename_target) {
        inline else => |held| if (held.len > 0) gpa.free(held),
    }
    if (rename_current.len > 0) gpa.free(rename_current);
    rename_target = switch (target) {
        .cloud => |slug| .{
            .cloud = gpa.dupe(u8, slug) catch return,
        },
        .local => |name| .{
            .local = gpa.dupe(u8, name) catch return,
        },
        .app => |name| .{
            .app = gpa.dupe(u8, name) catch return,
        },
    };
    rename_current = gpa.dupe(u8, current) catch "";
    rename_field.set(current);
    open_sheet = .rename;
    sheet_focus = 0;
    sheet_error = null;
    sheet_busy = null;
    sheet_hover = .none;
    window.setTextInput(true);
    redrawAll();
}

/// The name typed, and why it cannot be the new one (null: it can; empty: no reason to say).
fn renameProblem(typed: []const u8) ?[]const u8 {
    if (typed.len == 0 or std.mem.eql(u8, typed, rename_current)) return "";
    return switch (rename_target) {
        .cloud => if (typed.len > 60) translated("At most 60 characters.") else null,
        .local => nameProblem(typed),
        .app => if (typed.len > 64) translated("At most 64 characters.") else null,
    };
}

fn renameState(fields: *[2]sheet.Field) sheet.State {
    const size = window.size();
    const typed = std.mem.trim(u8, rename_field.value(), " ");
    const problem = renameProblem(typed);
    const hint = switch (rename_target) {
        .cloud => translated("Its address stays the same."),
        .local => translated("Also the folder\u{2019}s name, and how the publr command finds it."),
        .app => translated("Its address and its content stay as they are."),
    };
    const note: ?sheet.Note = if (sheet_error) |e| .{
        .text = e,
        .kind = .bad,
    } else if (problem) |pr| (if (pr.len > 0) sheet.Note{
        .text = pr,
        .kind = .bad,
    } else .{
        .text = hint,
    }) else .{
        .text = hint,
    };
    fields[0] = .{
        .label = if (rename_target == .app) translated("App name") else translated("Project name"),
        .field = &rename_field,
        .note = note,
    };
    return .{
        .title = (if (rename_target == .app) filled(frame_arena.allocator(), translated("Rename {app}"), .{
            .app = rename_current,
        }) else filled(frame_arena.allocator(), translated("Rename {project}"), .{
            .project = rename_current,
        })) catch "",
        .description = "",
        .fields = fields[0..1],
        .primary = translated("Rename"),
        .primary_enabled = problem == null,
        .busy = sheet_busy,
        .hover = sheet_hover,
        .window_width = @floatCast(size.w),
        .window_height = @floatCast(size.h),
    };
}

fn saveRename() void {
    if (sheet_busy != null) return;
    const typed = std.mem.trim(u8, rename_field.value(), " ");
    if (renameProblem(typed) != null) return;
    sheet_busy = translated("Saving\u{2026}");
    redrawAll();
    switch (rename_target) {
        .cloud => |slug| cloud.renameProject(slug, typed, renamedOnCloud),
        .local => |name| {
            const job = gpa.create(RenameSite) catch return;
            job.* = .{
                .from = gpa.dupe(u8, name) catch return gpa.destroy(job),
                .to = gpa.dupe(u8, typed) catch return gpa.destroy(job),
            };
            platform.spawn(RenameSite.run, .{job}) catch return;
        },
        .app => |name| RenameApp.start(name, typed),
    }
}

fn renamedOnCloud(problem: ?[]const u8) void {
    sheet_busy = null;
    if (problem) |pr| {
        sheet_error = pr;
        return redrawAll();
    }
    // Its open tab takes the new name now; Home, once Cloud is read again.
    const slug = switch (rename_target) {
        .cloud => |held| held,
        .local, .app => "",
    };
    const name = std.mem.trim(u8, rename_field.value(), " ");
    for (tabs.items) |*t| {
        const linked = cloudProjectOf(t.project.live);
        if (linked != null and std.mem.eql(u8, linked.?.slug, slug)) retitleTab(t, name);
    }
    cloud.refresh();
    closeSheet();
}

fn retitleTab(t: *Tab, name: []const u8) void {
    const kept = gpa.dupe(u8, name) catch return;
    gpa.free(t.name);
    t.name = kept;
}

/// A site's folder renamed off the main thread (its server may stop and start), then the
/// lists and its open tab follow it on the main thread.
const RenameSite = struct {
    from: []u8,
    to: []u8,
    problem: ?[]const u8 = null,

    fn run(self: *RenameSite) void {
        sites.rename(self.from, self.to) catch |e| {
            self.problem = switch (e) {
                error.NameTaken => translated("A site with this name is on this Mac already."),
                error.InvalidName => translated("Lowercase letters, numbers and dashes only."),
                else => translated("The project could not be renamed."),
            };
        };
        platform.runOnMain(self, finish);
    }

    fn finish(ctx: ?*anyopaque) callconv(.c) void {
        const self: *RenameSite = @ptrCast(@alignCast(ctx));
        defer gpa.destroy(self);
        defer gpa.free(self.from);
        defer gpa.free(self.to);
        sheet_busy = null;
        if (self.problem) |pr| {
            sheet_error = pr;
            return redrawAll();
        }
        for (tabs.items) |*t| {
            const pt = t.project;
            if (!std.mem.eql(u8, pt.folder, self.from)) continue;
            pt.folder = pt.arena.allocator().dupe(u8, self.to) catch pt.folder;
            retitleTab(t, self.to);
        }
        renameRecent(self.from, self.to);
        refreshSites();
        closeSheet();
    }
};

/// An app renamed by the command (`publr apps rename`), off the main thread: in the project's
/// folder, or on the site itself when it is only elsewhere.
const RenameApp = struct {
    arena: std.heap.ArenaAllocator,
    folder: []const u8 = "",
    live: []const u8 = "",
    /// Where the command runs; empty for a site elsewhere.
    dir: []const u8 = "",
    app: []const u8 = "",
    label: []const u8 = "",
    problem: ?[]const u8 = null,

    fn start(app: []const u8, label: []const u8) void {
        const self = gpa.create(RenameApp) catch return;
        self.* = .{
            .arena = .init(gpa),
        };
        self.fill(app, label) catch return self.end();
        platform.spawn(run, .{self}) catch return self.end();
    }

    fn fill(self: *RenameApp, app: []const u8, label: []const u8) !void {
        const a = self.arena.allocator();
        var db: [512]u8 = undefined;
        self.folder = try a.dupe(u8, rename_app_of.folder);
        self.live = try a.dupe(u8, rename_app_of.live);
        if (self.folder.len > 0) self.dir = try a.dupe(u8, siteDir(&db, self.folder));
        self.app = try a.dupe(u8, app);
        self.label = try a.dupe(u8, label);
    }

    fn end(self: *RenameApp) void {
        sheet_busy = null;
        self.arena.deinit();
        gpa.destroy(self);
        redrawAll();
    }

    fn run(self: *RenameApp) void {
        const here = [_][]const u8{ sites.command_path, "--as-admin", "apps", "rename", "--app", self.app, "--label", self.label };
        const there = [_][]const u8{ sites.command_path, "--site", self.live, "apps", "rename", "--app", self.app, "--label", self.label };
        if (std.process.run(self.arena.allocator(), io, .{
            .argv = if (self.dir.len > 0) &here else &there,
            .cwd = if (self.dir.len > 0) .{
                .path = self.dir,
            } else .inherit,
            .environ_map = env_map,
        })) |result| {
            if (result.term != .exited or result.term.exited != 0) {
                std.debug.print("desktop: renaming the app {s}: {s}\n", .{ self.app, result.stderr });
                // A release from before apps could be renamed does not know the command.
                self.problem = if (std.mem.indexOf(u8, result.stderr, "unknown command") != null)
                    translated("The Publr this project runs can\u{2019}t rename apps yet. Update the project first.")
                else
                    translated("The app could not be renamed.");
            }
        } else |_| self.problem = translated("The app could not be renamed.");
        platform.runOnMain(self, finish);
    }

    fn finish(ctx: ?*anyopaque) callconv(.c) void {
        const self: *RenameApp = @ptrCast(@alignCast(ctx));
        defer self.end();
        if (self.problem) |pr| {
            sheet_error = pr;
            return;
        }
        for (tabs.items) |*t| {
            const pt = t.project;
            if (!std.mem.eql(u8, pt.folder, self.folder) or !std.mem.eql(u8, pt.live, self.live)) continue;
            const a = pt.arena.allocator();
            if (self.dir.len == 0) {
                startRemote(.apps, pt.live, "");
                continue;
            }
            const base = if (pt.live.len > 0) pt.live else if (sites.find(pt.folder)) |s| a.dupe(u8, s.address) catch "" else "";
            pt.apps = project.readApps(io, a, self.dir, base);
        }
        closeSheet();
    }
};

/// An app's picture's name: its project's folder and its own.
fn appThumbName(buf: []u8, folder: []const u8, app: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "app-{s}-{s}", .{ folder, app }) catch "";
}

/// When freshenSites last read the sites again, in seconds.
var freshened_at: i64 = 0;

/// Back in Desktop: the sites read again, since an agent or the `publr` command may have
/// started or stopped one meanwhile. At most once in 20 seconds; `checkThumbs` then takes
/// the pictures of those that changed.
fn freshenSites() void {
    if (!thumbs_ready) return;
    const now = Io.Clock.real.now(io).toSeconds();
    if (now - freshened_at < 20) return;
    freshened_at = now;
    refreshSites();
}

/// Each app's picture: the one kept from before at once, a new one taken off screen.
fn takeAppThumbs(folder: []const u8, apps: []const project.App) void {
    var names: [32][]const u8 = undefined;
    var bufs: [32][256]u8 = undefined;
    const n = @min(apps.len, names.len);
    for (apps[0..n], 0..) |app, k| names[k] = appThumbName(&bufs[k], folder, app.name);
    thumbs.loadSaved(names[0..n]);
    for (apps[0..n], 0..) |app, k| if (app.address.len > 0) thumbs.take(names[k], app.address);
}

/// Desktop is the app in front: only then are running sites asked if they changed.
var focused = true;

/// The pictures of what runs on this Mac: each running site's card, and the apps of open
/// projects whose site runs. Stopped sites have none (nothing to ask).
fn runningThumbs(a: std.mem.Allocator) []const ThumbWant {
    var wants: std.ArrayList(ThumbWant) = .empty;
    for (sites.list.items) |s| if (s.running and s.address.len > 0) wants.append(a, .{
        .name = s.name,
        .address = s.address,
    }) catch {};
    for (tabs.items) |t| {
        const pt = t.project;
        const s = sites.find(pt.folder) orelse continue;
        if (!s.running) continue;
        for (pt.apps) |app| if (app.address.len > 0) wants.append(a, .{
            .name = a.dupe(u8, appThumbName(a.alloc(u8, 256) catch continue, pt.folder, app.name)) catch continue,
            .address = app.address,
        }) catch {};
    }
    return wants.items;
}

/// Pictures of running sites taken again where the site changed since.
fn checkThumbs() void {
    if (!thumbs_ready) return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    thumbs.check(runningThumbs(arena.allocator()));
}

/// Every picture of a running site taken again (Refresh).
fn takeRunningThumbs() void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for (runningThumbs(arena.allocator())) |w| thumbs.take(w.name, w.address);
}

/// Every few seconds (`Thumbs.poll`). The command's changes show behind another window too: a
/// terminal beside Desktop is where they are made.
fn pollThumbs() void {
    if (focused) checkThumbs();
    readShared();
}

/// What the `publr` command may have changed meanwhile: the Cloud sign-in (`publr cloud login`,
/// `logout`), the self-hosted sites (`publr login`, `logout`) and, on the Settings page, the settings (`publr config`).
fn readShared() void {
    if (cloud.reread()) {
        cloud.refresh();
        cloudChanged();
    }
    // An open menu names its site by its place in the list: the list waits for it to close.
    if (menu == null and servers.read()) {
        syncTabs();
        takeServerThumbs();
        redrawAll();
    }
    if (view == .settings and open_sheet == null) {
        loadSettings();
        redrawAll();
    }
}

fn projectTabOf(folder: []const u8, live: []const u8) ?usize {
    for (tabs.items, 0..) |t, i| {
        const pt = t.project;
        if (folder.len > 0 and std.mem.eql(u8, pt.folder, folder)) return i;
        if (live.len > 0 and pt.live.len > 0 and std.mem.eql(u8, hostOf(pt.live), hostOf(live))) return i;
    }
    return null;
}

/// A Cloud project's admin, at its own address: `<scheme>://<slug>--admin.<domain>`.
fn adminBaseOf(a: std.mem.Allocator, live: []const u8) ?[]const u8 {
    const host = hostOf(live);
    const dot = std.mem.indexOfScalar(u8, host, '.') orelse return null;
    const scheme = if (std.mem.startsWith(u8, live, "http://")) "http" else "https";
    return std.fmt.allocPrint(a, "{s}://{s}--admin{s}", .{ scheme, host[0..dot], host[dot..] }) catch null;
}

// Every page of a site opens in the person's browser, signed in where Desktop can sign it in.

/// `path` of a project (`/admin`, a review's page) in the browser, signed in: a site on this
/// Mac (`folder`, its name) through the command's one-time link, a project on Cloud (`live`,
/// its address; Cloud's when it has both) through Cloud's sign-on landing on `path`. Signed
/// out of Cloud, the page itself, where the admin's own sign-in asks.
fn openInBrowserAt(folder: []const u8, live: []const u8, page: []const u8) void {
    const path = page;
    if (live.len == 0) {
        if (folder.len > 0) openLocalInBrowser(folder, path);
        return;
    }
    // A self-hosted site (its copy's link included): its own address, the browser's sign-in.
    if (servers.find(live) != null) {
        const a = frame_arena.allocator();
        const base = std.mem.trimEnd(u8, live, "/");
        const url = std.fmt.allocPrintSentinel(a, "{s}{s}", .{ base, path }, 0) catch return;
        return platform.openInBrowser(url);
    }
    if (cloud.token == null) {
        const a = frame_arena.allocator();
        const base = if (std.mem.startsWith(u8, path, "/admin")) adminBaseOf(a, live) orelse return else std.mem.trimEnd(u8, live, "/");
        return platform.openInBrowser(std.fmt.allocPrintSentinel(a, "{s}{s}", .{ base, path }, 0) catch return);
    }
    if (sign_on_return) |old| gpa.free(old);
    sign_on_return = gpa.dupe(u8, path) catch null;
    cloud.signOnTo(syncing.slugOf(live), browserSignedOn);
}

/// A Cloud project's page in the browser, signed in there by the one-time sign-on.
fn browserSignedOn(signed: @import("cloud.zig").SignedOn) void {
    if (signed.problem) |pr| {
        std.debug.print("desktop: signing in to {s} for the browser: {s}\n", .{ signed.slug, pr });
        return;
    }
    platform.openInBrowser(withReturn(signed.url));
}

/// A site on this Mac at `path` in the browser, through the command's one-time link made off
/// the main thread: its server starts first when it is stopped.
fn openLocalInBrowser(name: []const u8, page: []const u8) void {
    const path = if (page.len > 0) page else "/admin";
    const job = gpa.create(BrowserLink) catch return;
    job.* = .{
        .name = gpa.dupe(u8, name) catch return gpa.destroy(job),
        .path = gpa.dupe(u8, path) catch "",
    };
    platform.spawn(BrowserLink.run, .{job}) catch job.free();
}

const BrowserLink = struct {
    name: []const u8,
    path: []const u8,

    fn run(self: *BrowserLink) void {
        sites.openInBrowser(self.name, if (self.path.len > 0) self.path else "/admin");
        platform.runOnMain(self, done);
    }

    /// The site may have started: its card and dashboard say so.
    fn done(ctx: ?*anyopaque) callconv(.c) void {
        const self: *BrowserLink = @ptrCast(@alignCast(ctx));
        self.free();
        refreshSites();
        redrawAll();
    }

    fn free(self: *BrowserLink) void {
        gpa.free(self.name);
        gpa.free(self.path);
        gpa.destroy(self);
    }
};

/// A project's site, its home page, in the browser: the live one on Cloud; on this Mac its
/// own address, or the command's link when its server is stopped (which starts it).
fn viewSite(folder: []const u8, live: []const u8) void {
    var buf: [2048]u8 = undefined;
    if (live.len > 0) return platform.openInBrowser(std.fmt.bufPrintSentinel(&buf, "{s}", .{live}, 0) catch return);
    const s = sites.find(folder) orelse return;
    if (!s.running) return openLocalInBrowser(folder, "/");
    platform.openInBrowser(std.fmt.bufPrintSentinel(&buf, "{s}", .{s.address}, 0) catch return);
}

/// The review of the folder's sent work in the browser: on Cloud signed in; on a self-hosted
/// site at the address it gave, where the browser keeps its own sign-in.
fn openReview(name: []const u8, live: []const u8) void {
    const review = syncing.reviewOf(name) orelse return;
    // Pulled changes to settle wait on the folder's own admin, not the site's.
    if (syncing.stateOf(name) == .settling) return openLocalInBrowser(name, pathOf(review));
    if (servers.find(live) != null) {
        if (std.mem.indexOf(u8, review, "://") == null) return openInBrowserAt("", live, review);
        const a = frame_arena.allocator();
        const url = std.fmt.allocPrintSentinel(a, "{s}", .{review}, 0) catch return;
        return platform.openInBrowser(url);
    }
    openInBrowserAt("", live, pathOf(review));
}

fn spaceOf(live: []const u8) []const u8 {
    if (live.len == 0) return "";
    for (cloud.spaces) |sp| for (sp.projects) |p| {
        if (std.mem.eql(u8, hostOf(p.address), hostOf(live))) return sp.name;
    };
    return "";
}

fn pathOf(url: []const u8) []const u8 {
    const host_at = if (std.mem.indexOf(u8, url, "://")) |i| i + 3 else 0;
    const slash = std.mem.indexOfScalarPos(u8, url, host_at, '/') orelse return "/admin";
    return url[slash..];
}

/// Where the next sign-on lands instead of the admin's home.
var sign_on_return: ?[]u8 = null;

/// `url` (a sign-on address) landing on `sign_on_return`, which it uses up.
fn withReturn(url: [:0]const u8) [:0]const u8 {
    const path = sign_on_return orelse return url;
    defer {
        gpa.free(path);
        sign_on_return = null;
    }
    const at = std.mem.indexOf(u8, url, "&return=") orelse return url;
    const a = frame_arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(a, url[0 .. at + "&return=".len]) catch return url;
    for (path) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.') {
            out.append(a, c) catch return url;
        } else {
            out.print(a, "%{X:0>2}", .{c}) catch return url;
        }
    }
    return out.toOwnedSliceSentinel(a, 0) catch url;
}

fn setView(v: home.View) void {
    view = v;
    scroll = 0;
    refreshSites();
    checkThumbs();
}

/// A folder on Home opened: its dashboard, the Cloud project's when it is linked to one (this
/// Mac keeps the folder in sync).
fn openLocal(name: []const u8) void {
    const s = sites.find(name) orelse return;
    if (serverOf(s)) |i| return openServerTab(i);
    // A stopped site on this Mac starts as its page opens (a linked folder's site is on Cloud).
    if (s.live.len == 0 and !s.running) startInBackground(name);
    openProjectTab(shownName(s), name, s.live, spaceOf(s.live));
}

// Sites on servers: self-hosted sites, added by address (`servers.zig`). A card under Self
// hosted; its admin and its site open in the browser, which keeps its own sign-in there.

/// The thumbnail's name of a site on a server: "server-<host>".
fn serverThumbName(buf: []u8, address: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "server-{s}", .{servers_module.hostOf(address)}) catch "";
}

/// Pictures of the sites on servers: their live home pages.
fn takeServerThumbs() void {
    const a = frame_arena.allocator();
    var names: std.ArrayList([]const u8) = .empty;
    for (servers.list.items) |address| {
        var nb: [256]u8 = undefined;
        names.append(a, a.dupe(u8, serverThumbName(&nb, address)) catch continue) catch {};
    }
    thumbs.loadSaved(names.items);
    for (servers.list.items) |address| {
        var nb: [256]u8 = undefined;
        thumbs.take(serverThumbName(&nb, address), address);
    }
}

fn addServers(a: std.mem.Allocator) void {
    for (0..servers.list.items.len) |i| addServer(a, i);
}

/// A self-hosted site's card: its address; with a copy on this Mac, a review waiting or a
/// failure, as a shared site's card says them.
fn addServer(a: std.mem.Allocator, i: usize) void {
    std.debug.assert(i < servers.list.items.len);
    const address = servers.list.items[i];
    var kb: [256]u8 = undefined;
    var nb: [256]u8 = undefined;
    const thumb = if (thumbs.key(&kb, serverThumbName(&nb, address))) |key| a.dupe(u8, key) catch null else null;
    const host = servers_module.hostOf(address);
    var detail: []const u8 = host;
    var waiting = false;
    if (serverCopy(address)) |s| {
        var db: [512]u8 = undefined;
        syncing.check(s.name, siteDir(&db, s.name), s.live, nowMs(), false);
        const state = syncing.stateOf(s.name) orelse .checking;
        waiting = state == .waiting and syncing.reviewOf(s.name) != null;
        detail = sharedDetail(s, state, a.alloc(u8, 128) catch return);
    }
    items.append(gpa, .{
        .name = host,
        .detail = detail,
        .kind = .server,
        .running = true,
        .changed = waiting,
        .thumb = thumb,
    }) catch return;
    item_refs.append(gpa, .{
        .server = i,
    }) catch {};
}

fn serverMenu() []const home.MenuItem {
    const list = [_]home.MenuItem{
        .{
            .title = translated("Open"),
            .tag = Action.open,
        },
        .{
            .title = translated("Open admin"),
            .tag = Action.open_admin,
        },
        .{
            .title = translated("View site"),
            .tag = Action.view_site,
        },
        .{
            .title = translated("Copy address"),
            .tag = Action.copy_address,
        },
        .{
            .separator = true,
        },
        .{
            .title = translated("Sign out"),
            .tag = Action.sign_out_server,
        },
    };
    @memcpy(menu_items[0..list.len], &list);
    return menu_items[0..list.len];
}

fn actServer(i: usize, tag: u32) void {
    if (i >= servers.list.items.len) return;
    const address = servers.list.items[i];
    var buf: [1024]u8 = undefined;
    switch (tag) {
        Action.open => openServerTab(i),
        Action.open_admin => openServerAdmin(address),
        Action.view_site => platform.openInBrowser(std.fmt.bufPrintSentinel(&buf, "{s}", .{address}, 0) catch return),
        Action.copy_address => platform.setClipboardText(address),
        Action.sign_out_server => servers.remove(address),
        else => {},
    }
    redrawAll();
}

/// A self-hosted site's dashboard, in its tab: its address, its apps (read with this
/// computer's device token), Open admin and View site in the browser.
fn openServerTab(i: usize) void {
    if (i >= servers.list.items.len) return;
    const address = servers.list.items[i];
    // Its copy on this Mac, when there is one, is the tab's folder, as a shared site's is.
    const folder = if (serverCopy(address)) |s| s.name else "";
    openProjectTab(servers_module.hostOf(address), folder, address, "");
    if (projectTabOf(folder, address)) |k| tabs.items[k].project.server = true;
    redrawAll();
}

/// The site's admin in the browser, at its own address: the browser keeps its own sign-in
/// there (the site's login, or whatever stands in front of it).
fn openServerAdmin(address: []const u8) void {
    var buf: [1024]u8 = undefined;
    platform.openInBrowser(std.fmt.bufPrintSentinel(&buf, "{s}/admin", .{std.mem.trimEnd(u8, address, "/")}, 0) catch return);
}

fn openAddServer() void {
    open_sheet = .add_server;
    if (servers.adding == null) {
        server_field.set("");
        servers.clearProblem();
    }
    sheet_hover = .none;
    window.setTextInput(true);
    redrawAll();
}

fn addServerState(fields: *[2]sheet.Field) sheet.State {
    const size = window.size();
    const typed = std.mem.trim(u8, server_field.value(), " ");
    fields[0] = .{
        .label = translated("Address"),
        .field = &server_field,
        .placeholder = "shop.example.com",
        .note = if (servers.problem) |pr| .{
            .text = translated(pr),
            .kind = .bad,
        } else .{
            .text = translated("Your browser opens the site, where you sign in and approve Publr Desktop."),
        },
    };
    return .{
        .title = translated("Add self-hosted site"),
        .description = translated("A Publr you run on your own server. Desktop lists it and opens its pages in your browser; it never changes or updates the site."),
        .fields = fields[0..1],
        .primary = translated("Add site"),
        .primary_enabled = typed.len > 0 and servers.adding == null,
        .busy = if (servers.adding != null) translated("Approve Publr Desktop in your browser\u{2026}") else null,
        .hover = sheet_hover,
        .window_width = @floatCast(size.w),
        .window_height = @floatCast(size.h),
    };
}

fn serversChanged() void {
    redrawAll();
}

/// A site on a server added: the sheet closes, its card shows under Self hosted, and its
/// admin opens in the browser.
fn serverAdded(address: []const u8) void {
    if (open_sheet == .add_server) closeSheet();
    var nb: [256]u8 = undefined;
    thumbs.take(serverThumbName(&nb, address), address);
    // Signed in again from its own tab: its apps can be read now.
    if (remoteTab(address)) |pt| if (pt.signed_out) startRemote(.apps, pt.live, "");
    view = .servers;
    if (servers.no_browser) std.debug.print("desktop: {s} added\n", .{address}) else openServerAdmin(address);
}

/// A site on this Mac in the browser: a linked folder's live site; any other's own.
fn viewInBrowser(name: []const u8) void {
    const s = sites.find(name) orelse return;
    rememberRecent(name);
    viewSite(name, s.live);
}

fn act(name: []const u8, tag: u32) void {
    const s = sites.find(name) orelse return;
    switch (tag) {
        Action.open => openLocal(name),
        Action.open_admin => openInBrowserAt(name, s.live, "/admin"),
        Action.send_changes => syncing.send(name),
        Action.open_review => openReview(name, s.live),
        Action.view_site, Action.view_live_local => viewInBrowser(name),
        Action.finder => showInFinder(name),
        Action.copy_path => copyPath(name),
        Action.deploy => return deploy(name),
        Action.stop => sites.stop(name),
        Action.start => sites.start(name),
        Action.upgrade => return openUpgrade(name),
        Action.rename => return renameLocal(name),
        Action.download_media => syncing.downloadMedia(name),
        Action.trash => sites.remove(name),
        else => {},
    }
    refreshSites();
}

/// A page sent a message: only the thumbnails' do.
fn onMessage(_: ?*anyopaque, web: *platform.WebView, text: []const u8) void {
    _ = thumbs.onMessage(web, text);
}

// Drawing.

/// Everything is drawn again at the next frame.
fn redrawAll() void {
    dirty = true;
}

/// A hover moved: the frame is drawn again (whole frames are cheap on the GPU).
fn markHover(from: Hover, to: Hover) void {
    _ = from;
    _ = to;
    dirty = true;
}

fn draw() void {
    const size = window.size();
    const scale = window.scale();
    const w: u32 = @intFromFloat(@round(size.w * scale));
    const h: u32 = @intFromFloat(@round(size.h * scale));
    if (w == 0 or h == 0) return;
    // Home clears the frame's memory as it lists its cards; a tab's page clears it here.
    if (active != null) _ = frame_arena.reset(.retain_capacity);
    u.begin();
    var titles: [64][]const u8 = undefined;
    if (active == null) home.draw(u, homeState(), theme) catch |e| return std.debug.print("desktop: home: {}\n", .{e});
    if (active) |i| project.draw(u, projectPage(i), theme) catch |e| return std.debug.print("desktop: project: {}\n", .{e});
    bar.draw(u, barState(&titles), theme) catch |e| return std.debug.print("desktop: bar: {}\n", .{e});
    if (active == null and view == .settings) settings.draw(u, settingsState(), theme) catch |e| return std.debug.print("desktop: settings: {}\n", .{e});
    if (open_sheet == .welcome) {
        welcome.draw(u, welcomeState(), theme, window) catch |e| return std.debug.print("desktop: welcome: {}\n", .{e});
    } else if (open_sheet != null) {
        var fields: [2]sheet.Field = undefined;
        sheet.draw(u, sheetState(&fields), theme, sheet_focus, window) catch |e| return std.debug.print("desktop: sheet: {}\n", .{e});
    }
    surface.configure(w, h);
    const frame = surface.acquire() orelse return;
    // True while text or layers are still arriving: the next refreshes finish the frame.
    const again = u.draw(frame.view, w, h, @floatCast(scale), theme.bg) catch |e| return std.debug.print("desktop: draw: {}\n", .{e});
    surface.present(frame);
    dirty = again;
}

// New site.

/// Where New project makes the project.
var new_where: enum {
    local,
    cloud,
} = .local;

/// Cloud is offered when signed in with a space to make projects in.
fn cloudOffered() bool {
    return cloud.status == .signed_in and cloud.spaces.len > 0;
}

/// The space New project makes a Cloud project in: the one the filter shows, else the first.
fn targetSpace() usize {
    return switch (view) {
        .space => |i| if (i < cloud.spaces.len) i else 0,
        else => 0,
    };
}

fn openNewSite() void {
    open_sheet = .new_project;
    // On the Cloud filters it starts on Cloud; anywhere else on this Mac.
    const on_cloud = view == .cloud or view == .space;
    new_where = if (cloudOffered() and on_cloud) .cloud else .local;
    name_field.set("");
    slug_field.set("");
    slug_edited = false;
    sheet_focus = 0;
    freshSuffix();
    sheet_error = null;
    sheet_busy = null;
    window.setTextInput(true);
    redrawAll();
}

/// Six new characters for the end of a Cloud address.
fn freshSuffix() void {
    const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789";
    var random: [6]u8 = undefined;
    io.random(&random);
    for (&new_suffix, random) |*c, b| c.* = alphabet[b % alphabet.len];
}

/// The core's rules for an address made from a name: a marked letter is its plain one (ż is
/// z), an apostrophe joins its word, anything else not a-z or 0-9 is one hyphen, none at the
/// ends.
fn slugify(buf: []u8, name: []const u8) []const u8 {
    var n: usize = 0;
    var dash = false;
    var utf8 = std.unicode.Utf8View.init(name) catch return "";
    var it = utf8.iterator();
    while (it.nextCodepoint()) |cp| {
        const plain: ?u8 = switch (cp) {
            'a'...'z', '0'...'9' => @intCast(cp),
            'A'...'Z' => @intCast(cp + 32),
            'ą', 'Ą', 'á', 'à', 'ä', 'â', 'ã', 'å' => 'a',
            'ć', 'Ć', 'ç', 'č' => 'c',
            'ę', 'Ę', 'é', 'è', 'ë', 'ê', 'ě' => 'e',
            'ł', 'Ł' => 'l',
            'ń', 'Ń', 'ñ', 'ň' => 'n',
            'ó', 'Ó', 'ö', 'ô', 'ò', 'õ', 'ø' => 'o',
            'ś', 'Ś', 'š' => 's',
            'ź', 'Ź', 'ż', 'Ż', 'ž' => 'z',
            'í', 'ì', 'ï', 'î' => 'i',
            'ú', 'ù', 'ü', 'û', 'ů' => 'u',
            'ý', 'ÿ' => 'y',
            'ř' => 'r',
            'ť' => 't',
            'ď' => 'd',
            '\'', '\u{2019}' => continue,
            else => null,
        };
        if (plain) |c| {
            if (dash and n > 0 and n < buf.len) {
                buf[n] = '-';
                n += 1;
            }
            dash = false;
            if (n < buf.len) {
                buf[n] = c;
                n += 1;
            }
        } else dash = true;
    }
    return buf[0..n];
}

/// New project's address: as typed, or made from the name.
fn newSlug(buf: []u8) []const u8 {
    const typed = std.mem.trim(u8, slug_field.value(), " ");
    if (typed.len > 0) return typed;
    return slugify(buf, name_field.value());
}

/// The first time Desktop opens on a Mac with nothing set (no projects, no default account
/// email, not signed in to Cloud), it asks once how the person's projects are owned: their
/// Publr Cloud account, or an email of their own. Never asked again.
fn welcomeIfNew() void {
    const marker = std.fs.path.join(gpa, &.{ support_dir, "welcomed" }) catch return;
    defer gpa.free(marker);
    if (Io.Dir.cwd().access(io, marker, .{})) |_| return else |_| {}
    Io.Dir.cwd().writeFile(io, .{
        .sub_path = marker,
        .data = "",
    }) catch return;
    loadSavedAdmin();
    if (saved_admin.len > 0 or cloud.status == .signed_in or sites.list.items.len > 0) return;
    open_sheet = .welcome;
    sheet_hover = .none;
    redrawAll();
}

/// The AI tools on this Mac and whether Publr is added to them.
var tools: ai_tools.Tools = undefined;
var tool_rows: [ai_tools.all.len]ai_tools.Row = undefined;

var welcome_hover: welcome.Target = .none;
var welcome_step: welcome.Step = .start;
var welcome_choice: ?welcome.Choice = null;
/// The welcome's last step: the project is being made (its words), or why it was not.
var building: ?[]const u8 = null;
var build_problem: ?[]const u8 = null;
/// The kinds of app the step offers, Publr's presets then no app, loaded once; each preset's
/// name beside it, empty for no app.
var kind_list: [welcome.kinds_max]welcome.Kind = undefined;
var kind_names: [welcome.kinds_max][]const u8 = undefined;
var kind_count: usize = 0;
var kind_pick: usize = 0;
var kinds_loading: bool = false;
var kinds_problem: ?[]const u8 = null;

/// Where accounts are explained, for the welcome and the email sheet.
const accounts_docs = "https://publr.app/docs/account";
const ai_docs = "https://publr.app/docs/build-with-ai";

fn welcomeState() welcome.State {
    const size = window.size();
    return .{
        .window_width = @floatCast(size.w),
        .window_height = @floatCast(size.h),
        .step = welcome_step,
        .choice = welcome_choice,
        .email = &admin_field,
        .project_name = &project_field,
        .problem = adminProblem(admin_field.value()),
        .tools = tools.rows(&tool_rows),
        .terminals = terminal_found,
        .terminal = chosenTerminal(),
        .terminal_recommended = terminal_recommended,
        .signing_in = cloud.status == .signing_in,
        .cloud_problem = if (cloud.status == .signed_out) cloud.problem else null,
        .kinds = kind_list[0..kind_count],
        .kind = kind_pick,
        .kinds_problem = kinds_problem,
        .building = building,
        .build_problem = build_problem,
        .hover = welcome_hover,
    };
}

fn welcomeEvent(win: *platform.Window, event: platform.Event) void {
    const typing = welcome_step == .email or (welcome_step == .build and building == null);
    const field = if (welcome_step == .build) &project_field else &admin_field;
    switch (event) {
        .mouse_move => |m| {
            const h = welcome.hit(welcomeState(), u, m.x, m.y);
            if (h != welcome_hover) {
                welcome_hover = h;
                win.setCursor(switch (h) {
                    .none => .arrow,
                    .field => .text,
                    else => .pointer,
                });
                redrawAll();
            }
        },
        .mouse_down => |m| switch (welcome.hit(welcomeState(), u, m.x, m.y)) {
            .cloud => primaryAction(),
            .local => showWelcomeStep(.without_cloud),
            .back => showWelcomeStep(if (welcome_step == .email) .without_cloud else .start),
            .by_hand => chooseWelcome(.by_hand),
            .one_account => chooseWelcome(.one_account),
            .confirm => nextWelcome(),
            .link => if (welcome_step == .build) {
                if (building == null) closeSheet();
            } else platform.openInBrowser(if (welcome_step == .tools) ai_docs else accounts_docs),
            .tool_claude, .tool_codex, .tool_cursor, .tool_vscode, .tool_gemini, .tool_antigravity, .tool_other => |h| {
                tools.connect(welcome.toolOf(h).?);
                redrawAll();
            },
            .terminal_0, .terminal_1, .terminal_2, .terminal_3, .terminal_4 => |h| {
                const i = welcome.terminalOf(h).?;
                if (i < terminal_found.len) chooseTerminal(terminal_found[i]);
            },
            .kind_0, .kind_1, .kind_2, .kind_3, .kind_4, .kind_5 => |h| {
                kind_pick = welcome.kindOf(h).?;
                build_problem = null;
                redrawAll();
            },
            .field, .none => {},
        },
        .text_command => |c| switch (c) {
            .enter => if (welcome_step == .start) primaryAction() else nextWelcome(),
            .escape => switch (welcome_step) {
                .start => closeSheet(),
                .without_cloud => showWelcomeStep(.start),
                .email => showWelcomeStep(.without_cloud),
                .tools => closeSheet(),
                .build => if (building == null) closeSheet(),
            },
            else => if (typing and field.handle(event)) redrawAll(),
        },
        .text => if (typing and field.handle(event)) redrawAll(),
        else => {},
    }
}

fn showWelcomeStep(step: welcome.Step) void {
    if (step == .start) welcome_choice = null;
    if (step == .tools) {
        tools.check();
        tools.markOffered();
    }
    welcome_step = step;
    welcome_hover = .none;
    if (step == .build) loadKinds();
    // The email and the project's name take typing.
    window.setTextInput(step == .email or step == .build);
    redrawAll();
}

fn chooseWelcome(choice: welcome.Choice) void {
    welcome_choice = choice;
    redrawAll();
}

/// The step's main button. Without Cloud: by hand keeps nothing, so each project asks for its
/// own account; one account asks its email next. The email: saved as the default account email.
fn nextWelcome() void {
    if (!welcome.ready(welcomeState())) return;
    switch (welcome_step) {
        .start => primaryAction(),
        .without_cloud => if (welcome_choice == .one_account) showWelcomeStep(.email) else showWelcomeStep(.tools),
        .email => if (sites.setDefaultAdmin(admin_field.value())) showWelcomeStep(.tools),
        // What the person is making comes next, with a tool connected or not.
        .tools => showWelcomeStep(.build),
        .build => startBuild(),
    }
}

/// Create project: a project named as the person said (else after the kind), made where new projects go (on Cloud when
/// signed in, else in the default folder on this Mac) and started; then its admin opens in
/// the browser on Build with the kind in its box (no app: on the admin).
fn startBuild() void {
    if (!welcome.ready(welcomeState())) return;
    const kind = kind_list[kind_pick];
    const preset = kind_names[kind_pick];
    var pb: [256]u8 = undefined;
    const path = if (kind.none or preset.len == 0)
        "/admin/build"
    else
        std.fmt.bufPrint(&pb, "/admin/build?kind={s}", .{preset}) catch "/admin/build";
    build_problem = null;
    welcome_hover = .none;
    if (cloudOffered()) {
        freshSuffix();
        if (build_path.len > 0) gpa.free(build_path);
        build_path = gpa.dupe(u8, path) catch "";
        building = translated("Making the project\u{2026}");
        redrawAll();
        cloud.createProject(cloud.spaces[targetSpace()].slug, projectLabel(kind), "", &new_suffix, cloudBuildMade);
        return;
    }
    var buf: [64]u8 = undefined;
    const name = buildName(projectLabel(kind), &buf) orelse {
        build_problem = translated("Couldn\u{2019}t find a free name for the project.");
        return redrawAll();
    };
    loadSavedAdmin();
    const job = gpa.create(BuildJob) catch return;
    job.* = .{
        .name = gpa.dupe(u8, name) catch return gpa.destroy(job),
        .admin = gpa.dupe(u8, defaultAccount()) catch return gpa.destroy(job),
        .path = gpa.dupe(u8, path) catch return gpa.destroy(job),
    };
    building = translated("Making the project\u{2026}");
    redrawAll();
    platform.spawn(BuildJob.run, .{job}) catch {
        building = null;
        build_problem = translated("The project could not be made.");
        redrawAll();
    };
}

/// Where the Cloud project made by Create project opens, signed in: `/admin/build?kind=…`.
var build_path: []u8 = "";

fn cloudBuildMade(made: @import("cloud.zig").Made) void {
    building = null;
    if (made.problem) |pr| {
        if (problem_text.len > 0) gpa.free(problem_text);
        problem_text = gpa.dupe(u8, pr) catch "";
        build_problem = problem_text;
        return redrawAll();
    }
    closeSheet();
    cloud.refresh();
    if (sign_on_return) |old| gpa.free(old);
    sign_on_return = gpa.dupe(u8, if (build_path.len > 0) build_path else "/admin") catch null;
    cloud.signOnTo(syncing.slugOf(made.address), browserSignedOn);
}

/// A free site name from the kind's label ("Online store": `online-store`), then -2 to -9
/// when taken; "my-project" when it has nothing to use.
/// The new project's name as the person typed it, else the kind's (or "My project").
fn projectLabel(kind: welcome.Kind) []const u8 {
    const typed = std.mem.trim(u8, project_field.value(), " ");
    if (typed.len > 0) return typed;
    return if (kind.none) translated("My project") else kind.label;
}

fn buildName(label: []const u8, buf: []u8) ?[]const u8 {
    var words: [41]u8 = undefined;
    const base = slugify(&words, label);
    const stem = if (base.len == 0 or base.len > 30 or !std.ascii.isLower(base[0])) "my-project" else base;
    if (nameProblem(stem) == null) return std.fmt.bufPrint(buf, "{s}", .{stem}) catch null;
    var n: u8 = 2;
    while (n <= 9) : (n += 1) {
        const name = std.fmt.bufPrint(buf, "{s}-{d}", .{ stem, n }) catch return null;
        if (nameProblem(name) == null) return name;
    }
    return null;
}

/// A project on this Mac, made with no app (Build starts the kind's), started, and its admin
/// opened in the browser at `path`, signed in: all off the main thread.
const BuildJob = struct {
    name: []const u8,
    admin: []const u8,
    path: []const u8,
    made: bool = false,

    fn run(self: *BuildJob) void {
        self.made = sites.make(self.name, self.admin, .no_app, &.{}, "") != null;
        if (self.made) sites.openInBrowser(self.name, self.path);
        platform.runOnMain(self, done);
    }

    fn done(ctx: ?*anyopaque) callconv(.c) void {
        const self: *BuildJob = @ptrCast(@alignCast(ctx));
        defer {
            gpa.free(self.name);
            gpa.free(self.admin);
            gpa.free(self.path);
            gpa.destroy(self);
        }
        building = null;
        if (!self.made) {
            build_problem = translated("The project could not be made. Try again, or take the dashboard.");
            return redrawAll();
        }
        refreshSites();
        closeSheet();
        view = .local;
        if (sites.find(self.name)) |s| thumbs.take(s.name, s.address);
        redrawAll();
    }
};

/// The kinds of app the welcome offers, read once from Publr off the main thread; no app
/// always last.
fn loadKinds() void {
    if (kind_count > 0 or kinds_loading) return;
    kinds_loading = true;
    kinds_problem = null;
    const job = gpa.create(KindsJob) catch return;
    job.* = .{};
    platform.spawn(KindsJob.run, .{job}) catch {
        gpa.destroy(job);
        kinds_loading = false;
    };
}

const KindsJob = struct {
    found: ?[]sites_module.Preset = null,

    fn run(self: *KindsJob) void {
        self.found = sites.presets();
        platform.runOnMain(self, done);
    }

    fn done(ctx: ?*anyopaque) callconv(.c) void {
        const self: *KindsJob = @ptrCast(@alignCast(ctx));
        defer gpa.destroy(self);
        kinds_loading = false;
        const found = self.found orelse {
            kinds_problem = translated("This Publr has no kinds of app to offer. Update Publr, or take the dashboard.");
            return redrawAll();
        };
        defer gpa.free(found);
        var count: usize = 0;
        for (found) |preset| {
            if (count == welcome.kinds_max - 1) break;
            kind_list[count] = .{
                .label = preset.label,
                .description = preset.description,
            };
            kind_names[count] = preset.name;
            count += 1;
        }
        kind_list[count] = .{
            .label = translated("No app"),
            .description = translated("The admin and its data alone, for a backend or an internal tool"),
            .none = true,
        };
        kind_names[count] = "";
        kind_count = count + 1;
        kind_pick = 0;
        redrawAll();
    }
};

/// Settings' admin for new sites, in a sheet of its own.
fn openAdminSheet() void {
    open_sheet = .admin;
    loadSavedAdmin();
    admin_field.set(saved_admin);
    sheet_error = null;
    sheet_busy = null;
    window.setTextInput(true);
    redrawAll();
}

fn adminState(fields: *[2]sheet.Field) sheet.State {
    const size = window.size();
    const problem = adminProblem(admin_field.value());
    fields[0] = .{
        .label = translated("Email"),
        .field = &admin_field,
        .placeholder = "you@example.com",
        .note = if (sheet_error) |e| .{
            .text = e,
            .kind = .bad,
        } else if (problem) |pr| .{
            .text = pr,
            .kind = .bad,
        } else null,
    };
    return .{
        .title = translated("Default account email"),
        .description = translated("Every project you make gets this account, so it opens with you signed in. Without one, each project asks you to make an account the first time you open its admin."),
        .description_height = 58,
        .link = translated("How accounts work"),
        .fields = fields[0..1],
        .primary = translated("Save"),
        .primary_enabled = problem == null,
        .hover = sheet_hover,
        .window_width = @floatCast(size.w),
        .window_height = @floatCast(size.h),
    };
}

fn saveAdmin() void {
    if (adminProblem(admin_field.value()) != null) return;
    if (!sites.setDefaultAdmin(admin_field.value())) {
        sheet_error = translated("The setting could not be saved.");
        return redrawAll();
    }
    closeSheet();
    loadSettings();
    redrawAll();
}

fn closeSheet() void {
    open_sheet = null;
    sheet_hover = .none;
    welcome_hover = .none;
    window.setTextInput(false);
    redrawAll();
}

/// Why `name` cannot be a site's name (the command's rule, `valid_name`: a folder name and a
/// hostname label), or null. The reasons say which part of the rule it breaks.
fn nameProblem(name: []const u8) ?[]const u8 {
    if (name.len == 0) return "";
    if (name.len > 40) return translated("At most 40 characters.");
    if (!std.ascii.isLower(name[0])) return translated("Start with a lowercase letter.");
    for (name) |ch| if (!std.ascii.isLower(ch) and !std.ascii.isDigit(ch) and ch != '-') return translated("Lowercase letters, numbers and dashes only.");
    if (name[name.len - 1] == '-' or std.mem.indexOf(u8, name, "--") != null) return translated("No dash at the end, and no two in a row.");
    if (!core.sites.valid_name(name)) return translated("Lowercase letters, numbers and dashes only.");
    if (sites.find(name) != null) return translated("A site with this name is on this Mac already.");
    return null;
}

fn adminProblem(email: []const u8) ?[]const u8 {
    if (email.len == 0) return null;
    const at = std.mem.indexOfScalar(u8, email, '@') orelse return translated("Not an email address.");
    if (at == 0 or at == email.len - 1 or std.mem.indexOfAny(u8, email, " \t") != null) return translated("Not an email address.");
    return null;
}

fn sheetState(fields: *[2]sheet.Field) sheet.State {
    if (open_sheet == .admin) return adminState(fields);
    if (open_sheet == .language) return languageState();
    if (open_sheet == .rename) return renameState(fields);
    if (open_sheet == .deploy) return deployState(fields);
    if (open_sheet == .upgrade) return upgradeState();
    if (open_sheet == .notice) return noticeState();
    if (open_sheet == .add_server) return addServerState(fields);
    var state = if (new_where == .cloud and cloudOffered()) projectState(fields) else localState(fields);
    if (cloudOffered()) state.choice = .{
        .label = translated("Where"),
        .options = whereOptions(),
        .selected = @backingInt(new_where),
    };
    return state;
}

/// Where a new project goes, as the sheet offers it (kept here: the sheet holds the slice).
var where_options: [2][]const u8 = undefined;

fn whereOptions() []const []const u8 {
    where_options = .{
        translated("On this Mac"),
        translated("On Cloud"),
    };
    return &where_options;
}

/// New project on this Mac: as the dashboard's, its address the folder's name.
fn localState(fields: *[2]sheet.Field) sheet.State {
    const size = window.size();
    var buf: [64]u8 = undefined;
    const slug = newSlug(&buf);
    const named = std.mem.trim(u8, name_field.value(), " ").len > 0;
    const problem = if (slug.len == 0) null else nameProblem(slug);
    fields[0] = .{
        .label = translated("Project name"),
        .field = &name_field,
        .note = if (sheet_error) |e| .{
            .text = e,
            .kind = .bad,
        } else null,
    };
    fields[1] = .{
        .label = translated("Address"),
        .field = &slug_field,
        .placeholder = translated("my-project"),
        .note = if (problem) |pr| (if (pr.len > 0) sheet.Note{
            .text = pr,
            .kind = .bad,
        } else null) else .{
            .text = translated("Also the folder\u{2019}s name. Made from the name when left empty."),
        },
    };
    return .{
        .title = translated("New project"),
        .description = translated("Give it a name. You can add apps once it\u{2019}s made."),
        .fields = fields[0..2],
        .primary = translated("Create project"),
        .primary_enabled = named and slug.len > 0 and problem == null,
        .busy = sheet_busy,
        .hover = sheet_hover,
        .window_width = @floatCast(size.w),
        .window_height = @floatCast(size.h),
    };
}

fn sheetEvent(win: *platform.Window, event: platform.Event) void {
    if (open_sheet == .welcome) return welcomeEvent(win, event);
    var fields: [2]sheet.Field = undefined;
    switch (event) {
        .mouse_move => |m| {
            const h = sheet.hit(sheetState(&fields), u, m.x, m.y);
            if (!std.meta.eql(h, sheet_hover)) {
                sheet_hover = h;
                win.setCursor(switch (h) {
                    .primary, .cancel, .option, .link => .pointer,
                    .field => .text,
                    .none => .arrow,
                });
                redrawAll();
            }
        },
        .mouse_down => |m| switch (sheet.hit(sheetState(&fields), u, m.x, m.y)) {
            .primary => primaryAction(),
            .cancel => closeSheet(),
            .link => if (open_sheet == .upgrade) upgradeAnyway() else platform.openInBrowser(accounts_docs),
            .field => |i| if (open_sheet == .new_project) {
                sheet_focus = i;
                redrawAll();
            },
            .option => |i| {
                if (open_sheet == .language) {
                    language_pick = i;
                } else {
                    new_where = if (i == 1) .cloud else .local;
                }
                sheet_error = null;
                redrawAll();
            },
            else => {},
        },
        .text_command => |c| switch (c) {
            .enter => primaryAction(),
            .escape => if (sheet_busy == null) closeSheet(),
            .tab, .backtab => if (open_sheet == .new_project) {
                sheet_focus = 1 - sheet_focus;
                redrawAll();
            },
            else => if (sheetTypes() and sheetField().handle(event)) fieldChanged(),
        },
        .text => if (sheetTypes() and sheetField().handle(event)) fieldChanged(),
        else => {},
    }
}

fn sheetField() *ui.TextField {
    if (open_sheet == .deploy) return &address_field;
    if (open_sheet == .add_server) return &server_field;
    if (open_sheet == .admin) return &admin_field;
    if (open_sheet == .new_project and sheet_focus == 1) return &slug_field;
    if (open_sheet == .rename) return &rename_field;
    return &name_field;
}

/// The sheet takes typing (the welcome sheet has no field).
fn sheetTypes() bool {
    return open_sheet != .welcome and open_sheet != .language and open_sheet != .notice and sheet_busy == null and !(open_sheet == .add_server and servers.adding != null);
}

fn fieldChanged() void {
    sheet_error = null;
    // The address follows the name until it is typed in.
    if (open_sheet == .new_project) {
        if (sheet_focus == 1) {
            slug_edited = true;
        } else if (!slug_edited) {
            var buf: [64]u8 = undefined;
            slug_field.set(slugify(&buf, name_field.value()));
        }
    }
    redrawAll();
}

fn primaryAction() void {
    switch (open_sheet orelse return) {
        .new_project => if (new_where == .cloud and cloudOffered()) createProject() else createSite(),
        .admin => saveAdmin(),
        .language => saveLanguage(),
        .rename => saveRename(),
        // The welcome stays until the browser answers: signed in closes it, a no is said on it.
        .welcome => if (cloud.status == .signed_out) {
            cloud.signIn();
            welcome_hover = .none;
            redrawAll();
        },
        .deploy => startDeploy(),
        .upgrade => startUpgrade(),
        .notice => closeSheet(),
        .add_server => servers.add(server_field.value()),
    }
}

fn nowMs() i64 {
    return @intCast(@divTrunc(std.Io.Timestamp.now(io, .awake).nanoseconds, std.time.ns_per_ms));
}

// Deploy to Cloud.

/// Deploy, from a local site's menu: signed out, the browser's sign-in first, then the
/// sheet; a new account without a space finishes setting up in the browser first.
// Update, and Make Cloud compatible: one sheet whichever way it is reached (a card's menu,
// the project's callout or more menu, Deploy for a site Cloud's Publr cannot open), and one
// action, the command's `publr upgrade` (`.agents/specs/updates.md`, "Sites on a computer").

/// The site the upgrade sheet is for, and what its plan says, in words (both owned).
var upgrade_site: []u8 = "";
var upgrade_said: []u8 = "";
/// The plan is known; pressing the button agrees to what it keeps aside.
var upgrade_planned = false;
var upgrade_left_out = false;
/// The release the plan moves it to (owned).
var upgrade_to: []u8 = "";
/// The release's check of a copy found what would stop working: the work to do first, for an
/// agent (owned). The button copies it; `upgrade_passable` offers to update all the same.
var upgrade_prompt: []u8 = "";
var upgrade_passable = false;
var upgrade_copied = false;
/// Every site measured against Cloud again: when, and whether it runs now.
var standings_checked_ms: i64 = 0;
var standings_running = false;
const standings_every_ms: i64 = 60 * 60 * 1000;

fn openUpgrade(name: []const u8) void {
    if (open_sheet == .upgrade and sheet_busy != null) return;
    if (upgrade_site.len > 0) gpa.free(upgrade_site);
    upgrade_site = gpa.dupe(u8, name) catch return;
    if (upgrade_said.len > 0) gpa.free(upgrade_said);
    upgrade_said = "";
    upgrade_planned = false;
    upgrade_left_out = false;
    forgetStops();
    open_sheet = .upgrade;
    sheet_error = null;
    sheet_error_listing = false;
    sheet_busy = translated("Checking what changes\u{2026}");
    redrawAll();
    startUpgradeJob(.plan, false);
}

/// The sheet's button: the update, or, when something would stop working, its prompt copied.
fn startUpgrade() void {
    if (!upgrade_planned or sheet_busy != null) return;
    if (upgrade_prompt.len > 0) {
        platform.setClipboardText(upgrade_prompt);
        upgrade_copied = true;
        return redrawAll();
    }
    runUpgrade();
}

/// The sheet's link: the update with what the check found would stop working.
fn upgradeAnyway() void {
    if (!upgrade_planned or !upgrade_passable or sheet_busy != null) return;
    runUpgrade();
}

fn runUpgrade() void {
    sheet_error = null;
    sheet_busy = translated("Updating\u{2026}");
    redrawAll();
    startUpgradeJob(.run, upgrade_left_out);
}

fn forgetStops() void {
    if (upgrade_to.len > 0) gpa.free(upgrade_to);
    upgrade_to = "";
    if (upgrade_prompt.len > 0) gpa.free(upgrade_prompt);
    upgrade_prompt = "";
    upgrade_passable = false;
    upgrade_copied = false;
}

fn startUpgradeJob(mode: UpgradeJob.Mode, accept: bool) void {
    const job = gpa.create(UpgradeJob) catch return;
    job.* = .{
        .name = gpa.dupe(u8, upgrade_site) catch return gpa.destroy(job),
        .mode = mode,
        .accept = accept,
        .anyway = upgrade_passable,
    };
    platform.spawn(UpgradeJob.run, .{job}) catch {
        gpa.free(job.name);
        gpa.destroy(job);
        sheet_busy = null;
    };
}

const core_compat = @import("publr_cli").compat;
const core_check = @import("publr_cli").site_check;

const UpgradeJob = struct {
    name: []u8,
    mode: Mode,
    accept: bool,
    /// What would stop working was shown, and the person updates all the same.
    anyway: bool = false,
    /// The plan in words, owned; handed to the sheet.
    said: []u8 = "",
    /// The release, and the work to do first when something would stop working; both owned and
    /// handed to the sheet.
    to: []u8 = "",
    prompt: []u8 = "",
    passable: bool = false,
    left_out: bool = false,
    problem: ?[]const u8 = null,

    const Mode = enum { plan, run };

    fn run(self: *UpgradeJob) void {
        switch (self.mode) {
            .plan => self.plan(),
            .run => sites.upgrade(self.name, .{
                .accept_left_out = self.accept,
                .anyway = self.anyway,
            }) catch |e| {
                self.problem = upgradeProblem(e);
            },
        }
        platform.runOnMain(self, done);
    }

    fn plan(self: *UpgradeJob) void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const found = sites.planUpgrade(a, self.name) catch |e| {
            self.problem = upgradeProblem(e);
            return;
        };
        var text: std.ArrayList(u8) = .empty;
        if (found.repair) text.appendSlice(a, translated("Its database is brought back to the shape that release expects.")) catch {};
        if (found.left_out.len > 0) {
            text.appendSlice(a, if (text.items.len > 0) " " else "") catch {};
            text.appendSlice(a, translated("Kept aside in the backup, because that release has no place for them:")) catch {};
            for (found.left_out, 0..) |line, k| {
                text.appendSlice(a, if (k == 0) " " else ", ") catch {};
                text.appendSlice(a, leftOutWords(a, line)) catch {};
            }
            text.append(a, '.') catch {};
        }
        self.to = gpa.dupe(u8, found.to) catch "";
        if (sites.checkUpgrade(a, self.name, found) catch |e| {
            self.problem = upgradeProblem(e);
            return;
        }) |report| if (!report.ok) {
            self.prompt = gpa.dupe(u8, report.prompt) catch "";
            self.passable = report.passable();
            stopsWords(a, &text, report) catch {};
        };
        self.said = gpa.dupe(u8, text.items) catch "";
        self.left_out = found.left_out.len > 0;
    }

    /// What would stop working, as the sheet says it: the first few, each template once.
    fn stopsWords(a: std.mem.Allocator, text: *std.ArrayList(u8), report: core_check.Report) !void {
        if (text.items.len > 0) try text.append(a, ' ');
        try text.appendSlice(a, translated("Tried on a copy, these would stop working:"));
        var shown: u32 = 0;
        for (report.problems, 0..) |problem, k| {
            const repeated = for (report.problems[0..k]) |one| {
                if (problem.file.len > 0 and std.mem.eql(u8, one.file, problem.file)) break true;
            } else false;
            if (repeated or shown == stops_shown_max) continue;
            try text.appendSlice(a, if (shown == 0) " " else ", ");
            try text.appendSlice(a, if (problem.file.len > 0) problem.file else problem.where);
            shown += 1;
        }
        try text.appendSlice(a, ". ");
        try text.appendSlice(a, translated("Your project is unchanged. Give the prompt to the agent that builds it, then update again."));
    }

    const stops_shown_max: u32 = 4;

    fn dropped(self: *UpgradeJob) void {
        for ([_][]u8{ self.said, self.to, self.prompt }) |text| {
            if (text.len > 0) gpa.free(text);
        }
    }

    fn done(ctx: ?*anyopaque) callconv(.c) void {
        const self: *UpgradeJob = @ptrCast(@alignCast(ctx));
        defer gpa.destroy(self);
        defer gpa.free(self.name);
        const current = open_sheet == .upgrade and std.mem.eql(u8, self.name, upgrade_site);
        if (!current) {
            self.dropped();
            if (self.mode == .run) checkStandings(true);
            return;
        }
        sheet_busy = null;
        if (self.problem) |p| {
            self.dropped();
            sheet_error = p;
            return redrawAll();
        }
        switch (self.mode) {
            .plan => {
                if (upgrade_said.len > 0) gpa.free(upgrade_said);
                upgrade_said = self.said;
                upgrade_left_out = self.left_out;
                forgetStops();
                upgrade_to = self.to;
                upgrade_prompt = self.prompt;
                upgrade_passable = self.passable and self.prompt.len > 0;
                upgrade_planned = true;
            },
            .run => {
                closeSheet();
                refreshSites();
                if (sites.find(self.name)) |s| if (s.running) thumbs.take(s.name, s.address);
                checkStandings(true);
            },
        }
        redrawAll();
    }
};

/// `leave-out ledger_transfers 3 rows` as people read it: "3 rows of ledger_transfers".
fn leftOutWords(a: std.mem.Allocator, line: []const u8) []const u8 {
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    _ = words.next();
    const what = words.next() orelse return line;
    const count = words.next() orelse return line;
    const unit = words.next() orelse return line;
    return std.fmt.allocPrint(a, "{s} {s} of {s}", .{ count, unit, what }) catch line;
}

fn upgradeProblem(e: anyerror) []const u8 {
    return switch (e) {
        error.ChosenForAll => translated("Every project runs the Publr chosen in Settings. Choose none there, then try again."),
        error.RepairUnavailable => translated("The Publr Cloud runs can\u{2019}t repair this project yet. A later Publr release will."),
        error.RepairRefused => translated("Its database can\u{2019}t be repaired. Nothing was changed."),
        error.WouldBreak => translated("Some plugins or pages would stop working on the new Publr, so the project stays on its release. Update it by hand to see which."),
        error.CheckFailed => translated("The new Publr couldn\u{2019}t check a copy of this project. Nothing was changed."),
        error.NotStarted => translated("It didn\u{2019}t start on the new Publr, so it was put back as it was."),
        else => translated("The update didn\u{2019}t work. The project is as it was."),
    };
}

fn upgradeState() sheet.State {
    const size = window.size();
    const a = frame_arena.allocator();
    const standing = if (sites.find(upgrade_site)) |s| s.standing else null;
    const local_only = standing != null and standing.?.state == .local_only;
    const to = if (upgrade_to.len > 0) upgrade_to else if (standing) |st| st.cloud else "";
    const title = if (local_only) filled(a, translated("Convert {site} to a regular build"), .{
        .site = upgrade_site,
    }) catch "" else filled(a, translated("Update {site} to Publr {version}"), .{
        .site = upgrade_site,
        .version = to,
    }) catch "";
    const what = if (local_only) filled(a, translated("{reason}. Desktop backs it up, moves it to Publr {version}, the release Cloud runs, and starts it again."), .{
        .reason = if (standing) |st| reasonWords(a, st) else "",
        .version = to,
    }) catch "" else filled(a, translated("It runs {runs}. Desktop backs it up, moves it to Publr {version} and starts it again."), .{
        .runs = if (standing) |st| runsWords(a, st) else "",
        .version = to,
    }) catch "";
    const description = sheet_error orelse (if (upgrade_said.len > 0) std.fmt.allocPrint(a, "{s} {s}", .{ what, upgrade_said }) catch what else what);
    const lines: f32 = @floatFromInt(description.len / 58 + 1);
    return .{
        .title = title,
        .description = description,
        .description_height = @max(40, lines * 20),
        .fields = &.{},
        .link = if (upgrade_passable and sheet_busy == null) translated("Update anyway") else "",
        .primary = if (upgrade_prompt.len > 0)
            (if (upgrade_copied) translated("Copied") else translated("Copy prompt"))
        else if (local_only)
            translated("Convert")
        else
            translated("Update"),
        .primary_enabled = upgrade_planned and sheet_error == null,
        .busy = sheet_busy,
        .hover = sheet_hover,
        .window_width = @floatCast(size.w),
        .window_height = @floatCast(size.h),
    };
}

/// What a site runs, as a sentence takes it: "Publr 0.7.5", or "a development build".
fn runsWords(a: std.mem.Allocator, st: @import("sites.zig").Standing) []const u8 {
    if (std.mem.eql(u8, st.runs, core_compat.development)) return translated("a development build");
    return std.fmt.allocPrint(a, "Publr {s}", .{st.runs}) catch st.runs;
}

/// Why a site is local only, in Desktop's words.
fn reasonWords(a: std.mem.Allocator, st: @import("sites.zig").Standing) []const u8 {
    if (std.mem.eql(u8, st.runs, core_compat.development)) return translated("Made with a development build of Publr, so it cannot go to Cloud yet");
    return filled(a, translated("Runs Publr {runs}, newer than the {version} Cloud runs"), .{
        .runs = st.runs,
        .version = st.cloud,
    }) catch st.reason;
}

/// Every site measured against Cloud's release again, off the main thread (Cloud asked, a
/// development build's database checked): at start, after an update, and hourly when Home
/// shows. `now` asks even when the last answer is recent.
fn checkStandings(now: bool) void {
    if (standings_running) return;
    if (!now and nowMs() - standings_checked_ms < standings_every_ms) return;
    standings_running = true;
    standings_checked_ms = nowMs();
    platform.spawn(standingsRun, .{}) catch {
        standings_running = false;
    };
}

fn standingsRun() void {
    sites.checkStandings();
    platform.runOnMain(null, standingsDone);
}

fn standingsDone(_: ?*anyopaque) callconv(.c) void {
    standings_running = false;
    refreshSites();
    updateBehind();
    redrawAll();
}

/// Whether projects on this Mac update to the Publr Cloud runs by themselves: yes unless
/// turned off, here or with `publr config auto-update off`. Read with the settings.
fn projectsUpdate() bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    // Unreadable: nothing is updated on a guess.
    const config = core.Config.load(io, arena.allocator(), env_map) catch return false;
    return config.auto_update orelse true;
}

fn setProjectsUpdate(on: bool) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var config = core.Config.load(io, arena.allocator(), env_map) catch |e| return settingsUnsaved(e);
    config.auto_update = on;
    config.save() catch |e| return settingsUnsaved(e);
}

fn settingsUnsaved(e: anyerror) void {
    std.debug.print("desktop: settings: {t}\n", .{e});
    settings_problem = translated("The setting could not be saved.");
}

/// The choice as Desktop kept it before the command shared it (`auto-update` in its own
/// folder): an `off` is carried over once, so nobody's projects update against it.
fn adoptUpdatesChoice() void {
    var pb: [1024]u8 = undefined;
    const path = statePath(&pb, "auto-update");
    var buf: [8]u8 = undefined;
    const said = Io.Dir.cwd().readFile(io, path, &buf) catch return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var config = core.Config.load(io, arena.allocator(), env_map) catch return;
    if (config.auto_update == null and std.mem.eql(u8, std.mem.trim(u8, said, " \n"), "off")) {
        config.auto_update = false;
        config.save() catch return;
    }
    Io.Dir.cwd().deleteFile(io, path) catch {};
}

/// Projects on this Mac behind the Publr Cloud runs, moved to it one at a time off the main
/// thread (`publr upgrade`: backed up, put back if it does not start). A dev build is the
/// person's to convert; a shared site's copy follows Cloud by itself. A failure stays on
/// the card until an update succeeds; a release that cannot check the project is no failure,
/// the project waits for the next one.
var auto_updating = false;
/// By project, the release that could not check it: not asked again for the same one.
var update_waits: std.StringHashMapUnmanaged([]u8) = .empty;

fn updateBehind() void {
    if (auto_updating or !projectsUpdate()) return;
    var names: std.ArrayList([]u8) = .empty;
    for (sites.list.items) |s| {
        const st = s.standing orelse continue;
        if (s.live.len > 0 or st.state != .update_available) continue;
        if (std.mem.eql(u8, st.runs, core_compat.development)) continue;
        if (update_failed.get(s.name) != null) continue;
        if (update_waits.get(s.name)) |release| if (std.mem.eql(u8, release, st.cloud)) continue;
        names.append(gpa, gpa.dupe(u8, s.name) catch continue) catch {};
    }
    if (names.items.len == 0) return names.deinit(gpa);
    const job = gpa.create(AutoUpdate) catch return names.deinit(gpa);
    job.* = .{
        .names = names,
    };
    auto_updating = true;
    platform.spawn(AutoUpdate.run, .{job}) catch {
        auto_updating = false;
    };
}

const AutoUpdate = struct {
    names: std.ArrayList([]u8),
    /// How each went, beside its name.
    results: std.ArrayList(anyerror!void) = .empty,

    fn run(self: *AutoUpdate) void {
        for (self.names.items) |name| {
            self.results.append(gpa, sites.autoUpdate(name)) catch {};
        }
        platform.runOnMain(self, done);
    }

    fn done(ctx: ?*anyopaque) callconv(.c) void {
        const self: *AutoUpdate = @ptrCast(@alignCast(ctx));
        defer gpa.destroy(self);
        for (self.names.items, 0..) |name, k| {
            const result = if (k < self.results.items.len) self.results.items[k] else {};
            if (result) gpa.free(name) else |e| switch (e) {
                error.NotChecked => waits(name),
                else => update_failed.put(gpa, name, upgradeProblem(e)) catch gpa.free(name),
            }
        }
        self.names.deinit(gpa);
        self.results.deinit(gpa);
        auto_updating = false;
        refreshSites();
        redrawAll();
    }

    /// `name` (owned) left until Cloud runs another release.
    fn waits(name: []u8) void {
        const standing = if (sites.find(name)) |s| s.standing else null;
        const release = gpa.dupe(u8, if (standing) |st| st.cloud else "") catch return gpa.free(name);
        const entry = update_waits.getOrPut(gpa, name) catch {
            gpa.free(release);
            return gpa.free(name);
        };
        if (entry.found_existing) {
            gpa.free(entry.value_ptr.*);
            gpa.free(name);
        }
        entry.value_ptr.* = release;
    }
};

fn deploy(name: []const u8) void {
    // A site Cloud's Publr cannot open is made Cloud compatible first.
    if (sites.find(name)) |s| if (s.standing) |st| if (st.state == .local_only) return openUpgrade(name);
    if (cloud.status != .signed_in) {
        if (deploy_after_sign_in) |old| gpa.free(old);
        deploy_after_sign_in = gpa.dupe(u8, name) catch return;
        if (cloud.status == .signed_out) cloud.signIn();
        return redrawAll();
    }
    // No spaces: an account without one makes its first on Cloud's welcome page. When the
    // listing failed instead, the sheet says why and Cloud is asked again; the sheet works
    // once it answers.
    const listing_failed = cloud.problem;
    if (cloud.spaces.len == 0 and listing_failed == null) {
        var buf: [512]u8 = undefined;
        platform.openInBrowser(std.fmt.bufPrintSentinel(&buf, "{s}/welcome", .{cloud.base}, 0) catch return);
        return;
    }
    if (cloud.spaces.len == 0) cloud.refresh();
    // Owned: the list's names go when it is read again (after a deploy, say).
    const chosen = gpa.dupe(u8, sites.find(name).?.name) catch return;
    if (deploy_site.len > 0) gpa.free(deploy_site);
    deploy_site = chosen;
    open_sheet = .deploy;
    address_field.set(name);
    freshSuffix();
    sheet_error = if (cloud.spaces.len == 0) listing_failed else null;
    sheet_error_listing = sheet_error != null;
    sheet_busy = null;
    window.setTextInput(true);
    redrawAll();
    if (auto_deploy) startDeploy();
}

/// Asks Cloud about the address once the person stopped typing for a moment.
/// Deploy, as New project on Cloud: the address typed (or made from the site's name), then
/// six random characters, so it is never taken.
fn deployState(fields: *[2]sheet.Field) sheet.State {
    const size = window.size();
    var db: [128]u8 = undefined;
    const domain = cloud.projectDomain(&db);
    const suffix = std.fmt.allocPrint(frame_arena.allocator(), "-{s}.{s}", .{ &new_suffix, domain }) catch "";
    const space_name = if (cloud.spaces.len > 0) cloud.spaces[0].name else "";
    const in_space = filled(frame_arena.allocator(), translated("In {space}."), .{
        .space = space_name,
    }) catch "";
    const valid = deployAddressValid(address_field.value());
    fields[0] = .{
        .label = translated("Address"),
        .field = &address_field,
        .placeholder = translated("my-project"),
        .suffix = suffix,
        .note = if (sheet_error) |e| .{
            .text = e,
            .kind = .bad,
        } else if (!valid) .{
            .text = translated("Lowercase letters, numbers and dashes only."),
            .kind = .bad,
        } else .{
            .text = translated("The six characters at the end keep every address unique. Made from the name when left empty."),
        },
    };
    const title = filled(frame_arena.allocator(), translated("Share \u{201c}{name}\u{201d} on Publr Cloud"), .{
        .name = deploy_site,
    }) catch translated("Share on Publr Cloud");
    const desc = filled(frame_arena.allocator(), translated("The site goes live at the address below. This Mac keeps it as its working copy. {space}"), .{
        .space = in_space,
    }) catch "";
    return .{
        .title = title,
        .description = desc,
        .fields = fields[0..1],
        .primary = translated("Share"),
        .primary_enabled = valid,
        .busy = sheet_busy,
        .hover = sheet_hover,
        .window_width = @floatCast(size.w),
        .window_height = @floatCast(size.h),
    };
}

/// Empty (made from the name), or lowercase letters, digits and single dashes inside.
fn deployAddressValid(typed: []const u8) bool {
    if (typed.len == 0) return true;
    if (typed.len > 56 or typed[0] == '-' or typed[typed.len - 1] == '-') return false;
    if (std.mem.indexOf(u8, typed, "--") != null) return false;
    for (typed) |c| switch (c) {
        'a'...'z', '0'...'9', '-' => {},
        else => return false,
    };
    return true;
}

/// The address the last Share on Cloud went to, by its site: Try again sends the site there,
/// into the project that deploy left arriving.
var last_share: ?struct {
    site: []u8,
    slug: []u8,
} = null;

fn startDeploy() void {
    if (sheet_busy != null or !deployAddressValid(address_field.value())) return;
    shareAs(null);
}

/// Share on Cloud for `deploy_site`, at `exact` when given (Try again), else at the address
/// typed with its six characters.
fn shareAs(exact: ?[]const u8) void {
    if (deploy_job != null) {
        sheet_error = translated("Another site is going up now. Try again once it is live.");
        return redrawAll();
    }
    const token = cloud.token orelse return;
    if (cloud.spaces.len == 0) return;
    const job = gpa.create(deploying.Job) catch return;
    job.* = .{
        .gpa = gpa,
        .io = io,
        .env = env_map,
        .publr = "",
        .site_dir = "",
        .base = cloud.base,
        .token = "",
        .space = "",
        .name = "",
        .slug = "",
        .arena = .init(gpa),
        .told = moveTold,
        .done = deployFinished,
    };
    const a = job.arena.allocator();
    // `publr deploy` in the site's folder: the command Desktop carries.
    job.publr = sites.command_path;
    job.site_dir = a.dupe(u8, sites.folderOf(deploy_site)) catch return;
    if (job.site_dir.len == 0) return;
    job.token = a.dupe(u8, token) catch return;
    job.space = a.dupe(u8, cloud.spaces[0].slug) catch return;
    job.name = a.dupe(u8, deploy_site) catch return;
    var made: [64]u8 = undefined;
    const typed = address_field.value();
    const base_slug = if (typed.len > 0) typed else slugify(&made, deploy_site);
    job.slug = if (exact) |given|
        a.dupe(u8, given) catch return
    else
        std.fmt.allocPrint(a, "{s}-{s}", .{ base_slug, &new_suffix }) catch return;
    if (last_share) |old| {
        gpa.free(old.site);
        gpa.free(old.slug);
    }
    last_share = .{
        .site = gpa.dupe(u8, deploy_site) catch return,
        .slug = gpa.dupe(u8, job.slug) catch return,
    };
    job.start() catch return;
    deploy_job = job;
    // The address is chosen: the steps show on the site's dashboard.
    closeSheet();
    openLocal(job.name);
    moveTold(job.name, .{
        .direction = .up,
        .phase = .packing,
    });
}

/// Try again for a Share that stopped: the same address, into the project it left arriving;
/// the sheet again when this run never chose one.
fn retryShare(site: []const u8) void {
    const last = last_share orelse return deploy(site);
    if (!std.mem.eql(u8, last.site, site)) return deploy(site);
    const chosen = gpa.dupe(u8, site) catch return;
    if (deploy_site.len > 0) gpa.free(deploy_site);
    deploy_site = chosen;
    shareAs(last.slug);
}

/// A move's step from the command: its project's dashboard draws it. A deploy names its
/// project by its folder's name, a clone by its address.
fn moveTold(key: []const u8, state: moving.State) void {
    if (auto_deploy and state.direction == .up) std.debug.print("desktop: deploy {t}\n", .{state.phase});
    const i = if (state.direction == .up) projectTabOf(key, "") else projectTabOf("", key);
    tabs.items[i orelse return].project.move = state;
    redrawAll();
}

/// A move ended: its dashboard says Done, or why it stopped (`problem`, kept in the tab's
/// memory).
fn moveEnded(key: []const u8, direction: moving.Direction, problem: ?[]const u8) void {
    const i = if (direction == .up) projectTabOf(key, "") else projectTabOf("", key);
    const pt = tabs.items[i orelse return redrawAll()].project;
    pt.move = .{
        .direction = direction,
        .phase = if (problem == null) .ready else .failed,
        .problem = if (problem) |pr| pt.arena.allocator().dupe(u8, pr) catch "" else "",
    };
    redrawAll();
}

fn deployFinished(job: *deploying.Job) void {
    defer {
        job.arena.deinit();
        gpa.destroy(job);
        deploy_job = null;
    }
    if (auto_deploy) std.debug.print("desktop: deploy finished: {s}{s}\n", .{ job.problem orelse "live at ", if (job.problem == null) job.address else "" });
    // Linked now: the card and the dashboard become the Cloud project's.
    refreshSites();
    cloud.refresh();
    if (job.problem == null) if (sites.find(job.name)) |s| thumbs.take(s.name, s.address);
    moveEnded(job.name, .up, job.problem);
}

fn createSite() void {
    var buf: [64]u8 = undefined;
    const slug = newSlug(&buf);
    if (sheet_busy != null or slug.len == 0 or nameProblem(slug) != null) return;
    // The default account email from Settings; none leaves the admin to the site's setup page.
    loadSavedAdmin();
    const job = gpa.create(NewSite) catch return;
    job.* = .{
        .name = gpa.dupe(u8, slug) catch return,
        .admin = gpa.dupe(u8, defaultAccount()) catch return,
    };
    sheet_busy = translated("Making the site…");
    redrawAll();
    platform.spawn(NewSite.run, .{job}) catch return;
}

// New project.

/// A project's name as the dashboard takes it: 1 to 60 characters.
fn projectNameProblem(name: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, name, " ");
    if (trimmed.len == 0) return "";
    if (trimmed.len > 60) return translated("At most 60 characters.");
    return null;
}

/// New project on Cloud: the dashboard's, a name and an address with six characters after.
fn projectState(fields: *[2]sheet.Field) sheet.State {
    const size = window.size();
    const a = frame_arena.allocator();
    const problem = projectNameProblem(name_field.value());
    var db: [256]u8 = undefined;
    fields[0] = .{
        .label = translated("Project name"),
        .field = &name_field,
        .note = if (sheet_error) |e| .{
            .text = e,
            .kind = .bad,
        } else if (problem) |pr| (if (pr.len > 0) sheet.Note{
            .text = pr,
            .kind = .bad,
        } else null) else null,
    };
    fields[1] = .{
        .label = translated("Address"),
        .field = &slug_field,
        .placeholder = translated("my-project"),
        .suffix = std.fmt.allocPrint(a, "-{s}.{s}", .{ &new_suffix, cloud.projectDomain(&db) }) catch "",
        .note = .{
            .text = translated("The six characters at the end keep every address unique. Made from the name when left empty."),
        },
    };
    return .{
        .title = translated("New project"),
        .description = translated("Give it a name. You can add apps once it\u{2019}s made."),
        .fields = fields[0..2],
        .primary = translated("Create project"),
        .primary_enabled = problem == null,
        .busy = sheet_busy,
        .hover = sheet_hover,
        .window_width = @floatCast(size.w),
        .window_height = @floatCast(size.h),
    };
}

fn createProject() void {
    if (sheet_busy != null or projectNameProblem(name_field.value()) != null) return;
    if (!cloudOffered()) return;
    const i = targetSpace();
    sheet_busy = translated("Making the project…");
    redrawAll();
    cloud.createProject(cloud.spaces[i].slug, std.mem.trim(u8, name_field.value(), " "), std.mem.trim(u8, slug_field.value(), " "), &new_suffix, projectMade);
}

fn projectMade(made: @import("cloud.zig").Made) void {
    sheet_busy = null;
    if (made.problem) |pr| {
        // The message outlives this call: Cloud's words are in the job's memory.
        if (problem_text.len > 0) gpa.free(problem_text);
        problem_text = gpa.dupe(u8, pr) catch "";
        sheet_error = problem_text;
        return redrawAll();
    }
    closeSheet();
    cloud.refresh();
    openProjectTab(made.name, "", made.address, "");
    openInBrowserAt("", made.address, "/admin");
}

/// `p new` makes the site with the starter page and starts it: off the main thread.
const NewSite = struct {
    name: []const u8,
    admin: []const u8,
    ok: bool = false,

    fn run(self: *NewSite) void {
        self.ok = sites.make(self.name, self.admin, .starter, &.{}, "") != null;
        platform.runOnMain(self, done);
    }

    fn done(ctx: ?*anyopaque) callconv(.c) void {
        const self: *NewSite = @ptrCast(@alignCast(ctx));
        defer {
            gpa.free(self.name);
            gpa.free(self.admin);
            gpa.destroy(self);
        }
        sheet_busy = null;
        if (!self.ok) {
            sheet_error = translated("The site could not be made. See Console for p's message.");
            return redrawAll();
        }
        closeSheet();
        refreshSites();
        view = .local;
        openLocal(self.name);
        openInBrowserAt(self.name, "", "/admin");
        if (sites.find(self.name)) |s| thumbs.take(s.name, s.address);
    }
};

// Tabs.

fn showHome() void {
    active = null;
    refreshSites();
    checkStandings(false);
    window.setBarHeight(window.size().h + 10_000); // the whole window
    window.focusApp();
    redrawAll();
}

/// The tab `i`, its dashboard drawn over the whole window as Home is.
fn showTab(i: usize) void {
    if (i >= tabs.items.len) return;
    menu = null;
    active = i;
    redrawAll();
}

/// The project tab `i` as its dashboard draws it.
fn projectPage(i: usize) project.State {
    const t = tabs.items[i];
    const pt = t.project;
    const size = window.size();
    const local = if (pt.folder.len > 0) sites.find(pt.folder) else null;
    const kind: home.Kind = if (pt.server) .server else if (local != null and pt.live.len > 0) .both else if (local != null) .local else .cloud;
    // A shared site's copy, or a self-hosted site's: kept as the site is, its work sent for
    // review.
    const copy = local != null and pt.live.len > 0;
    var state: syncing.State = .checking;
    if (copy) {
        var db: [512]u8 = undefined;
        syncing.check(pt.folder, siteDir(&db, pt.folder), pt.live, nowMs(), false);
        state = syncing.stateOf(pt.folder) orelse .checking;
    }
    const a = frame_arena.allocator();
    var none: [0]?[]const u8 = .{};
    const app_thumbs: []?[]const u8 = a.alloc(?[]const u8, pt.apps.len) catch &none;
    for (pt.apps, app_thumbs) |app, *thumb| {
        var kb: [256]u8 = undefined;
        var nb: [256]u8 = undefined;
        const key = thumbs.key(&kb, appThumbName(&nb, pt.folder, app.name));
        thumb.* = if (key) |k| a.dupe(u8, k) catch null else null;
    }
    const waiting = copy and state == .waiting and syncing.reviewOf(pt.folder) != null;
    // A site on this Mac says where it stands against the Publr Cloud runs.
    const standing = if (kind == .local) local.?.standing else null;
    const version_callout: project.Callout = if (standing) |st| switch (st.state) {
        .local_only => .local_only,
        // A site on this Mac updates by itself: nothing to ask.
        .update_available => .none,
        .up_to_date => .none,
    } else .none;
    // A stopped site on this Mac starts as its page opens; the callout offers Keep stopped.
    const coming_up = kind == .local and !local.?.running and isStarting(pt.folder);
    return .{
        .top = bar.height,
        .width = @floatCast(size.w),
        .height = @floatCast(size.h),
        .name = t.name,
        .kind = kind,
        .status = switch (kind) {
            .both => syncing.labelOf(pt.folder, state, a.alloc(u8, 128) catch &.{}, false),
            .local => if (local.?.running) translated("Running on this Mac") else if (coming_up) translated("Starting\u{2026}") else translated("Stopped"),
            .cloud => translated("Live on Cloud"),
            .server => if (copy)
                syncing.labelOf(pt.folder, state, a.alloc(u8, 128) catch &.{}, true)
            else
                translated("Self hosted"),
        },
        .running = if (kind == .local) local.?.running else state != .failed,
        .changed = copy and (state == .unsent or state == .waiting),
        .callout = if (coming_up) .starting else if (!copy) version_callout else switch (state) {
            // Agents' work goes up as a review; nobody sends a shared site's copy by hand.
            .unsent => .none,
            .waiting => if (waiting) .waiting else .none,
            .failed => .failed,
            else => .none,
        },
        .failed_why = whyText(a, syncing.whyOf(pt.folder)),
        .callout_title = if (standing) |st| switch (st.state) {
            .local_only => reasonWords(a, st),
            else => filled(a, translated("Publr {version} is out; this project runs {runs}"), .{
                .version = st.cloud,
                .runs = runsWords(a, st),
            }) catch "",
        } else "",
        .local_only = standing != null and standing.?.state == .local_only,
        .address = if (pt.live.len > 0) pt.live else if (local) |s| s.address else "",
        .folder = if (local) |s| shortFolder(a, s.folder) else "",
        .pin = if (local) |s| s.pin else "",
        .own_build = if (local) |s| shortBuild(a, s.own_build) else "",
        .shared_build = if (local) |s| shortBuild(a, s.shared_build) else "",
        .advanced = pt.advanced,
        .move = pt.move,
        .apps_loading = pt.apps_loading,
        .signed_out = pt.signed_out,
        .apps_unread = pt.apps_unread,
        .app_thumbs = app_thumbs,
        .space = if (pt.space.len > 0) pt.space else spaceOf(pt.live),
        .apps = pt.apps,
        .menu_open = pt.menu_open,
        .copied = pt.copied,
        .tests = if (kind == .local) testsOf(pt) else null,
        .scroll = pt.scroll,
        .hover = switch (hover) {
            .project => |h| h,
            else => .none,
        },
    };
}

fn clickProject(i: usize, target: project.Target) void {
    const pt = tabs.items[i].project;
    const was_open = pt.menu_open;
    pt.menu_open = false;
    pt.copied = false;
    // Done said, its buttons pressed: the callout's place is the callout's again.
    const done = if (pt.move) |m| m.phase == .ready else false;
    switch (target) {
        .none, .outside => {},
        .more => pt.menu_open = !was_open,
        .clone => startClone(pt),
        .work => workOn(pt),
        .finder => showInFinder(pt.folder),
        .copy_path => {
            copyPath(pt.folder);
            pt.copied = true;
        },
        .advanced => pt.advanced = !pt.advanced,
        .choose_build => choosePublr(pt.folder, false),
        .use_pin => choosePublr(pt.folder, true),
        .tests_run => startTests(pt, .run),
        .tests_watch => startTests(pt, .watch),
        .tests_report => startTests(pt, .report),
        .admin, .apps_admin => {
            if (done) pt.move = null;
            if (target == .apps_admin and pt.signed_out) servers.add(pt.live) else if (pt.server) openServerAdmin(pt.live) else openInBrowserAt(pt.folder, pt.live, "/admin");
        },
        .site, .address => {
            if (done) pt.move = null;
            viewSite(pt.folder, pt.live);
        },
        .app => |k| if (k < pt.apps.len and pt.apps[k].address.len > 0) {
            var buf: [2048]u8 = undefined;
            platform.openInBrowser(std.fmt.bufPrintSentinel(&buf, "{s}", .{pt.apps[k].address}, 0) catch return);
        },
        .rename_app => |k| if (k < pt.apps.len) renameApp(pt, pt.apps[k]),
        .retry => if (pt.move) |m| {
            pt.move = null;
            if (m.direction == .up) retryShare(pt.folder) else startClone(pt);
        },
        .callout => if (isStarting(pt.folder)) keepStopped(pt.folder) else if (pt.live.len == 0) openUpgrade(pt.folder) else if (syncing.reviewOf(pt.folder) != null) openReview(pt.folder, pt.live) else syncing.send(pt.folder),
        .rare => |r| switch (r) {
            .rename => if (pt.folder.len > 0) renameLocal(pt.folder) else if (cloudProjectOf(pt.live)) |p| openRename(.{
                .cloud = p.slug,
            }, p.name),
            .clone => startClone(pt),
            .finder => showInFinder(pt.folder),
            .copy_path => copyPath(pt.folder),
            .deploy => deploy(pt.folder),
            .make_compatible => openUpgrade(pt.folder),
            .dashboard => {
                var buf: [512]u8 = undefined;
                platform.openInBrowser(std.fmt.bufPrintSentinel(&buf, "{s}/projects/{s}", .{ cloud.base, syncing.slugOf(pt.live) }, 0) catch return);
            },
            .remove => {
                const folder = gpa.dupe(u8, pt.folder) catch return;
                defer gpa.free(folder);
                closeTab(i);
                act(folder, Action.trash);
            },
            .copy_address => platform.setClipboardText(pt.live),
            .sign_out => {
                const address = gpa.dupe(u8, pt.live) catch return;
                defer gpa.free(address);
                closeTab(i);
                servers.remove(address);
            },
        },
    }
    redrawAll();
}

fn closeTab(i: usize) void {
    const t = tabs.orderedRemove(i);
    gpa.free(t.name);
    forgetTests(t.project);
    t.project.arena.deinit();
    gpa.destroy(t.project);
    // `active` still counts the removed tab: put it right before showing anything.
    const was = active;
    active = null;
    if (tabs.items.len == 0) return showHome();
    if (was) |a| {
        if (a == i) return showTab(@min(i, tabs.items.len - 1));
        active = if (a > i) a - 1 else a;
    }
    redrawAll();
}

/// A site's tests as its tab shows them: asked of the command the first time.
fn testsOf(pt: *ProjectTab) project.Tests {
    if (!pt.tests_asked and pt.folder.len > 0) {
        pt.tests_asked = true;
        startTests(pt, .last);
    }
    if (!pt.tests_known) return .{
        .said = translated("Reading the last run\u{2026}"),
    };
    if (!pt.tests_have) return .{
        .said = translated("No tests yet: files ending in .spec.ts in the site\u{2019}s tests folder show up here."),
    };
    if (!pt.tests_runnable) return .{
        .said = translated("The Publr this project runs can\u{2019}t run tests yet. Update the project first."),
    };
    return .{
        .said = pt.tests_said,
        // A run going on: what failed last time is not said over it.
        .failed = if (pt.tests_busy.len > 0) "" else pt.tests_failed,
        .busy = pt.tests_busy,
        // The tests run against a copy of the site made for the run: running or not.
        .ready = true,
    };
}

fn forgetTests(pt: *ProjectTab) void {
    if (pt.tests_said.len > 0) gpa.free(pt.tests_said);
    if (pt.tests_failed.len > 0) gpa.free(pt.tests_failed);
    pt.tests_said = "";
    pt.tests_failed = "";
}

fn startTests(pt: *ProjectTab, mode: TestsJob.Mode) void {
    if (pt.tests_busy.len > 0 or pt.folder.len == 0) return;
    var db: [512]u8 = undefined;
    const dir = siteDir(&db, pt.folder);
    if (dir.len == 0) return;
    const job = gpa.create(TestsJob) catch return;
    job.* = .{
        .arena = .init(gpa),
        .mode = mode,
    };
    const a = job.arena.allocator();
    job.folder = a.dupe(u8, pt.folder) catch return job.end();
    job.dir = a.dupe(u8, dir) catch return job.end();
    pt.tests_busy = switch (mode) {
        .last => "",
        .run => translated("Running the tests\u{2026}"),
        .watch => translated("Running the tests in a window to watch\u{2026}"),
        .report => translated("Running the tests, every step written down\u{2026}"),
    };
    platform.spawn(TestsJob.run, .{job}) catch {
        pt.tests_busy = "";
        job.end();
    };
}

/// One `publr test` in the site's folder, then what its last run found (`--last --json`):
/// Desktop keeps nothing of its own.
const TestsJob = struct {
    arena: std.heap.ArenaAllocator,
    folder: []const u8 = "",
    dir: []const u8 = "",
    mode: Mode,
    have: bool = false,
    runnable: bool = false,
    said: []const u8 = "",
    failed: []const u8 = "",

    const Mode = enum { last, run, watch, report };

    const Last = struct {
        at: i64 = 0,
        tests: []const struct {
            title: []const u8,
            status: []const u8,
        } = &.{},
    };

    fn end(self: *TestsJob) void {
        self.arena.deinit();
        gpa.destroy(self);
    }

    fn run(self: *TestsJob) void {
        const a = self.arena.allocator();
        self.have = hasTests(a, self.dir);
        if (self.have) {
            const how: []const u8 = switch (self.mode) {
                .last => "",
                .run => "--json",
                .watch => "--headed",
                .report => "--report",
            };
            if (how.len > 0) _ = self.command(&.{ sites.command_path, "test", how });
            self.read(self.command(&.{ sites.command_path, "test", "--last", "--json" }));
        }
        platform.runOnMain(self, finish);
    }

    /// What the command printed; null when it did not run or failed.
    fn command(self: *TestsJob, argv: []const []const u8) ?[]const u8 {
        const result = std.process.run(self.arena.allocator(), io, .{
            .argv = argv,
            .cwd = .{
                .path = self.dir,
            },
            .environ_map = env_map,
            .stdout_limit = .limited(16 << 20),
            .stderr_limit = .limited(1 << 20),
        }) catch return null;
        if (result.term != .exited) return null;
        // A failed test is an answer too: 1 says so; 2 is wrong use, or no `test` at all.
        if (result.term.exited > 1) {
            std.debug.print("desktop: publr test in {s}: {s}\n", .{ self.dir, result.stderr });
            return null;
        }
        return result.stdout;
    }

    fn read(self: *TestsJob, said: ?[]const u8) void {
        const a = self.arena.allocator();
        const text = said orelse return;
        self.runnable = true;
        // JSON at the edge: what `publr test --last --json` prints.
        const last = std.json.parseFromSliceLeaky(?Last, a, text, .{
            .ignore_unknown_fields = true,
        }) catch {
            self.runnable = false;
            return;
        } orelse {
            self.said = translated("Not run yet.");
            return;
        };
        var passed: usize = 0;
        var failed: usize = 0;
        for (last.tests) |one| {
            if (std.mem.eql(u8, one.status, "passed")) passed += 1;
            if (!std.mem.eql(u8, one.status, "failed")) continue;
            if (failed == 0) self.failed = filled(a, translated("Failed: {title}"), .{
                .title = one.title,
            }) catch "";
            failed += 1;
        }
        const now_ms = std.Io.Timestamp.now(io, .real).toMilliseconds();
        const minutes: u64 = @intCast(@max(0, @divFloor(now_ms - last.at, 60_000)));
        const when = if (minutes < 1)
            translated("just now")
        else if (minutes < 60)
            filled(a, translated_count("{count} minute ago", "{count} minutes ago", minutes), .{
                .count = minutes,
            }) catch ""
        else if (minutes < 24 * 60)
            filled(a, translated_count("{count} hour ago", "{count} hours ago", minutes / 60), .{
                .count = minutes / 60,
            }) catch ""
        else
            filled(a, translated_count("{count} day ago", "{count} days ago", minutes / (24 * 60)), .{
                .count = minutes / (24 * 60),
            }) catch "";
        self.said = filled(a, translated("{passed} passed, {failed} failed in the last run, {when}"), .{
            .passed = passed,
            .failed = failed,
            .when = when,
        }) catch "";
    }

    fn finish(ctx: ?*anyopaque) callconv(.c) void {
        const self: *TestsJob = @ptrCast(@alignCast(ctx));
        defer self.end();
        defer redrawAll();
        for (tabs.items) |t| {
            const pt = t.project;
            if (!std.mem.eql(u8, pt.folder, self.folder)) continue;
            forgetTests(pt);
            pt.tests_known = true;
            pt.tests_busy = "";
            pt.tests_have = self.have;
            pt.tests_runnable = self.runnable;
            pt.tests_said = gpa.dupe(u8, self.said) catch "";
            pt.tests_failed = gpa.dupe(u8, self.failed) catch "";
        }
    }
};

/// Whether the site has a test file in its `tests` folder, as `publr test` looks for them.
fn hasTests(a: std.mem.Allocator, dir: []const u8) bool {
    const path = std.fs.path.join(a, &.{ dir, "tests" }) catch return false;
    var folder = std.Io.Dir.cwd().openDir(io, path, .{
        .iterate = true,
    }) catch return false;
    defer folder.close(io);
    var walker = folder.walk(a) catch return false;
    defer walker.deinit();
    while (walker.next(io) catch return false) |entry| {
        if (entry.kind != .file) continue;
        for ([_][]const u8{ ".test.ts", ".test.js", ".spec.ts", ".spec.js" }) |end| {
            if (std.mem.endsWith(u8, entry.path, end)) return true;
        }
    }
    return false;
}

/// Sites on this Mac being started now (by Start all, or as their page opened), by name,
/// each with whether the person asked to keep it stopped. Main thread only.
var starting: std.StringHashMapUnmanaged(bool) = .empty;

/// Being started, and not to be stopped again once up.
fn isStarting(name: []const u8) bool {
    return if (starting.get(name)) |kept| !kept else false;
}

/// `name`'s server started off the main thread; its card and page say so until it answers.
fn startInBackground(name: []const u8) void {
    // Asked again while it starts: it stays up after all.
    if (starting.getPtr(name)) |kept| {
        kept.* = false;
        return;
    }
    const owned = gpa.dupe(u8, name) catch return;
    starting.put(gpa, owned, false) catch return gpa.free(owned);
    const job = gpa.create(BackgroundStart) catch {
        _ = starting.remove(owned);
        return gpa.free(owned);
    };
    job.* = .{
        .name = owned,
    };
    platform.spawn(BackgroundStart.run, .{job}) catch {
        _ = starting.remove(owned);
        gpa.free(owned);
        gpa.destroy(job);
    };
}

const BackgroundStart = struct {
    /// The key in `starting`, freed as it is taken out.
    name: []const u8,
    /// Keep stopped was asked while it started: it is stopped again.
    stop: bool = false,

    fn run(self: *BackgroundStart) void {
        if (self.stop) sites.stop(self.name) else sites.start(self.name);
        platform.runOnMain(self, finished);
    }

    fn finished(ctx: ?*anyopaque) callconv(.c) void {
        const self: *BackgroundStart = @ptrCast(@alignCast(ctx));
        if (!self.stop) {
            if (starting.get(self.name) orelse false) {
                // Up, but the person asked to keep it stopped: stopped again, off this thread.
                self.stop = true;
                platform.spawn(run, .{self}) catch {};
                return;
            }
            // Its apps' pictures, now that it answers.
            for (tabs.items) |t| if (std.mem.eql(u8, t.project.folder, self.name)) takeAppThumbs(t.project.folder, t.project.apps);
        }
        _ = starting.remove(self.name);
        gpa.free(self.name);
        gpa.destroy(self);
        refreshSites();
        redrawAll();
    }
};

/// Keep stopped: the site starting now is stopped again as soon as it is up.
fn keepStopped(name: []const u8) void {
    if (starting.getPtr(name)) |kept| kept.* = true;
    redrawAll();
}

/// Whether the page lists site `s` among those Start all starts: every folder on this Mac
/// the page shows. On a Cloud page, that is the Cloud projects' copies here.
fn startAllCovers(s: @import("sites.zig").Site) bool {
    return switch (view) {
        .all => true,
        .local => s.live.len == 0,
        .cloud => s.live.len > 0,
        .space => |i| if (linkedProject(s)) |at| at.space == i else false,
        .dev => isDevBuild(s),
        .folder => |i| s.live.len == 0 and i < folderList().len and std.mem.eql(u8, siteWhere(s), folder_paths[i]),
        .recents, .servers, .settings => false,
    };
}

fn startAllState() home.StartAll {
    var waiting = false;
    for (sites.list.items) |s| if (startAllCovers(s) and !s.running) {
        if (!starting.contains(s.name)) return .ready;
        waiting = true;
    };
    return if (waiting) .starting else .hidden;
}

/// Every stopped site the page lists, started at once.
fn startAll() void {
    for (sites.list.items) |s| if (startAllCovers(s) and !s.running) startInBackground(s.name);
    redrawAll();
}

/// The sites Desktop started, stopped as it quits, and the terminal bridge's shells ended.
fn stopStartedHere() void {
    sites.stopStarted();
    terminal_bridge.stop();
}

// A project elsewhere: its apps listed, or the project cloned here, off the main thread.
// Without a device token for it, a Cloud project is signed in first (Cloud's sign-on token
// redeemed by `publr login --sign-on`), as sync does.

const RemoteKind = enum { apps, clone };

const RemoteJob = struct {
    kind: RemoteKind,
    live: []const u8,
    /// Cloud's one-time sign-on token, when the job signs in first; empty when it need not.
    sign_on: []const u8,
    /// A self-hosted site: its sign-in is the command's alone, never Cloud's.
    server: bool,
    arena: std.heap.ArenaAllocator,
    /// Null when they could not be read.
    apps: ?[]const project.App = null,
    /// No device token for the project, and none asked for yet.
    needs_sign_in: bool = false,
    /// The site no longer takes the token kept here.
    ended: bool = false,
    ok: bool = false,
    /// What a failed clone said last.
    line: []const u8 = "",

    fn run(self: *RemoteJob) void {
        const a = self.arena.allocator();
        if (self.sign_on.len > 0) {
            _ = std.process.run(a, io, .{
                .argv = &.{ sites.command_path, "login", self.live, "--sign-on", self.sign_on },
            }) catch {};
        }
        const token = remote.tokenFor(io, a, env_map, self.live);
        if (token == null and self.sign_on.len == 0 and cloud.token != null and !self.server) {
            self.needs_sign_in = true;
            return platform.runOnMain(self, finished);
        }
        switch (self.kind) {
            .apps => if (token) |t| {
                self.apps = remote.apps(io, a, env_map, self.live, t, &self.ended);
            },
            .clone => self.clone(a),
        }
        platform.runOnMain(self, finished);
    }

    /// `publr clone --progress json --no-open`: each step it prints drawn on the project's
    /// dashboard as it comes; the command's own page is never opened. No media comes down
    /// (Download media does that).
    fn clone(self: *RemoteJob, a: std.mem.Allocator) void {
        var child = std.process.spawn(io, .{
            .argv = &.{ sites.command_path, "clone", self.live, "--progress", "json", "--no-open" },
            .stdout = .pipe,
            .stderr = .pipe,
        }) catch |e| {
            self.line = @errorName(e);
            return;
        };
        var buffer: [4096]u8 = undefined;
        var reader = child.stdout.?.readerStreaming(io, &buffer);
        const last = moving.follow(gpa, a, &reader.interface, self.live, moveTold);
        var errors: [4096]u8 = undefined;
        var err_reader = child.stderr.?.readerStreaming(io, &errors);
        const said = err_reader.interface.allocRemaining(a, .limited(1 << 16)) catch "";
        const term = child.wait(io) catch {
            // Said where it is drawn, in the person's language.
            self.line = "";
            return;
        };
        self.ok = term == .exited and term.exited == 0;
        if (!self.ok) {
            const problem = if (last) |record| record.problem else "";
            self.line = if (problem.len > 0) problem else remote.lastLine(said);
        }
    }

    fn finished(ctx: ?*anyopaque) callconv(.c) void {
        const self: *RemoteJob = @ptrCast(@alignCast(ctx));
        defer {
            self.arena.deinit();
            gpa.free(self.live);
            gpa.free(self.sign_on);
            gpa.destroy(self);
        }
        if (self.needs_sign_in) {
            const live = gpa.dupe(u8, self.live) catch return;
            remote_pending.append(gpa, .{
                .kind = self.kind,
                .live = live,
            }) catch return gpa.free(live);
            cloud.signOnTo(syncing.slugOf(live), remoteSignedOn);
            return;
        }
        switch (self.kind) {
            .apps => {
                const pt = remoteTab(self.live) orelse return;
                const a = pt.arena.allocator();
                pt.apps_loading = false;
                const read = self.apps orelse {
                    pt.apps_unread = pt.folder.len == 0;
                    pt.signed_out = pt.server and self.ended;
                    return redrawAll();
                };
                pt.apps_unread = false;
                pt.signed_out = false;
                const copy = a.alloc(project.App, read.len) catch return;
                for (read, copy) |app, *to| to.* = .{
                    .name = a.dupe(u8, app.name) catch "",
                    .label = a.dupe(u8, app.label) catch "",
                    .address = a.dupe(u8, app.address) catch "",
                    .mount = a.dupe(u8, app.mount) catch "/",
                };
                if (pt.folder.len == 0) pt.apps = copy;
                pt.apps_loading = false;
            },
            .clone => {
                if (self.ok) {
                    refreshSites();
                    if (remoteTab(self.live)) |pt| becameLocal(pt);
                }
                moveEnded(self.live, .down, if (self.ok) null else if (self.line.len > 0) self.line else translated("Clone failed"));
                // Work on it cloned it: the copy goes to the agent now.
                // Build's Open waited for it: the tool starts in the copy.
                clonedForBuild(self.live, self.ok);
                const pt = remoteTab(self.live) orelse return redrawAll();
                if (self.ok and pt.work_after_clone and pt.folder.len > 0) {
                    handOff(pt);
                }
            },
        }
        redrawAll();
    }
};

var remote_pending: std.ArrayList(struct {
    kind: RemoteKind,
    live: []const u8,
}) = .empty;

fn startRemote(kind: RemoteKind, live: []const u8, sign_on: []const u8) void {
    const job = gpa.create(RemoteJob) catch return;
    job.* = .{
        .kind = kind,
        .live = gpa.dupe(u8, live) catch return gpa.destroy(job),
        .sign_on = gpa.dupe(u8, sign_on) catch return gpa.destroy(job),
        .server = servers.find(live) != null,
        .arena = .init(gpa),
    };
    platform.spawn(RemoteJob.run, .{job}) catch return;
}

/// Cloud's sign-on token for a project a job waited on: the job again, signing in first.
fn remoteSignedOn(signed: @import("cloud.zig").SignedOn) void {
    var k: usize = 0;
    while (k < remote_pending.items.len) {
        const waiting = remote_pending.items[k];
        if (!std.mem.eql(u8, syncing.slugOf(waiting.live), signed.slug)) {
            k += 1;
            continue;
        }
        _ = remote_pending.orderedRemove(k);
        defer gpa.free(waiting.live);
        if (signed.problem == null and signed.token.len > 0) {
            startRemote(waiting.kind, waiting.live, signed.token);
        } else {
            if (remoteTab(waiting.live)) |pt| {
                pt.apps_loading = false;
                pt.apps_unread = pt.folder.len == 0;
            }
            if (waiting.kind == .clone) moveEnded(waiting.live, .down, translated("Sign-in failed"));
        }
    }
    redrawAll();
}

/// The open tab of the project live at `live`, if any.
fn remoteTab(live: []const u8) ?*ProjectTab {
    for (tabs.items) |t| {
        const pt = t.project;
        if (pt.live.len > 0 and std.mem.eql(u8, hostOf(pt.live), hostOf(live))) return pt;
    }
    return null;
}

fn startClone(pt: *ProjectTab) void {
    if (pt.live.len == 0 or pt.folder.len > 0) return;
    if (pt.move) |m| if (m.running()) return;
    pt.move = .{
        .direction = .down,
        .phase = .packing,
    };
    startRemote(.clone, pt.live, "");
}

// Work on it: a self-hosted site's copy on this Mac handed to the person's agent. Without a
// copy, the site is cloned first (its progress on the dashboard), then handed over.

fn workOn(pt: *ProjectTab) void {
    std.debug.assert(pt.live.len > 0);
    if (pt.folder.len > 0) return handOff(pt);
    pt.work_after_clone = true;
    startClone(pt);
}

/// The agent Work on it hands a copy to: the first tool with Publr added, else the first one
/// on this Mac.
fn workTool() ?ai_tools.Tool {
    var list_buf: [handoff.tools.len]ai_tools.Tool = undefined;
    const list = tools.connected(&handoff.tools, &list_buf);
    if (list.len > 0) return list[0];
    for (handoff.tools) |t| if (tools.status[@backingInt(t)] == .found) return t;
    return null;
}

/// The copy's folder to the agent, with the first prompt saying what the folder is and how
/// its work reaches the site. With no agent to start, the prompt waits on the clipboard and
/// the folder opens in Finder.
fn handOff(pt: *ProjectTab) void {
    std.debug.assert(pt.folder.len > 0);
    pt.work_after_clone = false;
    const a = frame_arena.allocator();
    const words = "This folder is a copy of {address}. Work here; when a change is ready, " ++
        "`publr push` sends it to the site as a branch for review.";
    const prompt = filled(a, translated(words), .{
        .address = hostOf(pt.live),
    }) catch return;
    const folder = sites.folderOf(pt.folder);
    if (folder.len == 0) return;
    if (workTool()) |tool| {
        var cb: [1100]u8 = undefined;
        const command = tools.commandPath(tool, &cb) orelse "";
        if (handoff.start(gpa, io, env_map, chosenTerminal(), tool, command, folder, prompt)) return;
        std.debug.print("desktop: could not start {s} in {s}\n", .{ tool.name(), folder });
    }
    platform.setClipboardText(prompt);
    showInFinder(pt.folder);
}

/// Home's refresh, Command-R where Desktop draws: the sites on this Mac and the Cloud projects
/// read again (a project made on Cloud since shows).
fn refreshAll() void {
    refreshSites();
    takeRunningThumbs();
    if (cloud.token != null) cloud.refresh();
    redrawAll();
}

/// The site list read again, and every open tab told what changed in it.
fn refreshSites() void {
    sites.refresh();
    forgetRemovedLinks();
    syncTabs();
}

/// The live addresses (hosts) folders here are linked to that Cloud's last listing did not
/// have: projects removed on Cloud. Their folders are sites on this Mac again; `cloud.json`
/// stays on disk. Only a listing decides it, so a folder deployed since keeps its new link.
var removed_on_cloud: std.StringHashMapUnmanaged(void) = .empty;

/// Cloud listed again: which links point at projects it no longer has.
fn noteRemovedOnCloud() void {
    var keys = removed_on_cloud.keyIterator();
    while (keys.next()) |k| gpa.free(k.*);
    removed_on_cloud.clearRetainingCapacity();
    if (cloud.status != .signed_in or cloud.listing == null) return;
    for (sites.list.items) |s| if (s.live.len > 0 and linkedProject(s) == null) {
        const host = gpa.dupe(u8, hostOf(s.live)) catch continue;
        const slot = removed_on_cloud.getOrPut(gpa, host) catch {
            gpa.free(host);
            continue;
        };
        if (slot.found_existing) gpa.free(host);
    };
}

fn forgetRemovedLinks() void {
    for (sites.list.items) |*s| {
        if (s.live.len > 0 and removed_on_cloud.contains(hostOf(s.live))) sites.forgetLink(s);
    }
}

/// Each open project's tab as the site list now has it: a folder that went to Cloud (by
/// Desktop or by `publr deploy`) carries its live address, a link taken away leaves it, and a
/// Cloud project that came to this Mac gets its folder.
fn syncTabs() void {
    for (tabs.items) |t| {
        const pt = t.project;
        if (pt.folder.len == 0) {
            if (pt.live.len > 0) becameLocal(pt);
            continue;
        }
        const s = sites.find(pt.folder) orelse continue;
        if (std.mem.eql(u8, s.live, pt.live)) continue;
        const a = pt.arena.allocator();
        pt.live = a.dupe(u8, s.live) catch continue;
        var db: [512]u8 = undefined;
        const base = if (pt.live.len > 0) pt.live else s.address;
        pt.apps = project.readApps(io, a, siteDir(&db, pt.folder), base);
        takeAppThumbs(pt.folder, pt.apps);
    }
}

/// A cloned project's tab, now its copy on this Mac: the folder and its own apps.
fn becameLocal(pt: *ProjectTab) void {
    for (sites.list.items) |s| {
        if (s.live.len == 0 or !std.mem.eql(u8, hostOf(s.live), hostOf(pt.live))) continue;
        const a = pt.arena.allocator();
        // Tabs know a local project by its name, as the site list does.
        pt.folder = a.dupe(u8, s.name) catch return;
        var db: [512]u8 = undefined;
        pt.apps = project.readApps(io, a, siteDir(&db, pt.folder), pt.live);
        takeAppThumbs(pt.folder, pt.apps);
        return;
    }
}

fn onMenu(_: ?*anyopaque, tag: u32) void {
    switch (tag) {
        // Home and a dashboard read the sites and the Cloud projects again.
        Tag.reload => refreshAll(),
        // The project's admin, signed in, as its Open admin does.
        Tag.open_in_browser => if (active) |i| {
            const pt = tabs.items[i].project;
            if (pt.server) openServerAdmin(pt.live) else openInBrowserAt(pt.folder, pt.live, "/admin");
        },
        Tag.home => showHome(),
        Tag.close_tab => if (active) |i| closeTab(i) else window.close(),
        Tag.refresh_sites => refreshAll(),
        Tag.settings => openSettings(),
        Tag.add_server => {
            showHome();
            setView(.servers);
            openAddServer();
        },
        Tag.updates => {
            if (updater.state == .ready) return updater.restart();
            updater.check();
            openSettings();
            scroll = settings.updatesScroll(settingsState(), u);
            redrawAll();
        },
        else => if (tag >= Tag.tab and tag < Tag.tab + 9) showTab(tag - Tag.tab),
    }
}

// `publr://` links.

/// A `publr://` link macOS handed over. `publr://build?site=…&tool=…&prompt=…` is the
/// admin's Build page asking for an AI tool on the project whose admin is `site`: started in
/// the project's folder, in the terminal the person chose (Cursor in its own window), with the
/// prompt as its first message. A project not on this Mac (on Cloud only) cannot be worked on
/// here: Desktop comes forward and says so. `publr://open?folder=…` is the command opening a
/// site's tab (`publr desktop`, `open`, `new`).
fn onOpenUrl(url: []const u8) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const link = links.parse(arena.allocator(), url) orelse {
        std.debug.print("desktop: a link Desktop does not take: {s}\n", .{url});
        return;
    };
    switch (link) {
        .build => |b| buildLink(b),
        .open => |o| openLink(o),
    }
}

/// The site's tab, Desktop forward. A stopped site starts as its tab opens; one the command
/// is starting (`starting`) shows Starting… until it answers, and is not started twice.
fn openLink(o: links.Open) void {
    refreshSites();
    platform.activate();
    const s = sites.atFolder(o.folder) orelse return showNotice(
        translated("No site on this Mac in this folder"),
        filled(frame_arena.allocator(), translated("{folder} is not a site Publr lists, so it has no tab to open."), .{
            .folder = o.folder,
        }) catch "",
    );
    if (o.starting and !s.running) waitForStart(s.name);
    openLocal(s.name);
}

/// The longest the tab of a site the command is starting says Starting…: the command may be
/// fetching its release first.
const start_wait_max_ms = 10 * 60 * 1000;

/// `name`, which the command is starting, shown as starting until its server answers (or the
/// wait runs out), then its tab and card read again.
fn waitForStart(name: []const u8) void {
    if (starting.contains(name)) return;
    const owned = gpa.dupe(u8, name) catch return;
    starting.put(gpa, owned, false) catch return gpa.free(owned);
    const job = gpa.create(StartWait) catch {
        _ = starting.remove(owned);
        return gpa.free(owned);
    };
    job.* = .{
        .name = owned,
    };
    platform.spawn(StartWait.run, .{job}) catch {
        _ = starting.remove(owned);
        gpa.free(owned);
        gpa.destroy(job);
    };
}

const StartWait = struct {
    /// The key in `starting`, freed as it is taken out.
    name: []const u8,

    fn run(self: *StartWait) void {
        const step_ms = 500;
        var waited: u32 = 0;
        while (waited < start_wait_max_ms and !sites.isUp(self.name)) : (waited += step_ms) {
            std.Io.sleep(io, .fromMilliseconds(step_ms), .awake) catch break;
        }
        platform.runOnMain(self, finished);
    }

    fn finished(ctx: ?*anyopaque) callconv(.c) void {
        const self: *StartWait = @ptrCast(@alignCast(ctx));
        const kept_stopped = starting.get(self.name) orelse false;
        _ = starting.remove(self.name);
        // Keep stopped was asked while the command started it: stopped now that it is up.
        if (kept_stopped) stopInBackground(self.name);
        refreshSites();
        if (!kept_stopped) {
            for (tabs.items) |t| if (std.mem.eql(u8, t.project.folder, self.name)) takeAppThumbs(t.project.folder, t.project.apps);
        }
        gpa.free(self.name);
        gpa.destroy(self);
        redrawAll();
    }
};

/// `name`'s server stopped off the main thread, its card read again after.
fn stopInBackground(name: []const u8) void {
    const job = gpa.create(BackgroundStart) catch return;
    job.* = .{
        .name = gpa.dupe(u8, name) catch return gpa.destroy(job),
        .stop = true,
    };
    platform.spawn(BackgroundStart.run, .{job}) catch {
        gpa.free(job.name);
        gpa.destroy(job);
    };
}

fn buildLink(b: links.Build) void {
    refreshSites();
    var cb: [1100]u8 = undefined;
    const command = tools.commandPath(b.tool, &cb) orelse "";
    if (b.tool != .cursor and command.len == 0) {
        tools.check();
        return showNotice(
            filled(frame_arena.allocator(), translated("{tool} isn\u{2019}t on this Mac"), .{
                .tool = b.tool.name(),
            }) catch "",
            translated("Install it, or pick another tool on Build."),
        );
    }
    // Not connected yet: Settings › AI tools at its row, where Connect is the one approval
    // for every site on this Mac. Build's Open works once it is.
    if (tools.status[@backingInt(b.tool)] != .connected) {
        openSettings();
        scroll = settings.toolScroll(settingsState(), u, b.tool);
        redrawAll();
        return;
    }
    const s = siteOfAdmin(b.site) orelse {
        // A Cloud project or a self-hosted site with no copy here: its tab, the copy cloned,
        // then the tool started in it.
        if (elsewhereOfAdmin(b.site)) |pt| return cloneThenBuild(pt, b);
        return showNotice(
            translated("No project on this Mac has this admin"),
            filled(frame_arena.allocator(), translated("{site} is not the admin of a project on this Mac, so {tool} has no folder to start in."), .{
                .site = b.site,
                .tool = b.tool.name(),
            }) catch "",
        );
    };
    if (handoff.start(gpa, io, env_map, chosenTerminal(), b.tool, command, s.folder, b.prompt)) return;
    // The words are not lost: they wait on the clipboard for the person to paste.
    platform.setClipboardText(b.prompt);
    showNotice(
        filled(frame_arena.allocator(), translated("{tool} did not start"), .{
            .tool = b.tool.name(),
        }) catch "",
        translated("What you asked for is on the clipboard: start the tool in the project\u{2019}s folder and paste it."),
    );
}

/// Build's Open for a project with no copy here yet: once its clone is here, the tool
/// starts in it with the person's words. One at a time; a later Open replaces it.
const BuildAfterClone = struct {
    live: []u8,
    site: []u8,
    tool: ai_tools.Tool,
    prompt: []u8,

    fn deinit(pending: BuildAfterClone) void {
        gpa.free(pending.live);
        gpa.free(pending.site);
        gpa.free(pending.prompt);
    }
};
var build_after_clone: ?BuildAfterClone = null;

/// The project's tab opened (its dashboard shows the clone's progress) and its copy cloned,
/// the tool waiting for it.
fn cloneThenBuild(pt: *ProjectTab, b: links.Build) void {
    std.debug.assert(pt.live.len > 0);
    if (build_after_clone) |pending| pending.deinit();
    build_after_clone = null;
    const live = gpa.dupe(u8, pt.live) catch return;
    const site = gpa.dupe(u8, b.site) catch return gpa.free(live);
    const prompt = gpa.dupe(u8, b.prompt) catch {
        gpa.free(live);
        return gpa.free(site);
    };
    build_after_clone = .{
        .live = live,
        .site = site,
        .tool = b.tool,
        .prompt = prompt,
    };
    platform.activate();
    startClone(pt);
    redrawAll();
}

/// The clone of `live` ended: the tool waiting for it starts in the copy, or, when the clone
/// failed, waits no more (the project's dashboard says why).
fn clonedForBuild(live: []const u8, ok: bool) void {
    const pending = build_after_clone orelse return;
    if (!std.ascii.eqlIgnoreCase(hostOf(pending.live), hostOf(live))) return;
    build_after_clone = null;
    defer pending.deinit();
    if (!ok) return;
    buildLink(.{
        .site = pending.site,
        .tool = pending.tool,
        .prompt = pending.prompt,
    });
}

/// The tab of the project elsewhere whose admin is at `origin`, opened now: a Cloud project
/// Desktop lists, or a self-hosted site added to it. Null for any other admin.
fn elsewhereOfAdmin(origin: []const u8) ?*ProjectTab {
    if (cloudProjectOfAdmin(origin)) |p| {
        for (cloud.spaces) |sp| for (sp.projects) |one| {
            if (std.mem.eql(u8, one.slug, p.slug)) openProjectTab(p.name, "", p.address, sp.name);
        };
        return remoteTab(p.address);
    }
    const host = hostOnly(origin);
    for (servers.list.items, 0..) |address, i| {
        const site = servers_module.hostOf(address);
        if (std.ascii.eqlIgnoreCase(site, host) or links.adminOf(site, host)) {
            openServerTab(i);
            return remoteTab(address);
        }
    }
    return null;
}

/// The project on this Mac whose admin is at `origin`: a local one by its name (the admin of
/// `http://shop.localhost` is `http://admin.shop.localhost`), a self-hosted site's copy by the
/// site's address, a folder linked to Cloud by its project's address.
fn siteOfAdmin(origin: []const u8) ?sites_module.Site {
    const host = links.hostOf(origin);
    if (links.local(host)) {
        for (sites.list.items) |s| if (s.address.len > 0 and links.adminOf(hostOnly(s.address), hostOnly(origin))) return s;
        for (sites.list.items) |s| if (s.address.len > 0 and links.adminOfNamed(links.hostOf(s.address), host)) return s;
        return null;
    }
    // A self-hosted site's copy here, its admin at the site's own host or at `admin.` before it.
    for (servers.list.items) |address| {
        const site = servers_module.hostOf(address);
        const at = hostOnly(origin);
        if (!std.ascii.eqlIgnoreCase(site, at) and !links.adminOf(site, at)) continue;
        if (serverCopy(address)) |s| return s;
    }
    for (sites.list.items) |s| {
        if (s.live.len > 0 and links.sameProject(links.hostOf(s.live), host)) return s;
        if (s.live_admin.len > 0 and std.ascii.eqlIgnoreCase(links.hostOf(s.live_admin), host)) return s;
    }
    return null;
}

/// The Cloud project whose admin is at `origin`, when Desktop is signed in and lists it.
fn cloudProjectOfAdmin(origin: []const u8) ?@import("cloud.zig").Project {
    const host = links.hostOf(origin);
    for (cloud.spaces) |sp| for (sp.projects) |p| {
        if (links.sameProject(links.hostOf(p.address), host)) return p;
    };
    return null;
}

/// The host and port of an address, without its path or query.
fn hostOnly(url: []const u8) []const u8 {
    const rest = if (std.mem.indexOf(u8, url, "://")) |at| url[at + 3 ..] else return "";
    return rest[0 .. std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len];
}

var notice_title: []u8 = "";
var notice_text: []u8 = "";

/// Desktop forward with a plain message, unless a sheet is at work (it stays as it is).
fn showNotice(title: []const u8, text: []const u8) void {
    platform.activate();
    if (sheet_busy != null or deploy_job != null or building != null or open_sheet == .welcome) return;
    if (notice_title.len > 0) gpa.free(notice_title);
    if (notice_text.len > 0) gpa.free(notice_text);
    notice_title = gpa.dupe(u8, title) catch "";
    notice_text = gpa.dupe(u8, text) catch "";
    open_sheet = .notice;
    sheet_hover = .none;
    window.setTextInput(false);
    redrawAll();
}

fn noticeState() sheet.State {
    const size = window.size();
    return .{
        .title = notice_title,
        .description = notice_text,
        .fields = &.{},
        .primary = translated("OK"),
        .notice = true,
        .primary_enabled = true,
        .hover = sheet_hover,
        .window_width = @floatCast(size.w),
        .window_height = @floatCast(size.h),
    };
}

// What Desktop keeps between starts.

fn statePath(buf: []u8, name: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ support_dir, name }) catch "";
}

fn loadRecents() void {
    var pb: [1024]u8 = undefined;
    const saved = Io.Dir.cwd().readFileAlloc(io, statePath(&pb, "recents"), gpa, .limited(64 * 1024)) catch return;
    defer gpa.free(saved);
    var it = std.mem.tokenizeScalar(u8, saved, '\n');
    while (it.next()) |name| recents.append(gpa, gpa.dupe(u8, name) catch return) catch return;
}

fn rememberRecent(name: []const u8) void {
    for (recents.items, 0..) |r, i| if (std.mem.eql(u8, r, name)) {
        gpa.free(recents.orderedRemove(i));
        break;
    };
    recents.insert(gpa, 0, gpa.dupe(u8, name) catch return) catch return;
    if (recents.items.len > 50) gpa.free(recents.pop().?);
    saveRecents();
}

/// A renamed site keeps its place among the recents.
fn renameRecent(from: []const u8, to: []const u8) void {
    for (recents.items) |*held| if (std.mem.eql(u8, held.*, from)) {
        const kept = gpa.dupe(u8, to) catch return;
        gpa.free(held.*);
        held.* = kept;
        return saveRecents();
    };
}

fn saveRecents() void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    for (recents.items) |r| {
        out.appendSlice(gpa, r) catch return;
        out.append(gpa, '\n') catch return;
    }
    var pb: [1024]u8 = undefined;
    Io.Dir.cwd().writeFile(io, .{
        .sub_path = statePath(&pb, "recents"),
        .data = out.items,
    }) catch {};
}

test {
    _ = deploying;
    _ = moving;
    _ = updating;
    _ = @import("cloud.zig");
    _ = bar;
    _ = home;
    _ = project;
    _ = sites_module;
    _ = servers_module;
    _ = settings;
    _ = i18n;
    _ = handoff;
    _ = links;
    _ = terminal_bridge;
}

// Settings: where sites live, the command in Terminal, and the build every project runs.
// Read from the command's config each time the page opens, written back at once on every
// change.

/// What the Settings page shows: copies in their own arena, made again on every change.
var settings_arena: std.heap.ArenaAllocator = undefined;
var settings_ready = false;
var settings_folder: []const u8 = "";
/// The other folders, absolute (what `remove` is given) and as people read them.
var settings_folders: []const []const u8 = &.{};
var settings_shown: []const []const u8 = &.{};
/// The Publr every site runs, as people read it; null when each runs its own release.
var settings_publr: ?[]const u8 = null;
/// The admin set for new sites (`publr config admin`); empty when none is.
var settings_admin: []const u8 = "";
/// New projects' language (`pl`), empty for English.
var settings_language: []const u8 = "";

fn projectLanguageLabel(code: []const u8) []const u8 {
    for (project_languages) |l| if (std.mem.eql(u8, l.code, code)) return l.label;
    return code;
}

fn appLanguagePath(buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}/language", .{support_dir}) catch "";
}

/// Desktop's language as last chosen; the Mac's when none was.
fn loadAppLanguage() void {
    var pb: [1024]u8 = undefined;
    var buf: [16]u8 = undefined;
    const text = Io.Dir.cwd().readFile(io, appLanguagePath(&pb), &buf) catch "";
    app_language = std.meta.stringToEnum(i18n.Choice, std.mem.trim(u8, text, " \n")) orelse .system;
    i18n.use(app_language);
}

fn openLanguageSheet(of: @TypeOf(language_of)) void {
    language_of = of;
    language_pick = switch (of) {
        .app => @backingInt(app_language),
        .projects => for (project_languages, 0..) |l, i| {
            if (std.mem.eql(u8, l.code, settings_language)) break i;
        } else 0,
    };
    open_sheet = .language;
    sheet_error = null;
    sheet_hover = .none;
    redrawAll();
}

/// The languages the sheet offers (kept here: the sheet holds the slice).
var language_options: [3][]const u8 = undefined;

fn languageOptions(app: bool) []const []const u8 {
    if (!app) {
        language_options[0] = "English";
        language_options[1] = "Polski";
        return language_options[0..2];
    }
    language_options = .{
        i18n.Choice.system.label(),
        "English",
        "Polski",
    };
    return &language_options;
}

fn languageState() sheet.State {
    const size = window.size();
    const app = language_of == .app;
    return .{
        .title = if (app) translated("Publr Desktop's language") else translated("New projects' language"),
        .description = if (app) translated("The language Publr Desktop speaks to you.") else translated("Every project you make starts in this language: its admin speaks it, and its first account too."),
        .choice = .{
            .label = translated("Language"),
            .options = languageOptions(app),
            .selected = language_pick,
        },
        .fields = &.{},
        .primary = translated("Save"),
        .primary_enabled = true,
        .hover = sheet_hover,
        .window_width = @floatCast(size.w),
        .window_height = @floatCast(size.h),
    };
}

fn saveLanguage() void {
    switch (language_of) {
        .app => {
            const choice: i18n.Choice = @fromBackingInt(@intCast(language_pick));
            var pb: [1024]u8 = undefined;
            Io.Dir.cwd().writeFile(io, .{
                .sub_path = appLanguagePath(&pb),
                .data = @tagName(choice),
            }) catch {
                sheet_error = translated("The setting could not be saved.");
                return redrawAll();
            };
            app_language = choice;
            i18n.use(choice);
            buildMenus();
        },
        .projects => {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            var config = core.Config.load(io, arena.allocator(), env_map) catch {
                sheet_error = translated("The setting could not be saved.");
                return redrawAll();
            };
            config.language = project_languages[language_pick].code;
            config.save() catch {
                sheet_error = translated("The setting could not be saved.");
                return redrawAll();
            };
        },
    }
    closeSheet();
    loadSettings();
    redrawAll();
}
/// Advanced is unfolded (for this run only).
var settings_advanced = false;
var settings_busy: ?[]const u8 = null;
var settings_problem: ?[]const u8 = null;

/// Home on its Settings page, read from the config afresh.
fn openSettings() void {
    menu = null;
    if (active != null) showHome();
    view = .settings;
    scroll = 0;
    loadSettings();
    settings_problem = null;
    hover = .none;
    redrawAll();
}

fn loadSettings() void {
    if (!settings_ready) {
        settings_arena = .init(gpa);
        settings_ready = true;
    }
    _ = settings_arena.reset(.retain_capacity);
    const a = settings_arena.allocator();
    const config = core.Config.load(io, a, env_map) catch |e| {
        settings_problem = translated("The settings could not be read.");
        return std.debug.print("desktop: settings: {t}\n", .{e});
    };
    settings_folder = shortFolder(a, config.folder);
    settings_folders = config.folders;
    const shown = a.alloc([]const u8, config.folders.len) catch return;
    for (config.folders, shown) |f, *out| out.* = shortFolder(a, f);
    settings_shown = shown;
    settings_publr = if (config.publr.len > 0) shortFolder(a, config.publr) else null;
    settings_admin = config.admin;
    settings_language = config.language;
}

/// Settings' admin for new sites, as people read it.
fn settingsAdmin() []const u8 {
    if (settings_admin.len > 0) return settings_admin;
    if (cloud.status == .signed_in and cloud.account_email.len > 0) return cloud.account_email;
    return translated("Not set");
}

fn settingsState() settings.State {
    const size = window.size();
    return .{
        .top = bar.height,
        .left = home.sidebar_width,
        .width = @floatCast(size.w),
        .height = @floatCast(size.h),
        .folder = settings_folder,
        .folders = settings_shown,
        .publr = settings_publr,
        .admin = settingsAdmin(),
        .app_language = app_language.label(),
        .project_language = projectLanguageLabel(settings_language),
        .tools = tools.rows(&tool_rows),
        .terminals = terminal_found,
        .terminal = chosenTerminal(),
        .terminal_recommended = terminal_recommended,
        .version = updating.version,
        .update_line = updateLine(),
        .update_button = updateButton(),
        .projects_update = projectsUpdate(),
        .advanced = settings_advanced,
        .scroll = scroll,
        .busy = settings_busy,
        .problem = settings_problem,
        .hover = switch (hover) {
            .settings => |h| h,
            else => .none,
        },
    };
}

var update_line_buffer: [256]u8 = undefined;

/// How Desktop's updates stand, in Settings.
fn updateLine() []const u8 {
    if (!updater.enabled()) return translated("Built from source: no updates.");
    const buffer = &update_line_buffer;
    return switch (updater.state) {
        .idle => "",
        .checking => translated("Checking for updates…"),
        .up_to_date => translated("Up to date."),
        .downloading => fill(buffer, translated("Downloading {version}…"), .{ .version = updater.newer }),
        .ready => fill(buffer, translated("{version} is ready. Restart Publr Desktop to use it."), .{ .version = updater.newer }),
        .available => fill(buffer, translated("{version} is out. Download it, then replace this app with it."), .{ .version = updater.newer }),
        .unsupported => fill(buffer, translated("{version} is out, but it needs macOS {needs}. This Mac has {has}, so this version stays."), .{ .version = updater.newer, .needs = updater.needs, .has = updater.has }),
        .failed => translated("Couldn’t check for updates. Check your connection, then try again."),
    };
}

fn updateButton() []const u8 {
    if (!updater.enabled()) return "";
    return switch (updater.state) {
        .checking, .downloading => "",
        .ready => translated("Restart to update"),
        .available => translated("Download"),
        else => translated("Check for updates"),
    };
}

fn updaterChanged() void {
    buildMenus();
    redrawAll();
}

fn clickUpdate() void {
    switch (updater.state) {
        .ready => updater.restart(),
        .available => {
            var buffer: [512]u8 = undefined;
            platform.openInBrowser(std.fmt.bufPrintSentinel(&buffer, "{s}", .{updater.page()}, 0) catch return);
        },
        else => updater.check(),
    }
}

fn clickSettings(t: settings.Target) void {
    switch (t) {
        .change_folder => chooseFolder(.default),
        .change_admin => openAdminSheet(),
        .change_app_language => openLanguageSheet(.app),
        .change_project_language => openLanguageSheet(.projects),
        .connect_tool => |tool| tools.connect(tool),
        .terminal => |i| if (i < terminal_found.len) chooseTerminal(terminal_found[i]),
        .update => clickUpdate(),
        .projects_update => {
            setProjectsUpdate(!projectsUpdate());
            updateBehind();
            redrawAll();
        },
        .add_folder => chooseFolder(.add),
        .remove_folder => |i| removeFolder(i),
        .advanced => {
            settings_advanced = !settings_advanced;
            scroll = @min(scroll, settings.maxScroll(settingsState(), u));
        },
        .choose_publr => choosePublr(null, false),
        .clear_publr => choosePublr(null, true),
        .none => {},
    }
    hover = .none;
    redrawAll();
}

/// The config read, changed by `change` and written, then the sheet and Home again.
fn changeConfig(change: *const fn (*core.Config) anyerror!void) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var config = core.Config.load(io, arena.allocator(), env_map) catch {
        settings_problem = translated("The settings could not be read.");
        return redrawAll();
    };
    change(&config) catch |e| {
        settings_problem = switch (e) {
            error.TooManyFolders => translated("That is as many folders as Desktop lists."),
            else => translated("The settings could not be saved."),
        };
        return redrawAll();
    };
    config.save() catch {
        settings_problem = translated("The settings could not be saved.");
        return redrawAll();
    };
    settings_problem = null;
    loadSettings();
    refreshSites();
    redrawAll();
}

const FolderFor = enum {
    default,
    add,
};

/// The system's folder chooser, off the main thread: AppleScript's `choose folder`, the
/// same panel apps open.
const ChooseFolder = struct {
    purpose: FolderFor,
    /// The panel's words, in the person's language (chosen on the main thread).
    prompt: []const u8,
    chosen: []u8 = &.{},

    fn run(job: *ChooseFolder) void {
        const script = std.fmt.allocPrint(gpa, "POSIX path of (choose folder with prompt \"{s}\")", .{job.prompt}) catch return platform.runOnMain(job, finish);
        defer gpa.free(script);
        const result = std.process.run(gpa, io, .{
            .argv = &.{ "osascript", "-e", script },
        }) catch return platform.runOnMain(job, finish);
        defer gpa.free(result.stderr);
        const ok = result.term == .exited and result.term.exited == 0;
        if (ok) {
            const path = std.mem.trimEnd(u8, std.mem.trim(u8, result.stdout, " \r\n"), "/");
            job.chosen = gpa.dupe(u8, path) catch &.{};
        }
        gpa.free(result.stdout);
        platform.runOnMain(job, finish);
    }

    fn finish(ctx: ?*anyopaque) callconv(.c) void {
        const job: *ChooseFolder = @ptrCast(@alignCast(ctx));
        defer {
            gpa.free(job.chosen);
            gpa.destroy(job);
        }
        settings_busy = null;
        if (job.chosen.len == 0) return redrawAll();
        chosen_folder = job.chosen;
        changeConfig(switch (job.purpose) {
            .default => setDefaultFolder,
            .add => addFolder,
        });
        chosen_folder = "";
    }
};

/// The folder just chosen, for `changeConfig`'s change.
var chosen_folder: []const u8 = "";

fn setDefaultFolder(config: *core.Config) anyerror!void {
    config.folder = chosen_folder;
    try Io.Dir.cwd().createDirPath(io, chosen_folder);
}

fn addFolder(config: *core.Config) anyerror!void {
    _ = try config.add(chosen_folder);
}

fn chooseFolder(purpose: FolderFor) void {
    if (settings_busy != null) return;
    const job = gpa.create(ChooseFolder) catch return;
    job.* = .{
        .purpose = purpose,
        .prompt = if (purpose == .default) translated("Where new sites go") else translated("A folder of sites, or a site's folder"),
    };
    settings_busy = translated("Choosing a folder…");
    redrawAll();
    platform.spawn(ChooseFolder.run, .{job}) catch {
        settings_busy = null;
        gpa.destroy(job);
        return;
    };
}

var removing: usize = 0;

fn removeFolder(i: usize) void {
    if (i >= settings_folders.len) return;
    removing = i;
    changeConfig(removeChosen);
}

fn removeChosen(config: *core.Config) anyerror!void {
    _ = try config.remove(settings_folders[removing]);
}

/// The Publr a project (or, with no name, every site) runs: a binary chosen in the system's
/// file panel, or (`clear`) its own release again. Off the main thread: the panel waits for
/// the person, and a running site restarts on the new Publr.
const ChoosePublr = struct {
    /// The project's site; null for every site.
    name: ?[]u8,
    clear: bool,
    /// The panel's words, in the person's language (chosen on the main thread).
    prompt: []const u8,
    failed: bool = false,

    fn run(job: *ChoosePublr) void {
        defer platform.runOnMain(job, finish);
        var path: []u8 = &.{};
        defer gpa.free(path);
        if (!job.clear) {
            const script = std.fmt.allocPrint(gpa, "POSIX path of (choose file with prompt \"{s}\")", .{job.prompt}) catch return;
            defer gpa.free(script);
            const result = std.process.run(gpa, io, .{
                .argv = &.{ "osascript", "-e", script },
            }) catch return;
            defer gpa.free(result.stderr);
            defer gpa.free(result.stdout);
            // Cancelled: nothing changes.
            if (result.term != .exited or result.term.exited != 0) return;
            path = gpa.dupe(u8, std.mem.trim(u8, result.stdout, " \r\n")) catch return;
            if (path.len == 0) return;
        }
        sites.choosePublr(job.name, path) catch |e| {
            job.failed = true;
            std.debug.print("desktop: choosing the Publr: {t}\n", .{e});
        };
    }

    fn finish(ctx: ?*anyopaque) callconv(.c) void {
        const job: *ChoosePublr = @ptrCast(@alignCast(ctx));
        defer {
            if (job.name) |n| gpa.free(n);
            gpa.destroy(job);
        }
        if (job.name == null) {
            settings_busy = null;
            settings_problem = if (job.failed) translated("That Publr could not be used.") else null;
            loadSettings();
        }
        refreshSites();
        redrawAll();
    }
};

fn choosePublr(name: ?[]const u8, clear: bool) void {
    if (name == null and settings_busy != null) return;
    const job = gpa.create(ChoosePublr) catch return;
    job.* = .{
        .name = if (name) |n| gpa.dupe(u8, n) catch return gpa.destroy(job) else null,
        .clear = clear,
        .prompt = translated("Choose a publr binary"),
    };
    if (name == null) {
        settings_busy = if (clear) translated("Going back to each site's release…") else translated("Choosing a Publr…");
        redrawAll();
    }
    platform.spawn(ChoosePublr.run, .{job}) catch {
        if (name == null) settings_busy = null;
        if (job.name) |n| gpa.free(n);
        gpa.destroy(job);
        return;
    };
}

// The terminal AI tools start in.

const terminals = @import("terminals.zig");

var terminal_list: [terminals.all.len]terminals.Terminal = undefined;
/// The terminals on this Mac, found at start.
var terminal_found: []const terminals.Terminal = &.{};
/// The one the person chose (welcome, Settings), or null: the recommended one.
var terminal_pick: ?terminals.Terminal = null;
var terminal_recommended: terminals.Terminal = .terminal;

fn terminalPath(buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}/terminal", .{support_dir}) catch "";
}

fn loadTerminal() void {
    terminal_found = terminals.found(io, &terminal_list);
    terminal_recommended = terminals.recommended(gpa, io, terminal_found);
    var pb: [1024]u8 = undefined;
    terminal_pick = terminals.load(io, terminalPath(&pb), terminal_found);
}

/// The terminal a tool starts in: the one chosen, else the recommended one.
fn chosenTerminal() terminals.Terminal {
    return terminal_pick orelse terminal_recommended;
}

/// `t` chosen and kept, so the welcome and Settings say the same.
fn chooseTerminal(t: terminals.Terminal) void {
    terminal_pick = t;
    var pb: [1024]u8 = undefined;
    terminals.save(io, terminalPath(&pb), t) catch |e| std.debug.print("desktop: saving the terminal: {t}\n", .{e});
    redrawAll();
}

fn bridgePort(env: *const std.process.Environ.Map) u16 {
    const text = env.get("DESKTOP_BRIDGE_PORT") orelse return terminal_bridge.default_port;
    return std.fmt.parseInt(u16, text, 10) catch terminal_bridge.default_port;
}
