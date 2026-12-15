//! A prompt handed to the person's AI tool, working in a project's folder: what the welcome's
//! "What do you want to build?" does once the project is made. Claude Code and Codex start in
//! Terminal, in the folder, with the prompt as their first message; Cursor opens the folder,
//! then its prompt link asks the person to send it.

const std = @import("std");
const platform = @import("platform");
const ai_tools = @import("ai_tools.zig");
const terminals = @import("terminals.zig");

/// The tools a prompt can be handed to, in the order the welcome offers them.
pub const tools = [_]ai_tools.Tool{ .claude, .codex, .cursor };

/// Cursor opens the folder first; its prompt link waits this long, so it lands in that window.
const cursor_wait_ms: u64 = 2500;

/// Hands `prompt` to `tool` in `folder`. `command` is the tool's command (Claude Code, Codex),
/// its full path; empty for Cursor. False when it could not be started.
pub fn start(
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    terminal: terminals.Terminal,
    tool: ai_tools.Tool,
    command: []const u8,
    folder: []const u8,
    prompt: []const u8,
) bool {
    std.debug.assert(folder.len > 0);
    std.debug.assert(prompt.len > 0);

    return switch (tool) {
        .claude, .codex => inTerminal(gpa, io, env, terminal, command, folder, prompt) catch |e| {
            std.debug.print("desktop: handoff {t}: {t}\n", .{ tool, e });
            return false;
        },
        .cursor => inCursor(gpa, io, folder, prompt) catch |e| {
            std.debug.print("desktop: handoff cursor: {t}\n", .{e});
            return false;
        },
        .vscode, .gemini, .antigravity, .other => false,
    };
}

/// A `.command` file Terminal runs: into the folder, then the tool with the prompt. The prompt
/// waits in a file beside it, read and removed by the script, so no quoting can break it.
fn inTerminal(
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    terminal: terminals.Terminal,
    command: []const u8,
    folder: []const u8,
    prompt: []const u8,
) !bool {
    if (command.len == 0) return error.NoCommand;

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const tmp = std.mem.trimEnd(u8, env.get("TMPDIR") orelse "/tmp", "/");
    var random: [6]u8 = undefined;
    io.random(&random);
    const id = std.fmt.bytesToHex(random, .lower);
    const prompt_path = try std.fmt.allocPrint(a, "{s}/publr-{s}.prompt", .{ tmp, id });
    const script_path = try std.fmt.allocPrint(a, "{s}/publr-{s}.command", .{ tmp, id });

    const cwd = std.Io.Dir.cwd();
    try cwd.writeFile(io, .{
        .sub_path = prompt_path,
        .data = prompt,
    });

    var script: std.Io.Writer.Allocating = .init(a);
    const w = &script.writer;
    try w.writeAll("#!/bin/sh\nclear\n");
    // The tool's `publr` works with the config and sign-ins Desktop works with, not only the
    // terminal's own.
    for ([_][]const u8{ "PUBLR_CONFIG", "PUBLR_CREDENTIALS" }) |name| {
        const value = env.get(name) orelse continue;
        try w.print("export {s}=", .{name});
        try quoted(w, value);
        try w.writeAll("\n");
    }
    try w.writeAll("cd ");
    try quoted(w, folder);
    try w.writeAll(" || exit 1\nprompt=\"$(cat ");
    try quoted(w, prompt_path);
    try w.writeAll(")\"\nrm -f ");
    try quoted(w, prompt_path);
    try w.writeAll(" ");
    try quoted(w, script_path);
    try w.writeAll("\nexec ");
    try quoted(w, command);
    try w.writeAll(" \"$prompt\"\n");

    try cwd.writeFile(io, .{
        .sub_path = script_path,
        .data = script.written(),
        .flags = .{
            .permissions = .fromMode(0o700),
        },
    });

    // Run in the terminal the person chose.
    try terminals.open(gpa, io, terminal, script_path, folder);
    return true;
}

/// The folder in Cursor, then, once its window is there, the prompt link.
fn inCursor(gpa: std.mem.Allocator, io: std.Io, folder: []const u8, prompt: []const u8) !bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var open: std.Io.Writer.Allocating = .init(a);
    try open.writer.writeAll("cursor://file");
    try encoded(&open.writer, folder, true);
    try open.writer.writeByte(0);
    platform.openInBrowser(open.written()[0 .. open.written().len - 1 :0]);

    var link: std.Io.Writer.Allocating = .init(gpa);
    errdefer link.deinit();
    try link.writer.writeAll("cursor://anysphere.cursor-deeplink/prompt?text=");
    try encoded(&link.writer, prompt, false);
    try link.writer.writeByte(0);

    const later = try gpa.create(Later);
    later.* = .{
        .gpa = gpa,
        .io = io,
        .url = try link.toOwnedSlice(),
    };
    platform.spawn(Later.run, .{later}) catch |e| {
        gpa.free(later.url);
        gpa.destroy(later);
        return e;
    };
    return true;
}

