//! A project's own tab: its dashboard, laid out as Cloud's project page is. The header with
//! the name and state, View site and Open admin (both open in the person's browser) and the
//! "more" menu; the one thing that needs the person now (if anything), or a move of the
//! project going on (Clone to this Mac, Share on Cloud) in the same place; the apps as cards;
//! the details. A tab never shows a page of the site. Layout and hit testing together, so
//! what is drawn is what answers the mouse.

const std = @import("std");
const ui = @import("ui");
const icons = @import("publr_icons");
const home = @import("home.zig");
const moving = @import("move.zig");
const Theme = @import("theme.zig").Theme;
const i18n = @import("i18n.zig");
const translated = i18n.translated;
const centred = @import("bar.zig").centred;
const empty = @import("empty.zig");

const content_max: f32 = 1080;
const pad: f32 = 40;
const button_height: f32 = 36;
const callout_height: f32 = 64;
/// A move going on: its step, bytes and time, a bar, and every step in a row.
const move_height: f32 = 116;
const card_min: f32 = 260;
const card_gap: f32 = 20;
const card_thumb_ratio: f32 = 0.56;
const card_body: f32 = 76;
const card_foot: f32 = 40;
const row_height: f32 = 52;
const menu_width: f32 = 230;
const menu_item: f32 = 32;
const menu_pad: f32 = 6;

/// One app of the project, by its folder's `app.zon`.
pub const App = struct {
    name: []const u8,
    label: []const u8,
    /// Where its site is ("https://shop.publr.app/blog"), empty when it cannot be told.
    address: []const u8,
    /// Its mount: "/", "/blog", or the subdomain ("docs.").
    mount: []const u8 = "/",
};

/// The rare things, in the "more" menu.
pub const Rare = enum {
    rename,
    clone,
    finder,
    copy_path,
    deploy,
    /// In Deploy's place for a site Cloud's Publr cannot open.
    make_compatible,
    dashboard,
    remove,
    /// A self-hosted site's address, to the clipboard.
    copy_address,
    /// A self-hosted site: this computer signed out there, the site forgotten here.
    sign_out,

    fn label(r: Rare) []const u8 {
        return switch (r) {
            .rename => translated("Rename\u{2026}"),
            .clone => translated("Clone to this Mac"),
            .finder => translated("Show in Finder"),
            .copy_path => translated("Copy path"),
            .deploy => translated("Share on Cloud\u{2026}"),
            .make_compatible => translated("Convert to regular build\u{2026}"),
            .dashboard => translated("Open in Cloud dashboard"),
            .remove => translated("Remove from this Mac"),
            .copy_address => translated("Copy address"),
            .sign_out => translated("Sign out"),
        };
    }

    fn icon(r: Rare) []const u8 {
        return switch (r) {
            .rename => icons.edit,
            .clone => icons.device_desktop,
            .finder => icons.folder,
            .copy_path => icons.copy,
            .deploy => icons.upload,
            .make_compatible => icons.sync,
            .dashboard => icons.globe,
            .remove => icons.trash,
            .copy_address => icons.copy,
            .sign_out => icons.logout,
        };
    }
};

pub const Target = union(enum) {
    none,
    /// Open admin, in the header or once a move is done: the admin in the browser.
    admin,
    /// View site, in the header or once a move is done: the site in the browser.
    site,
    /// The address in the header: opens the site too.
    address,
    more,
    /// "Clone to this Mac", for a project only on Cloud.
    clone,
    /// "Work on it", for a self-hosted site: its copy here (cloned first when there is none)
    /// handed to the person's agent.
    work,
    rare: Rare,
    /// Outside the open menu: closes it.
    outside,
    /// The callout's action: send the work, or open its review.
    callout,
    /// A move that stopped: Try again.
    retry,
    /// The apps that could not be read: Open admin, as the header's.
    apps_admin,
    /// An app's card: the app in the browser.
    app: usize,
    finder,
    /// The folder's path to the clipboard, to open it in Terminal.
    copy_path,
    /// An app card's Rename: the name people read for it.
    rename_app: usize,
    /// Advanced, at the details' foot: fold or unfold it.
    advanced,
    /// Under Advanced: a build of Publr for this project, or its own version again.
    choose_build,
    use_pin,
    /// The site's tests: run, run in a window to watch, or run with every step written down
    /// and the walkthrough opened.
    tests_run,
    tests_watch,
    tests_report,
};

/// A site's tests as the `publr` command says them (`publr test --last --json`).
pub const Tests = struct {
    /// The last run in words ("12 passed, 1 failed, 5 minutes ago"), or why none can run.
    said: []const u8,
    /// The first test that failed in the last run; empty for none.
    failed: []const u8 = "",
    /// A run going on, in words ("Running the tests…"); empty for none.
    busy: []const u8 = "",
    /// There are tests and its Publr runs them: the buttons answer.
    ready: bool = false,
};

/// What needs the person now, if anything.
/// The callout under the header: the work waiting for Cloud (a linked folder), or where a
/// site on this Mac stands against the Publr Cloud runs.
/// `starting`: a stopped site on this Mac starting as its page opened, with Keep stopped.
pub const Callout = enum { none, unsent, waiting, failed, local_only, update_out, starting };

pub const State = struct {
    /// Where the tab's content starts: under the tab bar.
    top: f32,
    width: f32,
    height: f32,
    name: []const u8,
    kind: home.Kind,
    /// "Up to date", "Running on this Mac", "Live on Cloud".
    status: []const u8,
    running: bool,
    changed: bool,
    callout: Callout,
    /// Why keeping it in sync failed, as the command said it; the failed callout's words.
    failed_why: []const u8 = "",
    /// The version callout's words: why it is local only, or which release is out.
    callout_title: []const u8 = "",
    /// Cloud's Publr cannot open it: Make Cloud compatible takes Deploy's place.
    local_only: bool = false,
    /// The project's address: live on Cloud, else this Mac's.
    address: []const u8,
    /// The Cloud space; empty when not on Cloud or not known.
    space: []const u8,
    /// The folder on this Mac, as people read it (`~/Publr/shop`); empty when none.
    folder: []const u8,
    /// The Publr version it pins ("0.6.4"); empty when unknown.
    pin: []const u8 = "",
    /// A build of Publr chosen for this project, and one chosen for every project, as people
    /// read them; empty when none.
    own_build: []const u8 = "",
    shared_build: []const u8 = "",
    /// Advanced is unfolded.
    advanced: bool = false,
    /// A move of the project going on, or just ended (Clone to this Mac, Share on Cloud):
    /// drawn in the callout's place.
    move: ?moving.State = null,
    /// Its apps are being asked of the Publr it lives on: placeholder cards meanwhile.
    apps_loading: bool = false,
    /// A self-hosted site that no longer takes this computer's sign-in.
    signed_out: bool = false,
    /// Its apps could not be read from where it lives (a proxy's sign-in in front of it, say).
    apps_unread: bool = false,
    apps: []const App,
    /// Each app's picture in the `ui`, by the apps' order; null where there is none yet.
    app_thumbs: []const ?[]const u8,
    menu_open: bool,
    /// The folder's path was just copied: its button says so.
    copied: bool = false,
    /// The site's own tests, on a site on this Mac; null for others.
    tests: ?Tests = null,
    /// How far the dashboard is scrolled.
    scroll: f32,
    hover: Target,
};

