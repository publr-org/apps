//! Settings: a page of Home's, beside its sidebar, set as Home's pages are (the bar with where
//! you are, the page's title, then its sections). Where new sites go (the default folder),
//! the other folders whose sites Desktop and `publr ls` show, the account email new sites
//! get, the AI tools Publr is added to, and, folded under Advanced, the Publr build every project runs instead of its own
//! version (one built from source).
//! The same config the command reads (`publr config`). Layout and hit testing together.

const std = @import("std");
const ui = @import("ui");
const icons = @import("publr_icons");
const Theme = @import("theme.zig").Theme;
const ai_tools = @import("ai_tools.zig");
const terminals_module = @import("terminals.zig");
const i18n = @import("i18n.zig");
const translated = i18n.translated;
const empty = @import("empty.zig");

const header_height: f32 = 48;
const head_height: f32 = 100;
const pad: f32 = 24;
/// The column the sections stand in, at most.
const column_max: f32 = 640;
/// A section's title and the room under it before its first row.
const title_step: f32 = 30;
const section_gap: f32 = 32;
const row_height: f32 = 40;
const hint_height: f32 = 22;
const button_height: f32 = 32;
const button_text: ui.TextStyle = .{
    .size = 13,
    .weight = 500,
};

/// What Terminal's `publr` is.
pub const State = struct {
    /// Where the page starts (under the tab bar) and where its left edge is (the sidebar's
    /// right edge).
    top: f32,
    left: f32,
    width: f32,
    height: f32,
    /// The default folder, as people read it (`~/Publr`).
    folder: []const u8,
    /// The other folders, as people read them.
    folders: []const []const u8,
    /// The build every project runs, as people read it; null when each runs its own version.
    publr: ?[]const u8,
    /// Who every new site gets as its admin, as people read it ("Your Cloud account", an email).
    admin: []const u8,
    /// The language Desktop speaks, and the one new projects start in, as people read them.
    app_language: []const u8,
    project_language: []const u8,
    /// The AI tools, one row each.
    tools: []const ai_tools.Row,
    /// The terminals on this Mac, the one tools start in, and the one recommended.
    terminals: []const terminals_module.Terminal = &.{},
    terminal: terminals_module.Terminal = .terminal,
    terminal_recommended: terminals_module.Terminal = .terminal,
    /// This Desktop's version ("0.1.0"), how its updates stand, and the button beside them
    /// ("Restart to update"; empty for none).
    version: []const u8,
    update_line: []const u8,
    update_button: []const u8,
    /// Projects on this Mac update to the Publr Cloud runs by themselves.
    projects_update: bool = true,
    /// Advanced is unfolded.
    advanced: bool,
    /// How far the page is scrolled, under its bar.
    scroll: f32 = 0,
    /// Said in place of the buttons' note while something runs ("Choosing a folder…"), or
    /// what went wrong.
    busy: ?[]const u8 = null,
    problem: ?[]const u8 = null,
    hover: Target,
};

pub const Target = union(enum) {
    none,
    change_folder,
    add_folder,
    remove_folder: usize,
    change_admin,
    change_app_language,
    change_project_language,
    connect_tool: ai_tools.Tool,
    terminal: usize,
    update,
    projects_update,
    advanced,
    choose_publr,
    clear_publr,
};

fn same(a: Target, b: Target) bool {
    return std.meta.eql(a, b);
}

// Layout: one column, each section under the one before.

fn column(s: State) ui.Rect {
    const x = s.left + pad;
    return .{
        .x = x,
        .y = s.top + header_height + head_height - s.scroll,
        .w = @min(column_max, s.width - x - pad),
        .h = 0,
    };
}

fn foldersTitle(s: State) f32 {
    return column(s).y + 8;
}

fn defaultRow(s: State) ui.Rect {
    return row(s, foldersTitle(s) + title_step + 18, 0);
}

