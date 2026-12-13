//! `publr://` links, which macOS hands to Desktop, whether it runs or not:
//! - the admin's Build page asking for an AI tool to start in a project on this Mac,
//!   `publr://build?site=<admin origin>&tool=<claude|codex|cursor>&prompt=<words>`;
//! - the command (`publr desktop`, `open`, `new`) opening a site's tab,
//!   `publr://open?folder=<absolute path>[&starting=1]`, `starting` when the command is
//!   starting the site itself.

const std = @import("std");
const ai_tools = @import("ai_tools.zig");

/// The longest prompt a link may carry, decoded.
pub const prompt_max = 64 * 1024;

pub const Build = struct {
    /// The admin's origin (`http://admin.shop.localhost`), without a path.
    site: []const u8,
    tool: ai_tools.Tool,
    /// The person's words and Publr's instructions for the tool.
    prompt: []const u8,
};

pub const Open = struct {
    /// The site's folder on this Mac, absolute, without a trailing `/`.
    folder: []const u8,
    /// The command is starting the site (`publr new`): its tab waits for it, Desktop does
    /// not start it as well.
    starting: bool,
};

pub const Link = union(enum) {
    build: Build,
    open: Open,
};

/// The link `url`, its values decoded in `a`; null when it is not one Desktop takes.
pub fn parse(a: std.mem.Allocator, url: []const u8) ?Link {
    const rest = stripPrefix(url, "publr://") orelse return null;
    const q = std.mem.indexOfScalar(u8, rest, '?') orelse return null;
    const what = std.mem.trimEnd(u8, rest[0..q], "/");
    if (std.mem.eql(u8, what, "open")) return parseOpen(a, rest[q + 1 ..]);
    if (!std.mem.eql(u8, what, "build")) return null;

    var site: ?[]const u8 = null;
    var tool: ?ai_tools.Tool = null;
    var prompt: ?[]const u8 = null;
    var it = std.mem.tokenizeScalar(u8, rest[q + 1 ..], '&');
    while (it.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const value = decoded(a, pair[eq + 1 ..]) orelse return null;
        const key = pair[0..eq];
        if (std.mem.eql(u8, key, "site")) site = value;
        if (std.mem.eql(u8, key, "prompt")) prompt = value;
        if (std.mem.eql(u8, key, "tool")) tool = toolNamed(value);
    }
    const origin = originOf(site orelse return null) orelse return null;
    const words = std.mem.trim(u8, prompt orelse return null, " \t\r\n");
    if (words.len == 0 or words.len > prompt_max) return null;
    return .{
        .build = .{
            .site = origin,
            .tool = tool orelse return null,
            .prompt = words,
        },
    };
}

fn parseOpen(a: std.mem.Allocator, query: []const u8) ?Link {
    var folder: ?[]const u8 = null;
    var starting = false;
    var it = std.mem.tokenizeScalar(u8, query, '&');
    while (it.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const value = decoded(a, pair[eq + 1 ..]) orelse return null;
        const key = pair[0..eq];
        if (std.mem.eql(u8, key, "folder")) folder = value;
        if (std.mem.eql(u8, key, "starting")) starting = std.mem.eql(u8, value, "1");
    }
    const path = folder orelse return null;
    if (path.len < 2 or path[0] != '/' or std.mem.indexOfScalar(u8, path, 0) != null) return null;
    return .{
        .open = .{
            .folder = std.mem.trimEnd(u8, path, "/"),
            .starting = starting,
        },
    };
}

fn toolNamed(name: []const u8) ?ai_tools.Tool {
    if (std.mem.eql(u8, name, "claude")) return .claude;
    if (std.mem.eql(u8, name, "codex")) return .codex;
    if (std.mem.eql(u8, name, "cursor")) return .cursor;
    return null;
}

fn stripPrefix(text: []const u8, prefix: []const u8) ?[]const u8 {
    if (!std.ascii.startsWithIgnoreCase(text, prefix)) return null;
    return text[prefix.len..];
}

/// `http(s)://host[:port]`, lowercase, any path cut; null when it is not one.
pub fn originOf(address: []const u8) ?[]const u8 {
    const scheme_end = std.mem.indexOf(u8, address, "://") orelse return null;
    const scheme = address[0..scheme_end];
    if (!std.ascii.eqlIgnoreCase(scheme, "http") and !std.ascii.eqlIgnoreCase(scheme, "https")) return null;
    const after = address[scheme_end + 3 ..];
    const end = std.mem.indexOfAny(u8, after, "/?#") orelse after.len;
    if (end == 0) return null;
    return address[0 .. scheme_end + 3 + end];
}

/// The host of an origin, without its port.
pub fn hostOf(origin: []const u8) []const u8 {
    const after = if (std.mem.indexOf(u8, origin, "://")) |i| origin[i + 3 ..] else origin;
    const end = std.mem.indexOfAny(u8, after, ":/") orelse after.len;
    return after[0..end];
}

/// Whether two hosts are one Cloud project's, its site or its admin: the first label up to
/// `--` and the domain after it agree (`shop-k3v9q2.publr.app`,
/// `shop-k3v9q2--admin.publr.app`). `shop.a.com` and `shop.b.com` are two sites.
pub fn sameProject(a: []const u8, b: []const u8) bool {
    const dot_a = std.mem.indexOfScalar(u8, a, '.') orelse return false;
    const dot_b = std.mem.indexOfScalar(u8, b, '.') orelse return false;
    return std.ascii.eqlIgnoreCase(a[dot_a..], b[dot_b..]) and
        std.ascii.eqlIgnoreCase(slugOf(a[0..dot_a]), slugOf(b[0..dot_b]));
}