fn thumbOf(s: State, k: usize) ?[]const u8 {
    return if (k < s.app_thumbs.len) s.app_thumbs[k] else null;
}

fn same(a: Target, b: Target) bool {
    return std.meta.eql(a, b);
}

/// A move is going on: what would start another, or change the project under it, waits.
fn moveRunning(s: State) bool {
    const m = s.move orelse return false;
    return m.running();
}

const button_text: ui.TextStyle = .{
    .size = 13,
    .weight = 500,
};

// The layout, top to bottom.

fn contentX(s: State) f32 {
    return @max(pad, (s.width - content_max) / 2);
}

fn contentWidth(s: State) f32 {
    return @min(content_max, s.width - 2 * pad);
}

fn headTop(s: State) f32 {
    return s.top + 36 - s.scroll;
}

fn moreRect(s: State) ui.Rect {
    return .{
        .x = contentX(s) + contentWidth(s) - button_height,
        .y = headTop(s) + 4,
        .w = button_height,
        .h = button_height,
    };
}

fn adminRect(s: State, u: *ui.Ui) ui.Rect {
    const w = u.measure(translated("Open admin"), button_text) + 36;
    const more = moreRect(s);
    return .{
        .x = more.x - 8 - w,
        .y = more.y,
        .w = w,
        .h = button_height,
    };
}

fn siteLabel(s: State) []const u8 {
    return if (s.kind == .local or s.kind == .server) translated("View site") else translated("View live site");
}

fn siteRect(s: State, u: *ui.Ui) ui.Rect {
    const w = u.measure(siteLabel(s), button_text) + 32;
    const admin = adminRect(s, u);
    return .{
        .x = admin.x - 8 - w,
        .y = admin.y,
        .w = w,
        .h = button_height,
    };
}

/// The header's first button: Clone to this Mac for a project only on Cloud, Work on it for a
/// self-hosted site; Cloning… while either clones.
fn cloneLabel(s: State) []const u8 {
    if (moveRunning(s)) return translated("Cloning\u{2026}");
    return if (s.kind == .server) translated("Work on it") else translated("Clone to this Mac");
}

/// Whether the header has that first button.
fn cloneShown(s: State) bool {
    return s.kind == .cloud or s.kind == .server;
}

fn cloneRect(s: State, u: *ui.Ui) ui.Rect {
    const w = u.measure(cloneLabel(s), button_text) + 32;
    const site = siteRect(s, u);
    return .{
        .x = site.x - 8 - w,
        .y = site.y,
        .w = w,
        .h = button_height,
    };
}

/// Whether the line under the name says the state: not when a sync callout says it at length
/// (a version callout says something else, and a move takes the callout's place).
fn statusShown(s: State) bool {
    if (s.move != null) return true;
    return switch (s.callout) {
        .none, .local_only, .update_out, .starting => true,
        .unsent, .waiting, .failed => false,
    };
}

fn addressRect(s: State, u: *ui.Ui) ui.Rect {
    const after_status = if (statusShown(s)) 12 + u.measure(s.status, .{ .size = 13 }) + 22 else 0;
    const x = contentX(s) + after_status;
    return .{
        .x = x,
        .y = headTop(s) + 44,
        .w = u.measure(hostOf(s.address), .{ .size = 13 }),
        .h = 20,
    };
}

fn headBottom(s: State) f32 {
    return headTop(s) + 92;
}

/// Something shows under the header: a move, or the callout.
fn calloutShown(s: State) bool {
    return s.move != null or s.callout != .none;
}

fn calloutRect(s: State) ui.Rect {
    return .{
        .x = contentX(s),
        .y = headBottom(s),
        .w = contentWidth(s),
        .h = if (moveRunning(s)) move_height else callout_height,
    };
}

fn appsTop(s: State) f32 {
    return headBottom(s) + (if (calloutShown(s)) calloutRect(s).h + 32 else 0);
}

/// A move's buttons at the callout's right end: Open admin, and View site before it, once it
/// is done; Try again once it stopped.
fn moveButton(s: State, u: *ui.Ui, label: []const u8, right: f32) ui.Rect {
    const r = calloutRect(s);
    const w = u.measure(label, button_text) + 32;
    return .{
        .x = right - w,
        .y = r.y + (r.h - 32) / 2,
        .w = w,
        .h = 32,
    };
}

fn doneAdminRect(s: State, u: *ui.Ui) ui.Rect {
    const r = calloutRect(s);
    return moveButton(s, u, translated("Open admin"), r.x + r.w - 14);
}

fn doneSiteRect(s: State, u: *ui.Ui) ui.Rect {
    return moveButton(s, u, siteLabel(s), doneAdminRect(s, u).x - 8);
}

fn retryRect(s: State, u: *ui.Ui) ui.Rect {
    const r = calloutRect(s);
    return moveButton(s, u, translated("Try again"), r.x + r.w - 14);
}

fn columns(s: State) usize {
    const n: usize = @intFromFloat(@max(1, @floor((contentWidth(s) + card_gap) / (card_min + card_gap))));
    return @max(1, @min(n, 3));
}

fn cardWidth(s: State) f32 {
    const n: f32 = @floatFromInt(columns(s));
    return (contentWidth(s) - card_gap * (n - 1)) / n;
}

fn cardHeight(s: State) f32 {
    return cardWidth(s) * card_thumb_ratio + card_body + card_foot;
}

/// Rename, at the right end of a card's foot.
fn appRenameRect(s: State, u: *ui.Ui, k: usize) ui.Rect {
    const r = cardRect(s, k);
    const w = u.measure(translated("Rename"), foot_text) + 16;
    return .{
        .x = r.x + r.w - 10 - w,
        .y = r.y + r.h - card_foot,
        .w = w,
        .h = card_foot,
    };
}

const foot_text: ui.TextStyle = .{
    .size = 12,
};

fn cardRect(s: State, k: usize) ui.Rect {
    const n = columns(s);
    const col: f32 = @floatFromInt(k % n);
    const line: f32 = @floatFromInt(k / n);
    return .{
        .x = contentX(s) + (cardWidth(s) + card_gap) * col,
        .y = appsTop(s) + 56 + (cardHeight(s) + card_gap) * line,
        .w = cardWidth(s),
        .h = cardHeight(s),
    };
}

/// Placeholder cards while a remote project's apps load.
const loading_cards = 3;

fn cardsShown(s: State) usize {
    return if (s.apps_loading) loading_cards else s.apps.len;
}

/// Where the tests start: under the apps.
fn testsTop(s: State, u: *ui.Ui) f32 {
    // No cards: the empty state takes their place.
    if (cardsShown(s) == 0) return appsTop(s) + 56 + empty.height(u, emptyApps(s), contentWidth(s)) + 28;
    const lines = (cardsShown(s) + columns(s) - 1) / columns(s);
    return appsTop(s) + 56 + (cardHeight(s) + card_gap) * @as(f32, @floatFromInt(lines)) + 28;
}

