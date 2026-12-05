//! The welcome's last step, what the person is making: the kinds of app to start from, as
//! cards, the first picked, and one Create project button under them. The project is made and
//! started, then its admin opens in the browser on Build with the kind in its box (no app: on
//! the admin), where the person says what to build. Layout, hit testing and drawing together;
//! `welcome.zig` holds the state and the step's head.

const std = @import("std");
const platform = @import("platform");
const ui = @import("ui");
const icons = @import("publr_icons");
const Theme = @import("theme.zig").Theme;
const welcome = @import("welcome.zig");
const i18n = @import("i18n.zig");
const translated = i18n.translated;

const State = welcome.State;
const Target = welcome.Target;

const width: f32 = 720;
const card_height: f32 = 92;
const card_gap: f32 = 12;
/// Between the cards and the button.
const cards_gap: f32 = 20;
const button_height: f32 = 44;
/// Room under the button for why Create project failed.
const problem_step: f32 = 34;

/// How tall the step is under its head.
pub fn height(s: State) f32 {
    _ = s;
    return card_height + cards_gap + button_height + problem_step;
}

fn left(s: State) f32 {
    return (s.window_width - width) / 2;
}

fn cardCount(s: State) usize {
    return @max(1, @min(s.kinds.len, welcome.kinds_max));
}

fn cardRect(s: State, i: usize) ui.Rect {
    const n: f32 = @floatFromInt(cardCount(s));
    const w = (width - (n - 1) * card_gap) / n;
    return .{
        .x = left(s) + @as(f32, @floatFromInt(i)) * (w + card_gap),
        .y = welcome.bodyTop(s),
        .w = w,
        .h = card_height,
    };
}

fn belowTop(s: State) f32 {
    return welcome.bodyTop(s) + card_height + cards_gap;
}

/// The one button, under the cards.
fn createRect(s: State) ui.Rect {
    return .{
        .x = left(s),
        .y = belowTop(s),
        .w = width,
        .h = button_height,
    };
}

/// Under the step and the room for a problem: where the step's link goes.
pub fn bottom(s: State) f32 {
    return welcome.bodyTop(s) + height(s);
}

pub fn hit(s: State, u: *ui.Ui, x: f64, y: f64) Target {
    _ = u;
    if (s.building != null) return .none;
    for (0..@min(s.kinds.len, welcome.kinds_max)) |i| if (cardRect(s, i).contains(x, y)) return welcome.kindTarget(i);
    if (s.kinds.len == 0) return .none;
    return if (createRect(s).contains(x, y)) .confirm else .none;
}

pub fn draw(u: *ui.Ui, s: State, t: *const Theme, window: *platform.Window) !void {
    _ = window;
    try drawCards(u, s, t);
    if (s.kinds.len == 0) return;
    try drawCreate(u, s, t);
    if (s.build_problem) |problem| try u.text(.{
        .x = left(s),
        .y = belowTop(s) + button_height + 10,
        .w = width,
        .h = 18,
    }, problem, .{
        .size = 13,
        .weight = 500,
        .color = t.danger,
        .@"align" = .center,
    });
}

/// The one button, wide, as the welcome's main buttons are; its progress while the project is
/// made.
fn drawCreate(u: *ui.Ui, s: State, t: *const Theme) !void {
    const r = createRect(s);
    var fill = t.primary;
    if (s.building != null) fill.a = 0.35 else if (s.hover == .confirm) fill.a = 0.86;
    try u.rect(r, fill, 10);
    try u.text(r, s.building orelse translated("Create project"), .{
        .size = 14,
        .weight = 500,
        .color = t.on_primary,
        .@"align" = .center,
    });
}

/// The kinds side by side: each its name and line from the top, the one picked outlined with
/// a tick; "Loading…" or why they did not load while there are none.
fn drawCards(u: *ui.Ui, s: State, t: *const Theme) !void {
    if (s.kinds.len == 0) {
        const r = cardRect(s, 0);
        try u.box(r, .{
            .fill = t.bg,
            .border = t.border,
            .radius = 14,
        });
        return u.text(.{
            .x = r.x + 18,
            .y = r.y,
            .w = r.w - 36,
            .h = r.h,
        }, s.kinds_problem orelse translated("Loading\u{2026}"), .{
            .size = 13,
            .weight = 500,
            .color = if (s.kinds_problem != null) t.danger else t.text2,
            .@"align" = .center,
        });
    }
    for (s.kinds[0..@min(s.kinds.len, welcome.kinds_max)], 0..) |kind, i| {
        const r = cardRect(s, i);
        const chosen = s.kind == i;
        const over = s.hover == welcome.kindTarget(i);
        try u.box(r, .{
            .fill = if (chosen) t.sidebar else if (over) t.hover else t.bg,
            .border = if (chosen) t.text2 else t.border,
            .border_width = if (chosen) 1.5 else 1,
            .radius = 14,
        });
        try u.text(.{
            .x = r.x + 16,
            .y = r.y + 16,
            .w = r.w - 32 - 22,
            .h = 20,
        }, kind.label, .{
            .size = 15,
            .weight = 600,
            .color = t.text,
        });
        if (chosen) try u.icon(.{
            .x = r.x + r.w - 16 - 16,
            .y = r.y + 18,
            .w = 16,
            .h = 16,
        }, icons.check, t.text);
        try u.text(.{
            .x = r.x + 16,
            .y = r.y + 42,
            .w = r.w - 32,
            .h = r.h - 42 - 12,
        }, kind.description, .{
            .size = 13,
            .color = t.text2,
            .truncate = false,
            .valign = .top,
        });
    }
}