fn slugOf(label: []const u8) []const u8 {
    return label[0 .. std.mem.indexOf(u8, label, "--") orelse label.len];
}

/// Whether `admin` (`host[:port]`) is the admin of the site at `site` (`host[:port]`): the
/// site's name with `admin.` in front, on the same port (`admin.shop.localhost` of
/// `shop.localhost`).
pub fn adminOf(site: []const u8, admin: []const u8) bool {
    const prefix = "admin.";
    return site.len > 0 and admin.len == site.len + prefix.len and
        std.ascii.startsWithIgnoreCase(admin, prefix) and std.ascii.eqlIgnoreCase(admin[prefix.len..], site);
}

/// The same for a site named under `.localhost`, ports left out of both: the name alone says
/// which site it is, also when its admin was opened at the server's own port.
pub fn adminOfNamed(site: []const u8, admin: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(site, ".localhost") and adminOf(site, admin);
}

/// A host of this Mac: `localhost`, `127.0.0.1`, or a name under `.localhost`.
pub fn local(host: []const u8) bool {
    return std.ascii.eqlIgnoreCase(host, "localhost") or std.mem.eql(u8, host, "127.0.0.1") or
        std.ascii.endsWithIgnoreCase(host, ".localhost");
}

/// Percent-decoding, `+` as a space; null when it is not valid.
fn decoded(a: std.mem.Allocator, text: []const u8) ?[]const u8 {
    const out = a.alloc(u8, text.len) catch return null;
    var n: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const ch = text[i];
        if (ch == '+') {
            out[n] = ' ';
        } else if (ch == '%') {
            if (i + 2 >= text.len) return null;
            out[n] = std.fmt.parseInt(u8, text[i + 1 .. i + 3], 16) catch return null;
            i += 2;
        } else {
            out[n] = ch;
        }
        n += 1;
    }
    return out[0..n];
}

test "a Build link" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const link = parse(arena.allocator(), "publr://build?site=http%3A%2F%2Fadmin.shop.localhost&tool=claude&prompt=make+a+shop%20for+%C5%BC").?;
    try std.testing.expectEqualStrings("http://admin.shop.localhost", link.build.site);
    try std.testing.expectEqual(ai_tools.Tool.claude, link.build.tool);
    try std.testing.expectEqualStrings("make a shop for \u{17C}", link.build.prompt);
    try std.testing.expect(adminOf("shop.localhost", "admin.shop.localhost"));
    try std.testing.expect(adminOf("shop.example.com:8300", "admin.shop.example.com:8300"));
    try std.testing.expect(sameProject("shop-k3v9q2.publr.app", "shop-k3v9q2--admin.publr.app"));
    try std.testing.expect(!sameProject("shop.a.com", "shop.b.com"));
    try std.testing.expect(!sameProject("shop-k3v9q2.publr.app", "shop-z1.publr.app"));
    try std.testing.expect(adminOf("shop.localhost:8103", "admin.shop.localhost:8103"));
    try std.testing.expect(!adminOf("shop.localhost", "admin.shop-2.localhost"));
    try std.testing.expect(!adminOf("shop.localhost:8103", "admin.shop.localhost"));
    try std.testing.expect(local(hostOf(link.build.site)));
}

test "a local admin at its server's own port" {
    const admin = hostOf("http://admin.shop.localhost:8100");
    try std.testing.expect(adminOfNamed(hostOf("http://shop.localhost"), admin));
    try std.testing.expect(!adminOfNamed(hostOf("http://bakery.localhost"), admin));
    // `localhost` is many sites, told apart by their ports only.
    try std.testing.expect(!adminOfNamed("localhost", "admin.localhost"));
}

test "an Open link" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = parse(a, "publr://open?folder=%2FUsers%2Fme%2FPublr%2Fbakery%2F").?;
    try std.testing.expectEqualStrings("/Users/me/Publr/bakery", plain.open.folder);
    try std.testing.expect(!plain.open.starting);
    const made = parse(a, "publr://open?folder=/Users/me/My+Sites/shop&starting=1").?;
    try std.testing.expectEqualStrings("/Users/me/My Sites/shop", made.open.folder);
    try std.testing.expect(made.open.starting);
    try std.testing.expect(parse(a, "publr://open?folder=bakery") == null);
    try std.testing.expect(parse(a, "publr://open?folder=%2F") == null);
    try std.testing.expect(parse(a, "publr://open?starting=1") == null);
}

test "links Desktop does not take" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expect(parse(a, "publr://build?site=http://x&tool=vim&prompt=hi") == null);
    try std.testing.expect(parse(a, "publr://build?site=file:///etc&tool=claude&prompt=hi") == null);
    try std.testing.expect(parse(a, "publr://build?site=http://x&tool=claude&prompt=%20") == null);
    try std.testing.expect(parse(a, "publr://build?site=http://x&tool=claude&prompt=%2") == null);
    try std.testing.expect(parse(a, "publr://other?site=http://x&tool=claude&prompt=hi") == null);
    try std.testing.expect(parse(a, "https://build?site=http://x&tool=claude&prompt=hi") == null);
}