fn detailsTop(s: State, u: *ui.Ui) f32 {
    const tests = s.tests orelse return testsTop(s, u);
    const failed_line: f32 = if (tests.failed.len > 0) 22 else 0;
    return testsTop(s, u) + 56 + row_height + failed_line + 28;
}

const TestButton = enum { run, watch, report };

fn testLabel(b: TestButton) []const u8 {
    return switch (b) {
        .run => translated("Run"),
        .watch => translated("Watch"),
        .report => translated("Open report"),
    };
}

fn testTarget(b: TestButton) Target {
    return switch (b) {
        .run => .tests_run,
        .watch => .tests_watch,
        .report => .tests_report,
    };
}

/// The tests' buttons, from the right: Run, Watch, Open report.
fn testRect(s: State, u: *ui.Ui, b: TestButton) ui.Rect {
    const y = testsTop(s, u) + 56 + (row_height - button_height) / 2;
    var right = contentX(s) + contentWidth(s);
    for ([_]TestButton{ .run, .watch, .report }) |one| {
        const w = u.measure(testLabel(one), button_text) + 28;
        if (one == b) return .{
            .x = right - w,
            .y = y,
            .w = w,
            .h = button_height,
        };
        right -= w + 8;
    }
    unreachable;
}

/// What shows in place of the app cards when there are none, or none could be read.
fn emptyApps(s: State) empty.State {
    if (s.apps_unread and s.signed_out) return .{
        .icon = icons.alert_triangle,
        .title = translated("This Mac is signed out of the site"),
        .description = translated("The site ended the sign-in. Sign in again to see its apps."),
        .action = translated("Sign in again"),
        .primary = true,
        .compact = true,
        .hovered = same(s.hover, .apps_admin),
    };
    if (s.apps_unread) return .{
        .icon = icons.alert_triangle,
        .title = translated("Desktop couldn\u{2019}t read its apps"),
        .description = translated("Something in front of the site, a sign-in or a proxy, answered instead."),
        .action = translated("Open admin"),
        .primary = false,
        .compact = true,
        .hovered = same(s.hover, .apps_admin),
    };
    return .{
        .icon = icons.layout_grid,
        .title = translated("No apps yet"),
        .description = if (s.folder.len > 0) translated("Each folder in the project\u{2019}s apps folder is an app, and shows up here.") else translated("Apps added to the site show up here."),
        .compact = true,
    };
}

fn emptyAppsRect(s: State, u: *ui.Ui) ui.Rect {
    return .{
        .x = contentX(s),
        .y = appsTop(s) + 56,
        .w = contentWidth(s),
        .h = empty.height(u, emptyApps(s), contentWidth(s)),
    };
}

fn detailRow(s: State, u: *ui.Ui, k: usize) ui.Rect {
    return .{
        .x = contentX(s),
        .y = detailsTop(s, u) + 56 + row_height * @as(f32, @floatFromInt(k)),
        .w = contentWidth(s),
        .h = row_height,
    };
}

const Detail = struct {
    label: []const u8,
    value: []const u8,
};

fn details(s: State, out: *[5]Detail) []const Detail {
    var n: usize = 0;
    out[n] = .{
        .label = translated("Name"),
        .value = s.name,
    };
    n += 1;
    out[n] = .{
        .label = if (s.kind == .local or s.kind == .server) translated("Address") else translated("Live address"),
        .value = hostOf(s.address),
    };
    n += 1;
    if (s.kind == .cloud or s.kind == .both) {
        out[n] = .{
            .label = translated("Cloud space"),
            .value = if (s.space.len > 0) s.space else "\u{2014}",
        };
        n += 1;
    }
    if (s.folder.len > 0) {
        out[n] = .{
            .label = translated("On this Mac"),
            .value = s.folder,
        };
        n += 1;
    }
    return out[0..n];
}

fn copyLabel() []const u8 {
    return translated("Copy path");
}

fn copiedLabel() []const u8 {
    return translated("Copied");
}

/// Copy path, left of Show in Finder.
fn copyRect(s: State, u: *ui.Ui, list: []const Detail) ui.Rect {
    const f = finderRect(s, u, list);
    const w = u.measure(copyLabel(), button_text) + 4;
    return .{
        .x = f.x - 20 - w,
        .y = f.y,
        .w = w,
        .h = f.h,
    };
}

fn finderRect(s: State, u: *ui.Ui, list: []const Detail) ui.Rect {
    const r = detailRow(s, u, list.len - 1);
    const w = u.measure(translated("Show in Finder"), button_text) + 4;
    return .{
        .x = r.x + r.w - w,
        .y = r.y,
        .w = w,
        .h = r.h,
    };
}

// Advanced: a fold at the details' foot, for local projects; the build of Publr it runs.

fn lastDetailBottom(s: State, u: *ui.Ui) f32 {
    var list: [5]Detail = undefined;
    const last = detailRow(s, u, details(s, &list).len - 1);
    return last.y + last.h;
}

fn advancedRect(s: State, u: *ui.Ui) ui.Rect {
    return .{
        .x = contentX(s) - 8,
        .y = lastDetailBottom(s, u) + 16,
        .w = contentWidth(s) + 16,
        .h = 32,
    };
}

/// The fold's first line, under its row.
fn advancedTop(s: State, u: *ui.Ui) f32 {
    const a = advancedRect(s, u);
    return a.y + a.h + 8;
}

/// The chosen build's path box, when the fold says one.
fn buildRect(s: State, u: *ui.Ui) ui.Rect {
    return .{
        .x = contentX(s),
        .y = advancedTop(s, u) + 24,
        .w = contentWidth(s),
        .h = 32,
    };
}

/// The fold's buttons: under the path when a build is chosen, else under the version.
fn buttonsTop(s: State, u: *ui.Ui) f32 {
    if (s.own_build.len > 0 or s.shared_build.len > 0) {
        const b = buildRect(s, u);
        return b.y + b.h + 12;
    }
    return advancedTop(s, u) + 30;
}

fn chooseBuildLabel() []const u8 {
    return translated("Choose build…");
}

fn chooseBuildRect(s: State, u: *ui.Ui) ui.Rect {
    return .{
        .x = contentX(s),
        .y = buttonsTop(s, u),
        .w = u.measure(chooseBuildLabel(), button_text) + 32,
        .h = 32,
    };
}

fn usePinRect(s: State, u: *ui.Ui, label: []const u8) ui.Rect {
    const choose = chooseBuildRect(s, u);
    return .{
        .x = choose.x + choose.w + 8,
        .y = choose.y,
        .w = u.measure(label, button_text) + 32,
        .h = 32,
    };
}

fn usePinLabel(s: State, buf: []u8) []const u8 {
    if (s.pin.len == 0) return translated("Use pinned version");
    return i18n.fill(buf, translated("Use Publr {version}"), .{ .version = s.pin });
}

/// Where the dashboard's last line ends: the details' foot, or the open fold's buttons.
fn dashboardBottom(s: State, u: *ui.Ui) f32 {
    if (s.folder.len == 0) return lastDetailBottom(s, u);
    if (!s.advanced) {
        const a = advancedRect(s, u);
        return a.y + a.h;
    }
    return buttonsTop(s, u) + 32;
}