/// The other folders' rows start under their own small label.
fn othersLabel(s: State) f32 {
    return defaultRow(s).y + row_height + 16;
}

fn otherRow(s: State, i: usize) ui.Rect {
    return row(s, othersLabel(s) + 18, i);
}

/// No other folders: the empty state in the list's place, holding Add folder.
fn noFolders(s: State) empty.State {
    return .{
        .title = translated("No other folders"),
        .description = translated("Projects in a folder added here show up on Home too."),
        .action = addLabel(),
        .primary = false,
        .compact = true,
        .hovered = same(s.hover, .add_folder),
    };
}

fn noFoldersRect(s: State, u: *ui.Ui) ui.Rect {
    const c = column(s);
    return .{
        .x = c.x,
        .y = otherRow(s, 0).y,
        .w = c.w,
        .h = empty.height(u, noFolders(s), c.w),
    };
}

fn addRect(s: State, u: *ui.Ui) ui.Rect {
    if (s.folders.len == 0) return empty.actionRect(u, noFoldersRect(s, u), noFolders(s)).?;
    const rows: f32 = @floatFromInt(s.folders.len);
    return buttonAt(u, column(s).x, otherRow(s, 0).y + rows * row_height + 8, addLabel());
}

fn newSitesTitle(s: State, u: *ui.Ui) f32 {
    const add = if (s.folders.len == 0) noFoldersRect(s, u) else addRect(s, u);
    return add.y + add.h + section_gap;
}

fn adminRow(s: State, u: *ui.Ui) ui.Rect {
    return row(s, newSitesTitle(s, u) + title_step, 0);
}

fn adminChangeRect(s: State, u: *ui.Ui) ui.Rect {
    return rowButton(u, adminRow(s, u), changeLabel());
}

fn languageTitle(s: State, u: *ui.Ui) f32 {
    const admin = adminRow(s, u);
    return admin.y + admin.h + section_gap;
}

fn appLanguageRow(s: State, u: *ui.Ui) ui.Rect {
    return row(s, languageTitle(s, u) + title_step + 18, 0);
}

fn projectLanguageRow(s: State, u: *ui.Ui) ui.Rect {
    const app = appLanguageRow(s, u);
    return row(s, app.y + app.h + 16 + 18, 0);
}

fn toolsTitle(s: State, u: *ui.Ui) f32 {
    const projects = projectLanguageRow(s, u);
    return projects.y + projects.h + section_gap;
}

/// Each tool's row: its name and how it stands, its button at the right end.
const tool_row_height: f32 = 52;

fn toolRow(s: State, u: *ui.Ui, i: usize) ui.Rect {
    const c = column(s);
    return .{
        .x = c.x,
        .y = toolsTitle(s, u) + title_step + hint_height + 6 + @as(f32, @floatFromInt(i)) * tool_row_height,
        .w = c.w,
        .h = tool_row_height,
    };
}

fn toolButton(s: State, u: *ui.Ui, i: usize) ?ui.Rect {
    const label = s.tools[i].button;
    if (label.len == 0) return null;
    return rowButton(u, toolRow(s, u, i), label);
}

fn updatesTitle(s: State, u: *ui.Ui) f32 {
    return toolRow(s, u, s.tools.len + terminalRows(s)).y + section_gap - 6;
}

/// Desktop's version and how its updates stand, the button at the right end.
fn updatesRow(s: State, u: *ui.Ui) ui.Rect {
    const c = column(s);
    return .{
        .x = c.x,
        .y = updatesTitle(s, u) + title_step,
        .w = c.w,
        .h = tool_row_height,
    };
}

fn updateButton(s: State, u: *ui.Ui) ?ui.Rect {
    if (s.update_button.len == 0) return null;
    return rowButton(u, updatesRow(s, u), s.update_button);
}

/// Whether projects on this Mac update by themselves, under Desktop's own updates.
fn projectsRow(s: State, u: *ui.Ui) ui.Rect {
    var r = updatesRow(s, u);
    r.y += r.h + 8;
    return r;
}

