//! The AI tools on this Mac that Publr works in (Claude Code, Codex, Cursor, VS Code, Gemini
//! CLI, Antigravity): which are installed, which have Publr added, and adding it (`publr setup
//! <tool>`, off the main thread); and, for any other tool, the settings to paste into it. Asked
//! again when Desktop comes to the front, since a tool is installed, or Cursor's own Install
//! chosen, outside it.
//! A command installed where Desktop does not look (nvm, Volta) is asked of the person's login
//! shell, as Terminal would find it.

const std = @import("std");
const platform = @import("platform");
const core = @import("publr_cli");
const i18n = @import("i18n.zig");
const translated = i18n.translated;

pub const Tool = enum {
    claude,
    codex,
    cursor,
    vscode,
    gemini,
    antigravity,
    /// Any other tool: its MCP settings, pasted by hand.
    other,

    pub fn name(t: Tool) []const u8 {
        return switch (t) {
            .claude => "Claude Code",
            .codex => "Codex",
            .cursor => "Cursor",
            .vscode => "VS Code",
            .gemini => "Gemini CLI",
            .antigravity => "Antigravity",
            .other => translated("Other AI tool"),
        };
    }

    /// The tool's command, looked for on this Mac; empty for one found as an app.
    fn command(t: Tool) []const u8 {
        return switch (t) {
            .claude => "claude",
            .codex => "codex",
            .gemini => "gemini",
            .antigravity => "agy",
            else => "",
        };
    }
};

pub const all = [_]Tool{ .claude, .codex, .cursor, .vscode, .gemini, .antigravity, .other };

pub const Status = enum {
    missing,
    found,
    connecting,
    /// Publr being taken out of it, and the sites here told.
    disconnecting,
    /// Cursor asked the person to install Publr in its own window.
    in_cursor,
    connected,
    failed,
    /// The other tool's settings are on the clipboard.
    copied,
};

/// One tool as a row says it.
pub const Row = struct {
    tool: Tool,
    line: []const u8,
    /// The row's button, empty for none.
    button: []const u8,
    connected: bool,
};