/// How far the dashboard scrolls: to the last detail's foot.
pub fn maxScroll(s: State, u: *ui.Ui) f32 {
    var at_top = s;
    at_top.scroll = 0;
    return @max(0, dashboardBottom(at_top, u) + pad - s.height);
}

fn rareList(s: State, out: *[7]Rare) []const Rare {
    var n: usize = 0;
    // A self-hosted site is its owner's: Desktop lists it and opens it, nothing more; its
    // copy on this Mac, when there is one, shows in Finder and goes as a shared site's does.
    if (s.kind == .server) {
        out[n] = .copy_address;
        n += 1;
        if (s.folder.len > 0) {
            out[n] = .finder;
            out[n + 1] = .copy_path;
            n += 2;
        }
        out[n] = .sign_out;
        n += 1;
        if (s.folder.len > 0 and !moveRunning(s)) {
            out[n] = .remove;
            n += 1;
        }
        return out[0..n];
    }
    if (!moveRunning(s)) {
        out[n] = .rename;
        n += 1;
    }
    if (s.kind == .cloud and !moveRunning(s)) {
        out[n] = .clone;
        n += 1;
    }
    if (s.kind != .cloud) {
        out[n] = .finder;
        out[n + 1] = .copy_path;
        n += 2;
    }
    if (s.kind == .local and !moveRunning(s)) {
        out[n] = if (s.local_only) .make_compatible else .deploy;
        n += 1;
    }
    if (s.kind != .local) {
        out[n] = .dashboard;
        n += 1;
    }
    if (s.kind != .cloud) {
        out[n] = .remove;
        n += 1;
    }
    return out[0..n];
}

fn menuRect(s: State, count: usize) ui.Rect {
    const more = moreRect(s);
    const h = 2 * menu_pad + menu_item * @as(f32, @floatFromInt(count)) + 9;
    return .{
        .x = more.x + more.w - menu_width,
        .y = more.y + more.h + 6,
        .w = menu_width,
        .h = h,
    };
}

fn menuItemRect(s: State, list: []const Rare, k: usize) ui.Rect {
    const r = menuRect(s, list.len);
    const apart: f32 = if (list[k] == .remove) 9 else 0;
    return .{
        .x = r.x + menu_pad,
        .y = r.y + menu_pad + menu_item * @as(f32, @floatFromInt(k)) + apart,
        .w = r.w - 2 * menu_pad,
        .h = menu_item,
    };
}

pub fn hit(s: State, u: *ui.Ui, x: f64, y: f64) Target {
    if (y < s.top) return .none;
    if (s.menu_open) {
        var list: [7]Rare = undefined;
        const rare = rareList(s, &list);
        for (rare, 0..) |r, k| if (menuItemRect(s, rare, k).contains(x, y)) return .{ .rare = r };
        if (menuRect(s, rare.len).contains(x, y)) return .none;
        return .outside;
    }
    if (moreRect(s).contains(x, y)) return .more;
    if (adminRect(s, u).contains(x, y)) return .admin;
    if (siteRect(s, u).contains(x, y)) return .site;
    if (cloneShown(s) and !moveRunning(s) and cloneRect(s, u).contains(x, y)) {
        return if (s.kind == .server) .work else .clone;
    }
    if (addressRect(s, u).contains(x, y)) return .address;
    if (s.move) |m| switch (m.phase) {
        .ready => {
            if (doneAdminRect(s, u).contains(x, y)) return .admin;
            if (doneSiteRect(s, u).contains(x, y)) return .site;
        },
        .failed => if (retryRect(s, u).contains(x, y)) return .retry,
        else => {},
    } else if (s.callout != .none and s.callout != .failed) {
        if (calloutButton(s, u).contains(x, y)) return .callout;
    }
    if (cardsShown(s) == 0 and empty.hit(u, emptyAppsRect(s, u), emptyApps(s), x, y)) return .apps_admin;
    for (0..s.apps.len) |k| {
        if (appRenameRect(s, u, k).contains(x, y)) return .{ .rename_app = k };
        if (cardRect(s, k).contains(x, y)) return .{ .app = k };
    }
    if (s.tests) |tests| {
        if (tests.ready and tests.busy.len == 0) {
            for ([_]TestButton{ .run, .watch, .report }) |b| {
                if (testRect(s, u, b).contains(x, y)) return testTarget(b);
            }
        }
    }
    var list: [5]Detail = undefined;
    const shown = details(s, &list);
    if (s.folder.len > 0 and finderRect(s, u, shown).contains(x, y)) return .finder;
    if (s.folder.len > 0 and copyRect(s, u, shown).contains(x, y)) return .copy_path;
    if (s.folder.len == 0) return .none;
    if (advancedRect(s, u).contains(x, y)) return .advanced;
    if (!s.advanced) return .none;
    if (chooseBuildRect(s, u).contains(x, y)) return .choose_build;
    var buf: [64]u8 = undefined;
    if (s.own_build.len > 0 and usePinRect(s, u, usePinLabel(s, &buf)).contains(x, y)) return .use_pin;
    return .none;
}

pub fn draw(u: *ui.Ui, s: State, t: *const Theme) !void {
    const page: ui.Rect = .{
        .x = 0,
        .y = s.top,
        .w = s.width,
        .h = s.height - s.top,
    };
    try u.rect(page, t.bg, 0);
    try u.beginClip(page);
    try drawHead(u, s, t);
    if (s.move) |m| try drawMove(u, s, t, m) else if (s.callout != .none) try drawCallout(u, s, t);
    try drawApps(u, s, t);
    if (s.tests) |tests| try drawTests(u, s, t, tests);
    try drawDetails(u, s, t);
    if (s.menu_open) try drawMenu(u, s, t);
    try u.endClip();
}

/// A dot and the state in words.
fn statusLine(u: *ui.Ui, t: *const Theme, x: f32, y: f32, w: f32, s: State) !void {
    try u.rect(.{
        .x = x,
        .y = y + 7,
        .w = 6,
        .h = 6,
    }, if (s.changed) t.preview else if (s.running) t.running else t.stopped, 3);
    try u.text(.{
        .x = x + 12,
        .y = y,
        .w = w - 12,
        .h = 20,
    }, s.status, .{
        .size = 13,
        .color = t.text2,
    });
}

/// A site's picture, its top shown; a placeholder of the same size when there is none.
/// Rounded at the top by `radius`; at the bottom too unless `open_bottom` (a card's picture
/// running into the card's body).
fn picture(u: *ui.Ui, t: *const Theme, r: ui.Rect, key: ?[]const u8, radius: f32, open_bottom: bool) !void {
    // Drawn taller and cut at the picture's foot: rounded corners only where they show.
    const extra: f32 = if (open_bottom) radius else 0;
    try u.beginClip(r);
    try u.rect(.{
        .x = r.x,
        .y = r.y,
        .w = r.w,
        .h = r.h + extra,
    }, t.hover, radius);
    if (key) |k| {
        try u.image(.{
            .x = r.x,
            .y = r.y,
            .w = r.w,
            .h = @max(r.w * 0.75, r.h + extra),
        }, k, radius);
    }
    try u.endClip();
    if (key == null) try u.icon(centred(r, 22), icons.globe, t.text3);
}

// The dashboard.