/// Cursor's prompt link, opened on the main thread after the wait.
const Later = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// Ends in a zero byte.
    url: []u8,

    fn run(self: *Later) void {
        std.Io.sleep(self.io, .fromMilliseconds(cursor_wait_ms), .awake) catch {};
        platform.runOnMain(self, open);
    }

    fn open(ctx: ?*anyopaque) callconv(.c) void {
        const self: *Later = @ptrCast(@alignCast(ctx));
        defer {
            self.gpa.free(self.url);
            self.gpa.destroy(self);
        }
        platform.openInBrowser(self.url[0 .. self.url.len - 1 :0]);
    }
};

/// `text` in single quotes for sh: each quote in it closed, escaped and opened again.
fn quoted(w: *std.Io.Writer, text: []const u8) !void {
    try w.writeByte('\'');
    for (text) |ch| {
        if (ch == '\'') try w.writeAll("'\\''") else try w.writeByte(ch);
    }
    try w.writeByte('\'');
}

/// `text` percent-encoded for a URL; slashes kept when it is a path.
fn encoded(w: *std.Io.Writer, text: []const u8, path: bool) !void {
    for (text) |ch| {
        const plain = std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch == '.' or ch == '~' or (path and ch == '/');
        if (plain) try w.writeByte(ch) else try w.print("%{X:0>2}", .{ch});
    }
}

fn fileUrl(a: std.mem.Allocator, path: []const u8) ![:0]const u8 {
    var url: std.Io.Writer.Allocating = .init(a);
    try url.writer.writeAll("file://");
    try encoded(&url.writer, path, true);
    try url.writer.writeByte(0);
    const all = url.written();
    return all[0 .. all.len - 1 :0];
}

/// A project name from what the person wants to build: its first words that say what it is,
/// lowercase and dashed, at most three words and 30 characters. Empty when none are left.
pub fn nameFrom(prompt: []const u8, buf: []u8) []const u8 {
    std.debug.assert(buf.len >= 30);

    var len: usize = 0;
    var words: usize = 0;
    var it = std.mem.tokenizeAny(u8, prompt, " \t\n.,;:!?\"'()/&+");
    while (it.next()) |raw| {
        if (words == 3) break;
        var lower: [32]u8 = undefined;
        if (raw.len > lower.len) continue;
        var n: usize = 0;
        for (raw) |ch| {
            if (std.ascii.isAlphanumeric(ch)) {
                lower[n] = std.ascii.toLower(ch);
                n += 1;
            }
        }
        const word = lower[0..n];
        if (word.len < 2 or filler(word)) continue;
        const extra = word.len + @intFromBool(len > 0);
        if (len + extra > 30) break;
        if (len > 0) {
            buf[len] = '-';
            len += 1;
        }
        @memcpy(buf[len..][0..word.len], word);
        len += word.len;
        words += 1;
    }
    // A name starts with a letter.
    while (len > 0 and !std.ascii.isLower(buf[0])) {
        std.mem.copyForwards(u8, buf[0 .. len - 1], buf[1..len]);
        len -= 1;
    }
    return std.mem.trim(u8, buf[0..len], "-");
}

/// Words that say how a request is asked, not what it is for.
fn filler(word: []const u8) bool {
    const list = [_][]const u8{
        "a",      "an",    "the",   "i",      "im",    "me",      "my",   "we",
        "our",    "you",   "your",  "it",     "is",    "am",      "are",  "be",
        "to",     "of",    "for",   "with",   "and",   "or",      "in",   "on",
        "at",     "by",    "from",  "where",  "that",  "which",   "who",  "so",
        "can",    "could", "would", "should", "will",  "please",  "make", "build",
        "create", "set",   "up",    "use",    "using", "need",    "want", "like",
        "have",   "has",   "do",    "get",    "let",   "help",    "some", "few",
        "simple", "small", "new",   "online", "site",  "website", "web",  "page",
        "app",    "publr", "sell",  "run",    "own",   "just",    "also", "there",
        "people", "them",  "this",  "these",  "lets",  "hey",     "hi",   "see",
        "show",   "view",  "order", "buy",    "book",  "sign",    "list", "add",
    };
    for (list) |f| if (std.mem.eql(u8, f, word)) return true;
    return false;
}

test "a name from what the person asks" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("store-handmade-candles", nameFrom("make me an online store with publr, i sell handmade candles. need a few products", &buf));
    try std.testing.expectEqualStrings("pizza-place-menu", nameFrom("i have a pizza place, can you build a site with publr where people see the menu", &buf));
    try std.testing.expectEqualStrings("photography-business-home", nameFrom("use publr to make a website for my photography business. home, about", &buf));
    try std.testing.expectEqualStrings("", nameFrom("make me a site", &buf));
}

test "quoting survives quotes" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try quoted(&out.writer, "it's here");
    try std.testing.expectEqualStrings("'it'\\''s here'", out.written());
}