fn projectsLabel(s: State) []const u8 {
    return if (s.projects_update) translated("Turn off") else translated("Turn on");
}

fn projectsButton(s: State, u: *ui.Ui) ui.Rect {
    return rowButton(u, projectsRow(s, u), projectsLabel(s));
}

fn advancedRect(s: State, u: *ui.Ui) ui.Rect {
    const last = projectsRow(s, u);
    const c = column(s);
    return .{
        .x = c.x - 8,
        .y = last.y + last.h + section_gap - 6,
        .w = c.w + 16,
        .h = 32,
    };
}

fn publrLabel(s: State, u: *ui.Ui) f32 {
    return advancedRect(s, u).y + 32 + 14;
}

/// What runs: the default said in a line, or "All projects run this build:".
fn publrLine(s: State, u: *ui.Ui) f32 {
    return publrLabel(s, u) + 24;
}

/// The chosen build's path, under its line.
fn pathBox(s: State, u: *ui.Ui) ui.Rect {
    const c = column(s);
    return .{
        .x = c.x,
        .y = publrLine(s, u) + 26,
        .w = c.w,
        .h = 34,
    };
}

fn hintTop(s: State, u: *ui.Ui) f32 {
    if (s.publr == null) return publrLine(s, u) + 26;
    const b = pathBox(s, u);
    return b.y + b.h + 10;
}

fn chooseRect(s: State, u: *ui.Ui) ui.Rect {
    return buttonAt(u, column(s).x, hintTop(s, u) + hint_height + 8, chooseLabel());
}

fn clearRect(s: State, u: *ui.Ui) ui.Rect {
    const choose = chooseRect(s, u);
    return buttonAt(u, choose.x + choose.w + 8, choose.y, clearLabel());
}

fn row(s: State, top: f32, i: usize) ui.Rect {
    const c = column(s);
    return .{
        .x = c.x,
        .y = top + @as(f32, @floatFromInt(i)) * row_height,
        .w = c.w,
        .h = row_height,
    };
}

/// A small bordered button at the right end of row `r`.
fn rowButton(u: *ui.Ui, r: ui.Rect, label: []const u8) ui.Rect {
    const w = u.measure(label, button_text) + 24;
    return .{
        .x = r.x + r.w - w,
        .y = r.y + (r.h - 30) / 2,
        .w = w,
        .h = 30,
    };
}

fn buttonAt(u: *ui.Ui, x: f32, y: f32, label: []const u8) ui.Rect {
    return .{
        .x = x,
        .y = y,
        .w = u.measure(label, button_text) + 32,
        .h = button_height,
    };
}

// The buttons' words, in the language spoken now: each measured and drawn the same.

fn changeLabel() []const u8 {
    return translated("Change…");
}

fn removeLabel() []const u8 {
    return translated("Remove");
}

fn addLabel() []const u8 {
    return translated("Add folder…");
}

fn chooseLabel() []const u8 {
    return translated("Choose build…");
}

fn clearLabel() []const u8 {
    return translated("Back to default");
}

fn changeRect(s: State, u: *ui.Ui) ui.Rect {
    return rowButton(u, defaultRow(s), changeLabel());
}

fn removeRect(s: State, u: *ui.Ui, i: usize) ui.Rect {
    return rowButton(u, otherRow(s, i), removeLabel());
}

// Hit testing.