fn drawHead(u: *ui.Ui, s: State, t: *const Theme) !void {
    const x = contentX(s);
    const site = if (cloneShown(s)) cloneRect(s, u) else siteRect(s, u);
    try u.text(.{
        .x = x,
        .y = headTop(s),
        .w = site.x - x - 16,
        .h = 40,
    }, s.name, .{
        .size = 30,
        .weight = 600,
        .color = t.text,
        .tracking = -0.7,
    });
    // A sync callout says the state at length; the line keeps the address.
    const address = addressRect(s, u);
    if (statusShown(s)) {
        try statusLine(u, t, x, headTop(s) + 44, u.measure(s.status, .{ .size = 13 }) + 14, s);
        try u.text(.{
            .x = address.x - 14,
            .y = address.y,
            .w = 10,
            .h = address.h,
        }, "\u{00b7}", .{
            .size = 13,
            .color = t.text3,
        });
    }
    const over = same(s.hover, .address);
    try u.text(address, hostOf(s.address), .{
        .size = 13,
        .color = if (over) t.text else t.text2,
    });
    if (over) try u.rect(.{
        .x = address.x,
        .y = address.y + address.h - 2,
        .w = address.w,
        .h = 1,
    }, t.text2, 0);

    if (cloneShown(s)) {
        const first = same(s.hover, .clone) or same(s.hover, .work);
        try secondary(u, t, site, cloneLabel(s), first);
    }
    try secondary(u, t, siteRect(s, u), siteLabel(s), same(s.hover, .site));
    const admin = adminRect(s, u);
    var fill = t.primary;
    if (same(s.hover, .admin)) fill.a = 0.86;
    try u.rect(admin, fill, 8);
    try u.text(admin, translated("Open admin"), .{
        .size = button_text.size,
        .weight = button_text.weight,
        .color = t.on_primary,
        .@"align" = .center,
    });
    const more = moreRect(s);
    try u.box(more, .{
        .fill = if (same(s.hover, .more) or s.menu_open) t.hover else t.bg,
        .border = t.input,
        .radius = 8,
    });
    try u.icon(centred(more, 16), icons.more, t.text);
}

fn secondary(u: *ui.Ui, t: *const Theme, r: ui.Rect, label: []const u8, hovered: bool) !void {
    try u.box(r, .{
        .fill = if (hovered) t.hover else t.bg,
        .border = t.input,
        .radius = 8,
    });
    try u.text(r, label, .{
        .size = button_text.size,
        .weight = button_text.weight,
        .color = t.text,
        .@"align" = .center,
    });
}

fn calloutLabel(c: Callout) []const u8 {
    return switch (c) {
        .unsent => translated("Send to Cloud"),
        .waiting => translated("Open review"),
        .local_only => translated("Convert to regular build"),
        .update_out => translated("Update"),
        .starting => translated("Keep stopped"),
        .failed, .none => "",
    };
}

fn calloutButton(s: State, u: *ui.Ui) ui.Rect {
    const r = calloutRect(s);
    const w = u.measure(calloutLabel(s.callout), button_text) + 32;
    return .{
        .x = r.x + r.w - 14 - w,
        .y = r.y + (r.h - 32) / 2,
        .w = w,
        .h = 32,
    };
}

/// The callout's ground and its icon in a box at `icon_y`; answers where its words start.
fn calloutBox(u: *ui.Ui, t: *const Theme, r: ui.Rect, icon_y: f32, glyph: []const u8, bad: bool) !f32 {
    try u.box(r, .{
        .fill = t.sidebar,
        .border = t.border,
        .radius = 10,
    });
    const icon_box: ui.Rect = .{
        .x = r.x + 16,
        .y = icon_y,
        .w = 32,
        .h = 32,
    };
    try u.box(icon_box, .{
        .fill = t.bg,
        .border = t.border,
        .radius = 8,
    });
    try u.icon(centred(icon_box, 16), glyph, if (bad) t.danger else t.text);
    return icon_box.x + icon_box.w + 14;
}

fn drawCallout(u: *ui.Ui, s: State, t: *const Theme) !void {
    const r = calloutRect(s);
    const glyph = switch (s.callout) {
        .unsent => icons.upload,
        .waiting => icons.branch,
        .local_only => icons.alert_triangle,
        .update_out => icons.sync,
        .starting => icons.loader,
        .failed, .none => icons.alert_triangle,
    };
    const text_x = try calloutBox(u, t, r, r.y + (r.h - 32) / 2, glyph, s.callout == .failed);
    const title = switch (s.callout) {
        .unsent => translated("Changes not on Cloud"),
        .waiting => translated("Waiting for review"),
        .local_only, .update_out => s.callout_title,
        .starting => translated("Starting the site\u{2026}"),
        .failed, .none => if (s.failed_why.len > 0) s.failed_why else if (s.kind == .server)
            translated("Can\u{2019}t reach the site")
        else
            translated("Can\u{2019}t reach Cloud"),
    };
    const text_w = (if (s.callout == .failed) r.x + r.w else calloutButton(s, u).x) - text_x - 16;
    try u.text(.{
        .x = text_x,
        .y = r.y + (r.h - 20) / 2,
        .w = text_w,
        .h = 20,
    }, title, .{
        .size = 13,
        .weight = 600,
        .color = t.text,
    });
    if (s.callout == .failed) return;
    try secondary(u, t, calloutButton(s, u), calloutLabel(s.callout), same(s.hover, .callout));
}