pub const Tools = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    home: []const u8,
    /// The `publr` command Desktop carries.
    publr: []const u8,
    changed: *const fn () void,
    status: [all.len]Status = @splat(.missing),
    /// The folder each tool's command is in, for its `mcp add`.
    dirs: [all.len][]const u8 = @splat(""),
    /// Where the login shell found each command, when Desktop's own places do not have it.
    shell_dirs: [all.len][]const u8 = @splat(""),
    /// The login shell is being asked.
    asking: bool = false,
    /// The sites here are being told of a tool connected before they kept the list.
    syncing: bool = false,

    /// Which tools are here and which have Publr, read again; the login shell asked again in
    /// the background.
    pub fn check(self: *Tools) void {
        self.read();
        self.askShell();
        self.sync();
    }

    /// A tool whose own settings have Publr (connected by an older Desktop, or `publr setup`
    /// by hand) and that the command does not list as connected: the sites here are told,
    /// off the main thread, so it works on every one of them as Connect would.
    fn sync(self: *Tools) void {
        if (self.syncing) return;
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const config = core.Config.load(self.io, arena.allocator(), self.env) catch return;
        const listed = core.tool_device.connected(&config) catch return;
        var missing: [all.len]bool = @splat(false);
        var any = false;
        for (all, 0..) |t, i| {
            if (t == .other or self.status[i] != .connected) continue;
            const named = for (listed) |one| {
                if (std.mem.eql(u8, one, @tagName(t))) break true;
            } else false;
            missing[i] = !named;
            any = any or !named;
        }
        if (!any) return;
        const job = self.gpa.create(SyncJob) catch return;
        job.* = .{
            .tools = self,
            .missing = missing,
        };
        self.syncing = true;
        platform.spawn(SyncJob.run, .{job}) catch {
            self.gpa.destroy(job);
            self.syncing = false;
        };
    }

    fn read(self: *Tools) void {
        for (all, 0..) |t, i| {
            if (self.status[i] == .connecting or self.status[i] == .disconnecting) continue;
            if (t == .other) {
                if (self.status[i] != .copied) self.status[i] = .found;
                continue;
            }
            if (self.dirs[i].len > 0) self.gpa.free(self.dirs[i]);
            self.dirs[i] = self.find(t) orelse "";
            const here = self.dirs[i].len > 0 or self.app(t);
            const has = here and self.hasPublr(t);
            self.status[i] = if (has) .connected else if (!here) .missing else switch (self.status[i]) {
                .in_cursor, .failed => self.status[i],
                else => .found,
            };
            if (has) self.giveSkill(t);
        }
    }

    /// A tool Publr was added to before Connect also gave the build-on-publr skill (or by
    /// hand): the skill written where the tool reads its person's skills, so every connected
    /// tool knows how to build with Publr. Nothing when it is there.
    fn giveSkill(self: *Tools, tool: Tool) void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        if (core.skill.in_tool(self.io, a, self.home, @tagName(tool))) return;
        _ = core.skill.add_to_tool(self.io, a, self.home, @tagName(tool)) catch |e| {
            std.debug.print("desktop: the {s} skill for {t}: {}\n", .{ core.skill.name, tool, e });
        };
    }

    /// The tools offered on the welcome: the `publr` command does not offer them again
    /// (`core.skill.offered_mark`, in the command's folder).
    pub fn markOffered(self: *Tools) void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const config = core.Config.load(self.io, arena.allocator(), self.env) catch return;
        core.skill.mark_offered(&config) catch |e| std.debug.print("desktop: tools offered: {}\n", .{e});
    }

    pub fn rows(self: *const Tools, out: *[all.len]Row) []const Row {
        for (all, 0..) |t, i| out[i] = .{
            .tool = t,
            .line = if (t == .other) switch (self.status[i]) {
                .copied => translated("Copied. Paste it into the tool\u{2019}s MCP settings."),
                else => translated("Add Publr to its MCP settings by hand."),
            } else switch (self.status[i]) {
                .missing => translated("Not on this Mac"),
                .found => translated("On this Mac, not connected"),
                .connecting => translated("Connecting\u{2026}"),
                .disconnecting => translated("Disconnecting\u{2026}"),
                .in_cursor => translated("In Cursor, choose Install"),
                .connected => translated("Connected \u{00b7} works on every site on this Mac"),
                .failed => translated("Couldn\u{2019}t connect. Try again."),
                .copied => "",
            },
            .button = if (t == .other) translated("Copy settings") else switch (self.status[i]) {
                .found, .failed => translated("Connect"),
                .in_cursor => translated("Open Cursor again"),
                .connected => translated("Disconnect"),
                else => "",
            },
            .connected = self.status[i] == .connected,
        };
        return out[0..];
    }

    /// The connected tools among `among`, in its order, written to `out`.
    pub fn connected(self: *const Tools, among: []const Tool, out: []Tool) []const Tool {
        std.debug.assert(out.len >= among.len);
        var n: usize = 0;
        for (among) |t| {
            if (self.status[@backingInt(t)] != .connected) continue;
            out[n] = t;
            n += 1;
        }
        return out[0..n];
    }

    /// The full path of the tool's command, in `buf`; null for a tool found only as an app.
    pub fn commandPath(self: *const Tools, tool: Tool, buf: []u8) ?[]const u8 {
        const dir = self.dirs[@backingInt(tool)];
        if (dir.len == 0 or tool.command().len == 0) return null;
        return std.fmt.bufPrint(buf, "{s}/{s}", .{ dir, tool.command() }) catch null;
    }

    /// The row's button: adds Publr to `tool`, or takes it out when it is connected; the row
    /// says how it went. The other tool's settings go to the clipboard. Connecting is the one
    /// approval for every site on this Mac (`publr setup` makes the tools' device on each);
    /// disconnecting the last tool revokes it on every site.
    pub fn connect(self: *Tools, tool: Tool) void {
        const i = @backingInt(tool);
        if (tool == .other) {
            self.copySettings();
            self.status[i] = .copied;
            return;
        }
        if (self.status[i] == .connecting or self.status[i] == .disconnecting or self.status[i] == .missing) return;
        const removing = self.status[i] == .connected;
        self.status[i] = if (removing) .disconnecting else .connecting;
        const job = self.gpa.create(Job) catch return;
        job.* = .{
            .tools = self,
            .tool = tool,
            .remove = removing,
        };
        platform.spawn(Job.run, .{job}) catch {
            self.gpa.destroy(job);
            self.status[i] = .failed;
        };
    }

    /// The MCP settings most tools take: Publr's command, run in the project's folder. The
    /// command on the PATH (`~/.local/bin/publr`, which Desktop keeps) when there is one.
    fn copySettings(self: *Tools) void {
        var pb: [1024]u8 = undefined;
        const linked = std.fmt.bufPrint(&pb, "{s}/.local/bin/publr", .{self.home}) catch return;
        const command = if (std.Io.Dir.cwd().access(self.io, linked, .{})) |_| linked else |_| self.publr;
        var buf: [2048]u8 = undefined;
        const text = std.fmt.bufPrint(&buf,
            \\{{
            \\  "mcpServers": {{
            \\    "publr": {{
            \\      "command": "{s}",
            \\      "args": ["mcp"]
            \\    }}
            \\  }}
            \\}}
            \\
        , .{command}) catch return;
        platform.setClipboardText(text);
    }

    /// The folder holding the tool's command, or null when it is not installed.
    fn find(self: *Tools, tool: Tool) ?[]const u8 {
        const command = tool.command();
        if (command.len == 0) return null;
        var buf: [1024]u8 = undefined;
        const local = std.fmt.bufPrint(&buf, "{s}/.local/bin", .{self.home}) catch return null;
        var buf2: [1024]u8 = undefined;
        const claude_local = std.fmt.bufPrint(&buf2, "{s}/.claude/local", .{self.home}) catch return null;
        const places = [_][]const u8{ local, claude_local, "/opt/homebrew/bin", "/usr/local/bin" };
        for (places) |dir| {
            var pb: [1100]u8 = undefined;
            const path = std.fmt.bufPrint(&pb, "{s}/{s}", .{ dir, command }) catch continue;
            if (std.Io.Dir.cwd().access(self.io, path, .{})) |_| {
                return self.gpa.dupe(u8, dir) catch null;
            } else |_| {}
        }
        const shell = self.shell_dirs[@backingInt(tool)];
        if (shell.len > 0) return self.gpa.dupe(u8, shell) catch null;
        return null;
    }

    /// Whether the tool is installed as an app, in Applications or the person's own.
    fn app(self: *Tools, tool: Tool) bool {
        const name = switch (tool) {
            .cursor => "Cursor.app",
            .vscode => "Visual Studio Code.app",
            .antigravity => "Antigravity.app",
            else => return false,
        };
        var buf: [1024]u8 = undefined;
        var buf2: [1024]u8 = undefined;
        const shared = std.fmt.bufPrint(&buf, "/Applications/{s}", .{name}) catch return false;
        const mine = std.fmt.bufPrint(&buf2, "{s}/Applications/{s}", .{ self.home, name }) catch return false;
        for ([_][]const u8{ shared, mine }) |path| {
            if (std.Io.Dir.cwd().access(self.io, path, .{})) |_| return true else |_| {}
        }
        return false;
    }

    /// Whether the tool's own settings name Publr for every folder.
    fn hasPublr(self: *Tools, tool: Tool) bool {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const file = switch (tool) {
            .claude => ".claude.json",
            .codex => ".codex/config.toml",
            .cursor => ".cursor/mcp.json",
            .vscode => "Library/Application Support/Code/User/mcp.json",
            .gemini => ".gemini/settings.json",
            .antigravity => ".gemini/config/mcp_config.json",
            .other => return false,
        };
        const path = std.fs.path.join(a, &.{ self.home, file }) catch return false;
        const text = std.Io.Dir.cwd().readFileAlloc(self.io, path, a, .limited(64 << 20)) catch return false;
        if (tool == .codex) {
            const at = std.mem.indexOf(u8, text, "[mcp_servers.publr]") orelse return false;
            const rest = text[at..];
            const end = std.mem.indexOfPos(u8, rest, 1, "\n[") orelse rest.len;
            return self.namesOurs(rest[0..end]);
        }
        const key = if (tool == .vscode) "servers" else "mcpServers";
        // VS Code's file may hold comments, which JSON does not: its name is enough there.
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch {
            return tool == .vscode and std.mem.indexOf(u8, text, "\"publr\"") != null;
        };
        if (parsed != .object) return false;
        const servers = parsed.object.get(key) orelse return false;
        if (servers != .object) return false;
        const entry = servers.object.get("publr") orelse return false;
        if (entry != .object) return false;
        const command = entry.object.get("command") orelse return false;
        return command == .string and self.isOurs(command.string);
    }

    /// Whether `command` runs the `publr` Desktop carries: that file, or the link on the PATH
    /// to it. An entry left by another install (an older Desktop, the command installed on
    /// its own) is not connected: Connect points it here.
    fn isOurs(self: *Tools, command: []const u8) bool {
        if (std.mem.eql(u8, command, self.publr)) return true;
        var pb: [1024]u8 = undefined;
        const linked = std.fmt.bufPrint(&pb, "{s}/.local/bin/publr", .{self.home}) catch return false;
        if (!std.mem.eql(u8, command, linked)) return false;
        var buffer: [std.fs.max_path_bytes]u8 = undefined;
        const length = std.Io.Dir.cwd().readLink(self.io, linked, &buffer) catch return false;
        return std.mem.eql(u8, buffer[0..length], self.publr);
    }

    /// Whether a Codex entry's lines name the `publr` Desktop carries.
    fn namesOurs(self: *Tools, lines: []const u8) bool {
        const at = std.mem.indexOf(u8, lines, "command") orelse return false;
        const open = std.mem.indexOfScalarPos(u8, lines, at, '"') orelse return false;
        const close = std.mem.indexOfScalarPos(u8, lines, open + 1, '"') orelse return false;
        return self.isOurs(lines[open + 1 .. close]);
    }

    /// The person's login shell asked where each command is, as Terminal finds it.
    fn askShell(self: *Tools) void {
        if (self.asking) return;
        self.asking = true;
        const job = self.gpa.create(ShellJob) catch {
            self.asking = false;
            return;
        };
        job.* = .{
            .tools = self,
        };
        platform.spawn(ShellJob.run, .{job}) catch {
            self.gpa.destroy(job);
            self.asking = false;
        };
    }
};