pub fn hit(s: State, u: *ui.Ui, x: f64, y: f64) Target {
    if (s.busy != null) return .none;
    if (changeRect(s, u).contains(x, y)) return .change_folder;
    for (0..s.folders.len) |i| if (removeRect(s, u, i).contains(x, y)) return .{ .remove_folder = i };
    if (addRect(s, u).contains(x, y)) return .add_folder;
    if (adminChangeRect(s, u).contains(x, y)) return .change_admin;
    if (rowButton(u, appLanguageRow(s, u), changeLabel()).contains(x, y)) return .change_app_language;
    if (rowButton(u, projectLanguageRow(s, u), changeLabel()).contains(x, y)) return .change_project_language;
    for (s.tools, 0..) |tool, i| if (toolButton(s, u, i)) |b| if (b.contains(x, y)) return .{ .connect_tool = tool.tool };
    for (0..s.terminals.len) |i| if (terminalRows(s) > 0 and terminalPill(s, u, i).contains(x, y)) return .{ .terminal = i };
    if (updateButton(s, u)) |b| if (b.contains(x, y)) return .update;
    if (projectsButton(s, u).contains(x, y)) return .projects_update;
    if (advancedRect(s, u).contains(x, y)) return .advanced;
    if (!s.advanced) return .none;
    if (chooseRect(s, u).contains(x, y)) return .choose_publr;
    if (s.publr != null and clearRect(s, u).contains(x, y)) return .clear_publr;
    return .none;
}

// Drawing.

/// Scrolled so `tool`'s row in AI tools is in view, with the section's title above it.
pub fn toolScroll(s: State, u: *ui.Ui, tool: ai_tools.Tool) f32 {
    var top = s;
    top.scroll = 0;
    const index = for (top.tools, 0..) |one, i| {
        if (one.tool == tool) break i;
    } else 0;
    const want = @min(toolsTitle(top, u), toolRow(top, u, index).y - 120);
    return @min(maxScroll(top, u), @max(0, want - top.top - header_height - pad));
}

/// Scrolled so Updates is at the top, or as far as the page goes.
pub fn updatesScroll(s: State, u: *ui.Ui) f32 {
    var top = s;
    top.scroll = 0;
    return @min(maxScroll(top, u), @max(0, updatesTitle(top, u) - top.top - header_height - pad));
}

/// How far the page scrolls: its last part (Advanced, or what it unfolds) in view.
pub fn maxScroll(s: State, u: *ui.Ui) f32 {
    var top = s;
    top.scroll = 0;
    const bottom = if (top.advanced) chooseRect(top, u).y + button_height else advancedRect(top, u).y + 32;
    return @max(0, bottom + pad - top.height);
}

pub fn draw(u: *ui.Ui, s: State, t: *const Theme) !void {
    try u.beginClip(.{
        .x = s.left,
        .y = s.top + header_height,
        .w = s.width - s.left,
        .h = s.height - s.top - header_height,
    });
    try drawPage(u, s, t);
    try u.endClip();
    try drawHeader(u, s, t);
}