/// A move in the callout's place. Going on: the step in words, its bytes and the time, a bar,
/// and every step in a row (those done ticked). Done: Open admin and View site. Stopped: the
/// command's own last words and Try again.
fn drawMove(u: *ui.Ui, s: State, t: *const Theme, m: moving.State) !void {
    const r = calloutRect(s);
    var time_buf: [32]u8 = undefined;
    var bytes_buf: [160]u8 = undefined;
    if (!m.running()) {
        const done = m.phase == .ready;
        const glyph = if (done) icons.check else icons.alert_triangle;
        const text_x = try calloutBox(u, t, r, r.y + (r.h - 32) / 2, glyph, !done);
        const buttons_x = if (done) doneSiteRect(s, u).x else retryRect(s, u).x;
        const title = if (done)
            moving.words(m.direction, .ready)
        else if (m.problem.len > 0) m.problem else moving.words(m.direction, .failed);
        try u.text(.{
            .x = text_x,
            .y = r.y + (r.h - 20) / 2,
            .w = buttons_x - text_x - 16,
            .h = 20,
        }, title, .{
            .size = 13,
            .weight = 600,
            .color = t.text,
        });
        if (!done) return secondary(u, t, retryRect(s, u), translated("Try again"), same(s.hover, .retry));
        try secondary(u, t, doneSiteRect(s, u), siteLabel(s), same(s.hover, .site));
        const admin = doneAdminRect(s, u);
        var fill = t.primary;
        if (same(s.hover, .admin)) fill.a = 0.86;
        try u.rect(admin, fill, 8);
        return u.text(admin, translated("Open admin"), .{
            .size = button_text.size,
            .weight = button_text.weight,
            .color = t.on_primary,
            .@"align" = .center,
        });
    }
    const text_x = try calloutBox(u, t, r, r.y + 16, if (m.direction == .up) icons.upload else icons.arrow_down, false);
    const right = r.x + r.w - 16;
    const seconds = m.elapsed_ms / 1000;
    const time = std.fmt.bufPrint(&time_buf, "{d}:{d:0>2}", .{ seconds / 60, seconds % 60 }) catch "";
    try u.text(.{
        .x = text_x,
        .y = r.y + 16,
        .w = right - text_x,
        .h = 20,
    }, time, .{
        .size = 13,
        .color = t.text2,
        .@"align" = .right,
    });
    try u.text(.{
        .x = text_x,
        .y = r.y + 16,
        .w = right - text_x - 60,
        .h = 20,
    }, moving.words(m.direction, m.phase), .{
        .size = 13,
        .weight = 600,
        .color = t.text,
    });
    try u.text(.{
        .x = text_x,
        .y = r.y + 36,
        .w = right - text_x,
        .h = 18,
    }, bytesWords(&bytes_buf, m), .{
        .size = 12,
        .color = t.text2,
    });
    // The bar: how much of the step is done, when the command counts it.
    const track: ui.Rect = .{
        .x = text_x,
        .y = r.y + 64,
        .w = right - text_x,
        .h = 6,
    };
    try u.rect(track, t.hover, 3);
    if (m.total_bytes > 0) {
        const part = @min(1, @as(f32, @floatFromInt(m.done_bytes)) / @as(f32, @floatFromInt(m.total_bytes)));
        if (part > 0) try u.rect(.{
            .x = track.x,
            .y = track.y,
            .w = @max(track.h, track.w * part),
            .h = track.h,
        }, t.text, 3);
    }
    var list: [5]moving.Phase = undefined;
    const steps = moving.steps(m.direction, m.update_first, &list);
    const now = std.mem.indexOfScalar(moving.Phase, steps, m.phase) orelse 0;
    var x = text_x;
    try u.beginClip(r);
    for (steps, 0..) |step, k| {
        const label = moving.words(m.direction, step);
        const style: ui.TextStyle = .{
            .size = 12,
            .weight = if (k == now) 600 else 400,
        };
        const color = if (k < now) t.text2 else if (k == now) t.text else t.text3;
        const line_y = r.y + 84;
        if (k < now) {
            try u.icon(.{
                .x = x,
                .y = line_y + 3,
                .w = 12,
                .h = 12,
            }, icons.check, t.running);
        } else {
            try u.rect(.{
                .x = x + 3,
                .y = line_y + 6,
                .w = 6,
                .h = 6,
            }, color, 3);
        }
        const w = u.measure(label, style);
        try u.text(.{
            .x = x + 18,
            .y = line_y,
            .w = w + 4,
            .h = 18,
        }, label, .{
            .size = style.size,
            .weight = style.weight,
            .color = color,
        });
        x += 18 + w + 20;
    }
    try u.endClip();
}

/// The step's bytes as people read them, in `buf`: "12.5 of 40.1 MB", or a share while it is
/// packed on its server (counted in ten-thousandths); nothing when the step counts none.
fn bytesWords(buf: *[160]u8, m: moving.State) []const u8 {
    if (m.total_bytes == 0) return "";
    if (m.direction == .down and m.phase == .packing) {
        return std.fmt.bufPrint(buf, "{d}%", .{m.done_bytes * 100 / m.total_bytes}) catch "";
    }
    const mb = 1024.0 * 1024.0;
    var done: [32]u8 = undefined;
    var total: [32]u8 = undefined;
    return i18n.fill(buf, translated("{done} of {total} MB"), .{
        .done = std.fmt.bufPrint(&done, "{d:.1}", .{@as(f64, @floatFromInt(m.done_bytes)) / mb}) catch "",
        .total = std.fmt.bufPrint(&total, "{d:.1}", .{@as(f64, @floatFromInt(m.total_bytes)) / mb}) catch "",
    });
}

/// A section's title with its count, and the line above it.
fn sectionHead(u: *ui.Ui, s: State, t: *const Theme, y: f32, title: []const u8, count: ?usize) !void {
    const x = contentX(s);
    try u.rect(.{
        .x = x,
        .y = y,
        .w = contentWidth(s),
        .h = 1,
    }, t.border, 0);
    const style: ui.TextStyle = .{
        .size = 16,
        .weight = 600,
        .color = t.text,
    };
    try u.text(.{
        .x = x,
        .y = y + 18,
        .w = contentWidth(s),
        .h = 24,
    }, title, style);
    const n = count orelse return;
    var buf: [16]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{d}", .{n}) catch return;
    const badge: ui.Rect = .{
        .x = x + u.measure(title, style) + 10,
        .y = y + 20,
        .w = u.measure(text, .{ .size = 12 }) + 12,
        .h = 20,
    };
    try u.box(badge, .{
        .border = t.border,
        .radius = 6,
    });
    try u.text(badge, text, .{
        .size = 12,
        .color = t.text2,
        .@"align" = .center,
    });
}

fn drawApps(u: *ui.Ui, s: State, t: *const Theme) !void {
    // The count shows once the apps are known; none read says nothing of how many.
    const known = !s.apps_unread;
    try sectionHead(u, s, t, appsTop(s), translated("Apps"), if (known and !s.apps_loading) s.apps.len else null);
    if (s.apps_loading) {
        for (0..loading_cards) |k| try loadingCard(u, s, t, k);
        return;
    }
    if (s.apps.len == 0) return empty.draw(u, t, emptyAppsRect(s, u), emptyApps(s));
    for (s.apps, 0..) |app, k| try appCard(u, s, t, app, k);
}

/// A card's shape while the apps load: the picture's place and two grey bars.
fn loadingCard(u: *ui.Ui, s: State, t: *const Theme, k: usize) !void {
    const r = cardRect(s, k);
    const radius: f32 = 12;
    try u.rect(r, t.bg, radius);
    const thumb_h = r.w * card_thumb_ratio;
    try picture(u, t, .{
        .x = r.x,
        .y = r.y,
        .w = r.w,
        .h = thumb_h,
    }, null, radius, true);
    try u.rect(.{
        .x = r.x + 18,
        .y = r.y + thumb_h + 20,
        .w = r.w * 0.4,
        .h = 12,
    }, t.hover, 4);
    try u.rect(.{
        .x = r.x + 18,
        .y = r.y + thumb_h + 46,
        .w = r.w * 0.25,
        .h = 10,
    }, t.hover, 4);
    try u.box(r, .{
        .border = t.border,
        .radius = radius,
    });
}