const ShellJob = struct {
    tools: *Tools,
    found: [all.len][]const u8 = @splat(""),

    fn run(self: *ShellJob) void {
        self.ask() catch |e| std.debug.print("desktop: asking the shell for AI tools: {t}\n", .{e});
        platform.runOnMain(self, finish);
    }

    /// `command -v` for each command in an interactive login shell, which reads the same
    /// files Terminal does; only lines that are a path to that command count.
    fn ask(self: *ShellJob) !void {
        const t = self.tools;
        var arena: std.heap.ArenaAllocator = .init(t.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const shell = t.env.get("SHELL") orelse "/bin/zsh";
        const result = try std.process.run(a, t.io, .{
            .argv = &.{ shell, "-ilc", "command -v claude; command -v codex; command -v gemini; command -v agy" },
            .environ_map = t.env,
        });
        var lines = std.mem.tokenizeScalar(u8, result.stdout, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \r\t");
            if (line.len == 0 or line[0] != '/') continue;
            for (all, 0..) |tool, i| {
                const command = tool.command();
                if (command.len == 0) continue;
                const dir = std.fs.path.dirname(line) orelse continue;
                if (!std.mem.eql(u8, std.fs.path.basename(line), command)) continue;
                if (self.found[i].len == 0) self.found[i] = try t.gpa.dupe(u8, dir);
            }
        }
    }

    fn finish(ctx: ?*anyopaque) callconv(.c) void {
        const self: *ShellJob = @ptrCast(@alignCast(ctx));
        const t = self.tools;
        defer t.gpa.destroy(self);
        t.asking = false;
        var changed = false;
        for (self.found, 0..) |dir, i| {
            if (dir.len == 0) continue;
            if (std.mem.eql(u8, t.shell_dirs[i], dir)) {
                t.gpa.free(dir);
                continue;
            }
            if (t.shell_dirs[i].len > 0) t.gpa.free(t.shell_dirs[i]);
            t.shell_dirs[i] = dir;
            changed = true;
        }
        if (changed) {
            t.read();
            t.changed();
        }
    }
};

const SyncJob = struct {
    tools: *Tools,
    missing: [all.len]bool,

    fn run(self: *SyncJob) void {
        const t = self.tools;
        var arena: std.heap.ArenaAllocator = .init(t.gpa);
        defer arena.deinit();
        if (core.Config.load(t.io, arena.allocator(), t.env)) |loaded| {
            var config = loaded;
            config.command = t.publr;
            for (all, 0..) |tool, i| {
                if (!self.missing[i]) continue;
                _ = core.tool_device.connect(&config, @tagName(tool)) catch |e| {
                    std.debug.print("desktop: the sites here and {t}: {t}\n", .{ tool, e });
                };
            }
        } else |_| {}
        platform.runOnMain(self, finish);
    }

    fn finish(ctx: ?*anyopaque) callconv(.c) void {
        const self: *SyncJob = @ptrCast(@alignCast(ctx));
        self.tools.syncing = false;
        self.tools.gpa.destroy(self);
    }
};

const Job = struct {
    tools: *Tools,
    tool: Tool,
    /// `publr setup <tool> --remove`: Disconnect.
    remove: bool = false,
    ok: bool = false,

    fn run(self: *Job) void {
        self.ok = self.setup() catch false;
        platform.runOnMain(self, finish);
    }

    /// `publr setup <tool>`, with the tool's folder on the PATH: Desktop started from the
    /// Dock has no shell PATH.
    fn setup(self: *Job) !bool {
        const t = self.tools;
        var arena: std.heap.ArenaAllocator = .init(t.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var env = try t.env.clone(a);
        const dir = t.dirs[@backingInt(self.tool)];
        const path = try std.fmt.allocPrint(a, "{s}{s}{s}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", .{
            dir,
            if (dir.len > 0) ":" else "",
            t.home,
        });
        try env.put("PATH", path);
        const result = try std.process.run(a, t.io, .{
            .argv = if (self.remove)
                &.{ t.publr, "setup", @tagName(self.tool), "--remove" }
            else
                &.{ t.publr, "setup", @tagName(self.tool) },
            .environ_map = &env,
        });
        if (result.term != .exited or result.term.exited != 0) {
            std.debug.print("desktop: publr setup {t}: {s}{s}\n", .{ self.tool, result.stdout, result.stderr });
            return false;
        }
        return true;
    }

    fn finish(ctx: ?*anyopaque) callconv(.c) void {
        const self: *Job = @ptrCast(@alignCast(ctx));
        const t = self.tools;
        defer t.gpa.destroy(self);
        const i = @backingInt(self.tool);
        t.status[i] = if (self.remove)
            .found
        else if (!self.ok) .failed else if (self.tool == .cursor) .in_cursor else .found;
        t.read();
        t.changed();
    }
};