fn drawPage(u: *ui.Ui, s: State, t: *const Theme) !void {
    const c = column(s);
    try u.text(.{
        .x = c.x,
        .y = s.top + header_height + 24 - s.scroll,
        .w = c.w,
        .h = 34,
    }, translated("Settings"), .{
        .size = 28,
        .weight = 600,
        .color = t.text,
        .tracking = -0.56,
    });
    try u.text(.{
        .x = c.x,
        .y = s.top + header_height + 60 - s.scroll,
        .w = c.w,
        .h = 20,
    }, s.problem orelse s.busy orelse translated("Where projects live on this Mac, and who new projects belong to."), .{
        .size = 14,
        .color = if (s.problem != null) t.danger else t.text2,
    });

    // Folders.
    try sectionTitle(u, t, c, foldersTitle(s), translated("Folders"));
    try smallLabel(u, t, c, defaultRow(s).y - 18, translated("Default projects folder"));
    try pathRow(u, t, defaultRow(s), s.folder, changeLabel());
    try button(u, t, changeRect(s, u), changeLabel(), same(s.hover, .change_folder), true);
    try smallLabel(u, t, c, othersLabel(s), translated("Other locations"));
    if (s.folders.len == 0) try empty.draw(u, t, noFoldersRect(s, u), noFolders(s));
    for (s.folders, 0..) |f, i| {
        try pathRow(u, t, otherRow(s, i), f, removeLabel());
        try button(u, t, removeRect(s, u, i), removeLabel(), same(s.hover, .{ .remove_folder = i }), true);
    }
    if (s.folders.len > 0) try button(u, t, addRect(s, u), addLabel(), same(s.hover, .add_folder), true);

    // New sites.
    try sectionTitle(u, t, c, newSitesTitle(s, u), translated("Default account email"));
    try pathRow(u, t, adminRow(s, u), s.admin, changeLabel());
    try button(u, t, adminChangeRect(s, u), changeLabel(), same(s.hover, .change_admin), true);

    // Language.
    try sectionTitle(u, t, c, languageTitle(s, u), translated("Language"));
    const app_row = appLanguageRow(s, u);
    try smallLabel(u, t, c, app_row.y - 18, "Publr Desktop");
    try pathRow(u, t, app_row, s.app_language, changeLabel());
    try button(u, t, rowButton(u, app_row, changeLabel()), changeLabel(), same(s.hover, .change_app_language), true);
    const projects_row = projectLanguageRow(s, u);
    try smallLabel(u, t, c, projects_row.y - 18, translated("New projects"));
    try pathRow(u, t, projects_row, s.project_language, changeLabel());
    try button(u, t, rowButton(u, projects_row, changeLabel()), changeLabel(), same(s.hover, .change_project_language), true);

    // AI tools.
    try sectionTitle(u, t, c, toolsTitle(s, u), translated("AI tools"));
    try u.text(.{
        .x = c.x,
        .y = toolsTitle(s, u) + title_step - 4,
        .w = c.w,
        .h = 18,
    }, translated("Connect the AI tool you use once, and it works with every project."), .{
        .size = 13,
        .color = t.text2,
    });
    for (s.tools, 0..) |tool, i| try drawTool(u, s, t, i, tool);
    try drawTerminal(u, s, t);

    // Updates.
    try sectionTitle(u, t, c, updatesTitle(s, u), translated("Updates"));
    try drawUpdates(u, s, t);
    try drawProjects(u, s, t);

    // Advanced, folded.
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
        .size = 15,
        .weight = 600,
        .color = t.text,
    });
    if (!s.advanced) return;

    try smallLabel(u, t, c, publrLabel(s, u), translated("Publr build"));
    const line: ui.Rect = .{
        .x = c.x,
        .y = publrLine(s, u),
        .w = c.w,
        .h = 20,
    };
    if (s.publr) |path| {
        try u.text(line, translated("All projects run this build:"), .{
            .size = 13,
            .color = t.text,
        });
        const b = pathBox(s, u);
        try u.box(b, .{
            .fill = t.hover,
            .radius = 8,
        });
        try u.text(.{
            .x = b.x + 10,
            .y = b.y,
            .w = b.w - 20,
            .h = b.h,
        }, path, .{
            .size = 13,
            .color = t.text,
        });
    } else {
        try u.text(line, translated("Default: each project runs the Publr version it was made with."), .{
            .size = 13,
            .color = t.text,
        });
    }
    try u.text(.{
        .x = c.x,
        .y = hintTop(s, u),
        .w = c.w,
        .h = 18,
    }, translated("Projects switch when they next start. A project's own choice comes first."), .{
        .size = 12,
        .color = t.text3,
    });
    try button(u, t, chooseRect(s, u), chooseLabel(), same(s.hover, .choose_publr), true);
    if (s.publr != null) try button(u, t, clearRect(s, u), clearLabel(), same(s.hover, .clear_publr), true);
}