/// An app's card: its picture, its name and the way in, its address in the foot; the edge
/// drawn last, over all of it, so its corners stay round.
fn appCard(u: *ui.Ui, s: State, t: *const Theme, app: App, k: usize) !void {
    const r = cardRect(s, k);
    const radius: f32 = 12;
    const hovered = same(s.hover, .{ .app = k });
    try u.rect(r, t.bg, radius);
    const thumb_h = r.w * card_thumb_ratio;
    try picture(u, t, .{
        .x = r.x,
        .y = r.y,
        .w = r.w,
        .h = thumb_h,
    }, thumbOf(s, k), radius, true);
    try u.rect(.{
        .x = r.x + 1,
        .y = r.y + thumb_h,
        .w = r.w - 2,
        .h = 1,
    }, t.border, 0);
    try u.text(.{
        .x = r.x + 18,
        .y = r.y + thumb_h + 16,
        .w = r.w - 36,
        .h = 22,
    }, app.label, .{
        .size = 15,
        .weight = 600,
        .color = t.text,
    });
    try u.text(.{
        .x = r.x + 18,
        .y = r.y + thumb_h + 42,
        .w = r.w - 36,
        .h = 18,
    }, translated("Open app"), .{
        .size = 12,
        .color = if (hovered) t.text else t.text2,
    });
    try u.icon(.{
        .x = r.x + r.w - 32,
        .y = r.y + thumb_h + 44,
        .w = 14,
        .h = 14,
    }, icons.arrow_up_right, if (hovered) t.text else t.text2);

    // The foot: square where it meets the body, rounded with the card below.
    const foot: ui.Rect = .{
        .x = r.x,
        .y = r.y + r.h - card_foot,
        .w = r.w,
        .h = card_foot,
    };
    try u.rect(foot, t.sidebar, radius);
    try u.rect(.{
        .x = foot.x,
        .y = foot.y,
        .w = foot.w,
        .h = radius,
    }, t.sidebar, 0);
    try u.rect(.{
        .x = r.x + 1,
        .y = foot.y,
        .w = r.w - 2,
        .h = 1,
    }, t.border, 0);
    try u.text(.{
        .x = foot.x + 18,
        .y = foot.y,
        .w = foot.w - 36,
        .h = foot.h,
    }, app.mount, .{
        .size = 12,
        .color = t.text2,
    });
    try u.text(appRenameRect(s, u, k), translated("Rename"), .{
        .size = foot_text.size,
        .color = if (same(s.hover, .{ .rename_app = k })) t.text else t.text2,
        .@"align" = .center,
    });
    try u.box(r, .{
        .border = if (hovered) t.input else t.border,
        .radius = radius,
    });
}

fn drawDetails(u: *ui.Ui, s: State, t: *const Theme) !void {
    try sectionHead(u, s, t, detailsTop(s, u), translated("Project details"), null);
    var list: [5]Detail = undefined;
    const shown = details(s, &list);
    const buttons_room = @max(240, u.measure(copyLabel(), button_text) + u.measure(translated("Show in Finder"), button_text) + 48);
    for (shown, 0..) |d, k| {
        const r = detailRow(s, u, k);
        try u.rect(.{
            .x = r.x,
            .y = r.y,
            .w = r.w,
            .h = 1,
        }, t.border, 0);
        try u.text(.{
            .x = r.x,
            .y = r.y,
            .w = 200,
            .h = r.h,
        }, d.label, .{
            .size = 13,
            .color = t.text2,
        });
        try u.text(.{
            .x = r.x + 220,
            .y = r.y,
            // Room for the row's text buttons: Copy path, Show in Finder.
            .w = r.w - 220 - buttons_room,
            .h = r.h,
        }, d.value, .{
            .size = 13,
            .color = t.text,
        });
    }
    if (s.folder.len == 0) return;
    const f = finderRect(s, u, shown);
    try u.text(f, translated("Show in Finder"), .{
        .size = button_text.size,
        .weight = button_text.weight,
        .color = if (same(s.hover, .finder)) t.text else t.text2,
        .@"align" = .right,
    });
    try u.text(copyRect(s, u, shown), if (s.copied) copiedLabel() else copyLabel(), .{
        .size = button_text.size,
        .weight = button_text.weight,
        .color = if (s.copied) t.running else if (same(s.hover, .copy_path)) t.text else t.text2,
        .@"align" = .right,
    });
    try drawAdvanced(u, s, t);
}

/// The site's tests: the last run in words, the first that failed, and Run, Watch, Open report;
/// each the `publr test` command, run in the site's folder.
fn drawTests(u: *ui.Ui, s: State, t: *const Theme, tests: Tests) !void {
    const top = testsTop(s, u);
    try sectionHead(u, s, t, top, translated("Tests"), null);
    const x = contentX(s);
    const y = top + 56;
    // The words keep clear of the buttons.
    const room = @max(120, testRect(s, u, .report).x - x - 16);
    try u.text(.{
        .x = x,
        .y = y,
        .w = room,
        .h = row_height,
    }, if (tests.busy.len > 0) tests.busy else tests.said, .{
        .size = 13,
        .color = if (tests.busy.len > 0) t.text2 else t.text,
    });
    if (tests.failed.len > 0) try u.text(.{
        .x = x,
        .y = y + row_height - 14,
        .w = room,
        .h = 22,
    }, tests.failed, .{
        .size = 13,
        .color = t.danger,
    });
    if (!tests.ready or tests.busy.len > 0) return;
    for ([_]TestButton{ .run, .watch, .report }) |b| {
        try outlined(u, t, testRect(s, u, b), testLabel(b), same(s.hover, testTarget(b)));
    }
}

/// Advanced, folded by default: the version of Publr the project runs, or the build chosen
/// instead, and how to change it.
fn drawAdvanced(u: *ui.Ui, s: State, t: *const Theme) !void {
    const a = advancedRect(s, u);
    if (same(s.hover, .advanced)) try u.rect(a, t.hover, 8);
    try u.icon(.{
        .x = a.x + 8,
        .y = a.y + (a.h - 16) / 2,
        .w = 16,
        .h = 16,
    }, if (s.advanced) icons.chevron_down else icons.chevron_right, t.text2);
    try u.text(.{
        .x = a.x + 32,
        .y = a.y,
        .w = a.w - 40,
        .h = a.h,
    }, translated("Advanced"), .{
        .size = 13,
        .weight = 600,
        .color = t.text,
    });
    if (!s.advanced) return;

    const x = contentX(s);
    const w = contentWidth(s);
    const line: ui.Rect = .{
        .x = x,
        .y = advancedTop(s, u),
        .w = w,
        .h = 20,
    };
    var vb: [64]u8 = undefined;
    const build = if (s.own_build.len > 0) s.own_build else s.shared_build;
    if (build.len > 0) {
        try u.text(line, if (s.own_build.len > 0) translated("Build:") else translated("Build (all projects):"), .{
            .size = 13,
            .color = t.text,
        });
        const b = buildRect(s, u);
        try u.box(b, .{
            .fill = t.hover,
            .radius = 8,
        });
        try u.text(.{
            .x = b.x + 10,
            .y = b.y,
            .w = b.w - 20,
            .h = b.h,
        }, build, .{
            .size = 13,
            .color = t.text,
        });
    } else {
        const said = if (s.pin.len > 0) std.fmt.bufPrint(&vb, "Publr {s}", .{s.pin}) catch "Publr" else "Publr";
        try u.text(line, said, .{
            .size = 13,
            .color = t.text,
        });
    }
    try outlined(u, t, chooseBuildRect(s, u), chooseBuildLabel(), same(s.hover, .choose_build));
    if (s.own_build.len > 0) {
        var pb: [64]u8 = undefined;
        const label = usePinLabel(s, &pb);
        try outlined(u, t, usePinRect(s, u, label), label, same(s.hover, .use_pin));
    }
}

fn outlined(u: *ui.Ui, t: *const Theme, r: ui.Rect, label: []const u8, hovered: bool) !void {
    try u.box(r, .{
        .fill = if (hovered) t.hover else t.bg,
        .border = t.input,
        .radius = 8,
    });
    try u.text(r, label, .{
        .size = button_text.size,
        .weight = button_text.weight,
        .color = t.text,
        .@"align" = .center,
    });
}

fn drawMenu(u: *ui.Ui, s: State, t: *const Theme) !void {
    var list: [7]Rare = undefined;
    const rare = rareList(s, &list);
    const r = menuRect(s, rare.len);
    try u.box(r, .{
        .fill = t.bg,
        .border = t.border,
        .radius = 10,
        .shadow = .{
            .color = t.shadow,
            .y = 8,
            .blur = 24,
        },
    });
    for (rare, 0..) |item, k| {
        const ir = menuItemRect(s, rare, k);
        if (item == .remove) try u.rect(.{
            .x = r.x + 1,
            .y = ir.y - 5,
            .w = r.w - 2,
            .h = 1,
        }, t.border, 0);
        if (same(s.hover, .{ .rare = item })) try u.rect(ir, t.selected, 6);
        const color = if (item == .remove) t.danger else t.text;
        try u.icon(.{
            .x = ir.x + 10,
            .y = ir.y + (ir.h - 15) / 2,
            .w = 15,
            .h = 15,
        }, item.icon(), color);
        try u.text(.{
            .x = ir.x + 34,
            .y = ir.y,
            .w = ir.w - 44,
            .h = ir.h,
        }, item.label(), .{
            .size = 13,
            .color = color,
        });
    }
}

fn hostOf(address: []const u8) []const u8 {
    const after = if (std.mem.indexOf(u8, address, "://")) |i| address[i + 3 ..] else address;
    return std.mem.trimEnd(u8, after, "/");
}

/// The project's apps from its folder: each `apps/<name>/app.zon`'s label and mount, its
/// address made from `base` (the project's address). Allocated in `arena`.
pub fn readApps(io: std.Io, arena: std.mem.Allocator, folder: []const u8, base: []const u8) []const App {
    var list: std.ArrayList(App) = .empty;
    const apps_dir = std.fs.path.join(arena, &.{ folder, "apps" }) catch return &.{};
    var dir = std.Io.Dir.cwd().openDir(io, apps_dir, .{ .iterate = true }) catch return &.{};
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .directory or entry.name[0] == '.') continue;
        const zon_path = std.fs.path.join(arena, &.{ apps_dir, entry.name, "app.zon" }) catch continue;
        const text = std.Io.Dir.cwd().readFileAlloc(io, zon_path, arena, .limited(64 << 10)) catch continue;
        const name = arena.dupe(u8, entry.name) catch continue;
        list.append(arena, appOf(arena, name, text, base)) catch return list.items;
    }
    sortApps(list.items);
    return list.items;
}

/// An app as its `app.zon` (`text`) in `folder` says, on a project at `base`.
pub fn appOf(arena: std.mem.Allocator, folder: []const u8, text: []const u8, base: []const u8) App {
    const Named = struct {
        name: []const u8 = "",
        label: []const u8 = "",
    };
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const source = arena.dupeSentinel(u8, text, 0) catch "";
    const named: Named = std.zon.parse.fromSlice(Named, .{
        .gpa = arena,
        .arena = arena,
        .source = source,
        .diagnostics = &diagnostics,
        .ignore_unknown_fields = true,
    }) catch .{};
    const name = if (named.name.len > 0) named.name else folder;
    return .{
        .name = name,
        .label = if (named.label.len > 0) named.label else name,
        .address = addressOf(arena, base, text),
        .mount = mountOf(arena, text),
    };
}

/// By mount: the root app first.
pub fn sortApps(apps: []App) void {
    std.mem.sort(App, apps, {}, struct {
        fn before(_: void, a: App, b: App) bool {
            return std.mem.lessThan(u8, a.mount, b.mount);
        }
    }.before);
}

/// A string field's value in a `.zon` text (`.path = "/shop"`), as written.
fn field(text: []const u8, name: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, text, name) orelse return null;
    const open = std.mem.indexOfScalarPos(u8, text, at + name.len, '"') orelse return null;
    const close = std.mem.indexOfScalarPos(u8, text, open + 1, '"') orelse return null;
    return text[open + 1 .. close];
}

/// An app's mount as people read it: its path, or its subdomain with a dot.
fn mountOf(arena: std.mem.Allocator, text: []const u8) []const u8 {
    const mount = std.mem.indexOf(u8, text, ".mount") orelse return "/";
    const rest = text[mount..];
    if (std.mem.indexOf(u8, rest, ".subdomain")) |_| {
        const sub = field(rest, ".subdomain") orelse return "/";
        return std.fmt.allocPrint(arena, "{s}.", .{sub}) catch "/";
    }
    return field(rest, ".path") orelse "/";
}

/// An app's address: the project's with its mount's path, or its subdomain before the host.
fn addressOf(arena: std.mem.Allocator, base: []const u8, text: []const u8) []const u8 {
    if (base.len == 0) return "";
    const trimmed = std.mem.trimEnd(u8, base, "/");
    const mount = std.mem.indexOf(u8, text, ".mount") orelse return trimmed;
    const rest = text[mount..];
    if (std.mem.indexOf(u8, rest, ".subdomain")) |_| {
        const sub = field(rest, ".subdomain") orelse return trimmed;
        const scheme_end = (std.mem.indexOf(u8, trimmed, "://") orelse return trimmed) + 3;
        return std.fmt.allocPrint(arena, "{s}{s}.{s}", .{ trimmed[0..scheme_end], sub, trimmed[scheme_end..] }) catch trimmed;
    }
    const path = field(rest, ".path") orelse return trimmed;
    if (std.mem.eql(u8, path, "/")) return trimmed;
    return std.fmt.allocPrint(arena, "{s}{s}", .{ trimmed, path }) catch trimmed;
}

test "an app's address and mount come from its app.zon" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = "https://shop.publr.app";
    try std.testing.expectEqualStrings(base, addressOf(a, base, ".{ .mount = .{ .path = \"/\" } }"));
    try std.testing.expectEqualStrings("https://shop.publr.app/blog", addressOf(a, base, ".{ .mount = .{ .path = \"/blog\" } }"));
    try std.testing.expectEqualStrings("https://docs.shop.publr.app", addressOf(a, base, ".{ .mount = .{ .subdomain = \"docs\" } }"));
    try std.testing.expectEqualStrings("/blog", mountOf(a, ".{ .mount = .{ .path = \"/blog\" } }"));
    try std.testing.expectEqualStrings("docs.", mountOf(a, ".{ .mount = .{ .subdomain = \"docs\" } }"));
    // Its own name, not its folder's, and the label as it reads, quotes and all.
    const app = appOf(a, "shop-app", ".{ .name = \"site\", .label = \"Ada's \\\"Sklep\\\"\", .mount = .{ .path = \"/\" } }", base);
    try std.testing.expectEqualStrings("site", app.name);
    try std.testing.expectEqualStrings("Ada's \"Sklep\"", app.label);
    try std.testing.expectEqualStrings("shop-app", appOf(a, "shop-app", "", base).label);
}