/// "Publr Desktop 0.1.0", how its updates stand under it, and the button when there is one.
fn drawUpdates(u: *ui.Ui, s: State, t: *const Theme) !void {
    const r = updatesRow(s, u);
    const room: f32 = if (updateButton(s, u)) |b| b.w + 24 else 0;
    var buffer: [64]u8 = undefined;
    const name = std.fmt.bufPrint(&buffer, "Publr Desktop {s}", .{s.version}) catch "Publr Desktop";
    try u.text(.{
        .x = r.x,
        .y = r.y + 8,
        .w = r.w - room,
        .h = 18,
    }, name, .{
        .size = 14,
        .weight = 500,
        .color = t.text,
    });
    try u.text(.{
        .x = r.x,
        .y = r.y + 27,
        .w = r.w - room,
        .h = 16,
    }, s.update_line, .{
        .size = 12,
        .color = t.text2,
    });
    if (updateButton(s, u)) |b| try button(u, t, b, s.update_button, same(s.hover, .update), true);
}

/// "Projects on this Mac", whether they update by themselves, and the switch.
fn drawProjects(u: *ui.Ui, s: State, t: *const Theme) !void {
    const r = projectsRow(s, u);
    const b = projectsButton(s, u);
    try u.text(.{
        .x = r.x,
        .y = r.y + 8,
        .w = r.w - b.w - 24,
        .h = 18,
    }, translated("Projects on this Mac"), .{
        .size = 14,
        .weight = 500,
        .color = t.text,
    });
    try u.text(.{
        .x = r.x,
        .y = r.y + 27,
        .w = r.w - b.w - 24,
        .h = 16,
    }, if (s.projects_update) translated("Update to the Publr Cloud runs by themselves, backed up first") else translated("Stay on the Publr they run until you update them"), .{
        .size = 12,
        .color = t.text2,
    });
    try button(u, t, b, projectsLabel(s), same(s.hover, .projects_update), true);
}

/// A tool: its name, how it stands, and Connect (or a tick once it is connected).
fn drawTool(u: *ui.Ui, s: State, t: *const Theme, i: usize, tool: ai_tools.Row) !void {
    const r = toolRow(s, u, i);
    if (i > 0) try u.rect(.{
        .x = r.x,
        .y = r.y,
        .w = r.w,
        .h = 1,
    }, t.border, 0);
    // The words stop short of the button, however long it says.
    const room: f32 = if (toolButton(s, u, i)) |b| b.w + 24 else 40;
    try u.text(.{
        .x = r.x,
        .y = r.y + 8,
        .w = r.w - room,
        .h = 18,
    }, tool.tool.name(), .{
        .size = 14,
        .weight = 500,
        .color = t.text,
    });
    try u.text(.{
        .x = r.x,
        .y = r.y + 27,
        .w = r.w - room,
        .h = 16,
    }, tool.line, .{
        .size = 12,
        .color = if (tool.connected) t.running else t.text2,
    });
    if (toolButton(s, u, i)) |b| {
        try button(u, t, b, tool.button, same(s.hover, .{ .connect_tool = tool.tool }), true);
    } else if (tool.connected) {
        try u.icon(.{
            .x = r.x + r.w - 18,
            .y = r.y + (r.h - 16) / 2,
            .w = 16,
            .h = 16,
        }, icons.check, t.running);
    }
}

/// The bar over the page: where you are, as Home's says it.
fn drawHeader(u: *ui.Ui, s: State, t: *const Theme) !void {
    try u.rect(.{
        .x = s.left,
        .y = s.top,
        .w = s.width - s.left,
        .h = header_height,
    }, t.bg, 0);
    try u.rect(.{
        .x = s.left,
        .y = s.top + header_height - 1,
        .w = s.width - s.left,
        .h = 1,
    }, t.border, 0);
    try u.text(.{
        .x = s.left + pad,
        .y = s.top,
        .w = s.width - s.left - 2 * pad,
        .h = header_height,
    }, translated("Settings"), .{
        .size = 13,
        .weight = 500,
        .color = t.text,
    });
}

fn sectionTitle(u: *ui.Ui, t: *const Theme, c: ui.Rect, top: f32, text: []const u8) !void {
    try u.text(.{
        .x = c.x,
        .y = top,
        .w = c.w,
        .h = 20,
    }, text, .{
        .size = 15,
        .weight = 600,
        .color = t.text,
    });
}

fn smallLabel(u: *ui.Ui, t: *const Theme, c: ui.Rect, top: f32, text: []const u8) !void {
    try u.text(.{
        .x = c.x,
        .y = top,
        .w = c.w,
        .h = 16,
    }, text, .{
        .size = 12,
        .weight = 500,
        .color = t.text2,
    });
}

/// A path in a filled box, as a read-only field, leaving room for the row's button (`label`).
fn pathRow(u: *ui.Ui, t: *const Theme, r: ui.Rect, path: []const u8, label: []const u8) !void {
    const room = @max(120, rowButton(u, r, label).w + 16);
    try u.box(.{
        .x = r.x,
        .y = r.y + 4,
        .w = r.w - room,
        .h = r.h - 8,
    }, .{
        .fill = t.hover,
        .radius = 8,
    });
    try u.text(.{
        .x = r.x + 10,
        .y = r.y,
        .w = r.w - room - 20,
        .h = r.h,
    }, path, .{
        .size = 13,
        .color = t.text,
    });
}

fn button(u: *ui.Ui, t: *const Theme, r: ui.Rect, text: []const u8, hovered: bool, enabled: bool) !void {
    try u.box(r, .{
        .fill = if (hovered and enabled) t.hover else t.bg,
        .border = t.input,
        .radius = 8,
    });
    try u.text(r, text, .{
        .size = button_text.size,
        .weight = button_text.weight,
        .color = if (enabled) t.text else t.text3,
        .@"align" = .center,
    });
}

// The terminal AI tools start in: a row under the tools, a pill per terminal on this Mac.

/// One row when this Mac has more than Terminal to choose from.
fn terminalRows(s: State) usize {
    return if (s.terminals.len > 1) 1 else 0;
}

const terminal_text: ui.TextStyle = .{
    .size = 13,
    .weight = 500,
};

fn terminalText(s: State, i: usize, buf: []u8) []const u8 {
    const term = s.terminals[i];
    if (term != s.terminal_recommended) return term.name();
    return std.fmt.bufPrint(buf, "{s} \u{00b7} {s}", .{ term.name(), translated("Recommended") }) catch term.name();
}

fn terminalPill(s: State, u: *ui.Ui, i: usize) ui.Rect {
    const r = toolRow(s, u, s.tools.len);
    var x = r.x + 140;
    for (0..i) |before| {
        var other: [96]u8 = undefined;
        x += u.measure(terminalText(s, before, &other), terminal_text) + 26 + 6;
    }
    var buf: [96]u8 = undefined;
    return .{
        .x = x,
        .y = r.y + (r.h - 32) / 2,
        .w = u.measure(terminalText(s, i, &buf), terminal_text) + 26,
        .h = 32,
    };
}

/// "Terminal" and a pill per terminal, the one tools start in chosen.
fn drawTerminal(u: *ui.Ui, s: State, t: *const Theme) !void {
    if (terminalRows(s) == 0) return;
    const r = toolRow(s, u, s.tools.len);
    try u.text(.{
        .x = r.x,
        .y = r.y,
        .w = 130,
        .h = r.h,
    }, translated("Terminal"), .{
        .size = 14,
        .weight = 600,
        .color = t.text,
    });
    for (s.terminals, 0..) |term, i| {
        const p = terminalPill(s, u, i);
        const chosen = term == s.terminal;
        var buf: [96]u8 = undefined;
        try u.box(p, .{
            .fill = if (chosen) t.selected else if (same(s.hover, .{ .terminal = i })) t.hover else t.bg,
            .border = if (chosen) t.input else t.border,
            .radius = 16,
        });
        try u.text(p, terminalText(s, i, &buf), .{
            .size = terminal_text.size,
            .weight = terminal_text.weight,
            .color = if (chosen) t.text else t.text2,
            .@"align" = .center,
        });
    }
}
