//! The welcome's last step, what the person is making. First the kinds of app to start from,
//! as cards, the first picked. Under them, what the picked kind asks, as Publr declares it:
//! a composer with a large box for a description in the person's words, or a row per short
//! answer (the address of a site to move), and in its bottom bar the AI tool it goes to
//! ("Build with" a connected tool) and a round send button. What is asked is for the tool:
//! with no app, or with no tool connected (built by hand), nothing is asked: one Create
//! project button, and the project opens on its admin. Layout, hit testing and drawing
//! together; `welcome.zig` holds the state and the step's head.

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
const Input = welcome.Input;

const width: f32 = 720;
const card_height: f32 = 92;
const card_gap: f32 = 12;
/// Between the cards and what the kind asks.
const cards_gap: f32 = 20;
const composer_pad: f32 = 18;
/// A description's box, and a short answer's row.
const area_height: f32 = 96;
const row_height: f32 = 52;
const row_label_width: f32 = 190;
/// The composer's bottom bar: the chooser and the send button.
const bar_height: f32 = 36;
const send_size: f32 = 36;
const pill_height: f32 = 32;
const pill_gap: f32 = 6;
const label_gap: f32 = 10;
const button_height: f32 = 44;
/// Room under the composer for why Build failed.
const problem_step: f32 = 34;

const pill_text: ui.TextStyle = .{
    .size = 13,
    .weight = 500,
};

fn inputs(s: State) []const Input {
    const kind = welcome.picked(s) orelse return &.{};
    return kind.inputs[0..@min(kind.inputs.len, welcome.inputs_max)];
}

/// Nothing to ask: no app, or no AI tool to hand the answers to (built by hand). One Create
/// project button instead of the composer.
fn none(s: State) bool {
    return !welcome.asks(s);
}

fn inputHeight(input: Input) f32 {
    return if (input.multiline) area_height else row_height;
}

/// The composer: its inputs, then its bar.
fn composerHeight(s: State) f32 {
    var h: f32 = composer_pad / 2;
    for (inputs(s)) |input| h += inputHeight(input);
    return h + 12 + bar_height + 12;
}

/// How tall the step is under its head.
pub fn height(s: State) f32 {
    const below = if (none(s)) button_height else composerHeight(s);
    return card_height + cards_gap + below + problem_step;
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

fn composerRect(s: State) ui.Rect {
    return .{
        .x = left(s),
        .y = belowTop(s),
        .w = width,
        .h = composerHeight(s),
    };
}

/// The i-th input's place in the composer: the whole row, its label on the left for a short
/// answer.
fn inputRect(s: State, i: usize) ui.Rect {
    const c = composerRect(s);
    var y = c.y + composer_pad / 2;
    for (inputs(s)[0..i]) |input| y += inputHeight(input);
    return .{
        .x = c.x,
        .y = y,
        .w = c.w,
        .h = inputHeight(inputs(s)[i]),
    };
}

/// No app's one button, under the cards.
fn createRect(s: State) ui.Rect {
    return .{
        .x = left(s),
        .y = belowTop(s),
        .w = width,
        .h = button_height,
    };
}

fn barY(s: State) f32 {
    const c = composerRect(s);
    return c.y + c.h - 12 - bar_height;
}

fn sendRect(s: State) ui.Rect {
    const c = composerRect(s);
    return .{
        .x = c.x + c.w - 12 - send_size,
        .y = barY(s),
        .w = send_size,
        .h = send_size,
    };
}

fn chooserLabel() []const u8 {
    return translated("Build with");
}

/// The i-th pill's words: a connected tool's name.
fn pillLabel(s: State, i: usize) []const u8 {
    std.debug.assert(i < s.builders.len);
    return s.builders[i].name();
}

/// The i-th pill in the bar, after "Build with": one per connected tool.
fn pillRect(s: State, u: *ui.Ui, i: usize) ?ui.Rect {
    if (i >= s.builders.len) return null;
    var x = composerRect(s).x + composer_pad + u.measure(chooserLabel(), pill_text) + label_gap;
    for (0..i) |before| x += u.measure(pillLabel(s, before), pill_text) + 26 + pill_gap;
    return .{
        .x = x,
        .y = barY(s) + (bar_height - pill_height) / 2,
        .w = u.measure(pillLabel(s, i), pill_text) + 26,
        .h = pill_height,
    };
}

fn pillTarget(s: State, i: usize) Target {
    return welcome.toolTarget(s.builders[i]);
}

fn pillChosen(s: State, i: usize) bool {
    return s.builder == s.builders[i];
}

/// Under the step and the room for a problem: where the step's link goes.
pub fn bottom(s: State) f32 {
    return welcome.bodyTop(s) + height(s);
}

pub fn hit(s: State, u: *ui.Ui, x: f64, y: f64) Target {
    if (s.building != null) return .none;
    for (0..@min(s.kinds.len, welcome.kinds_max)) |i| if (cardRect(s, i).contains(x, y)) return welcome.kindTarget(i);
    if (s.kinds.len == 0) return .none;
    if (none(s)) return if (createRect(s).contains(x, y)) .confirm else .none;
    if (sendRect(s).contains(x, y)) return .confirm;
    for (0..s.builders.len) |i| if (pillRect(s, u, i)) |p| if (p.contains(x, y)) return pillTarget(s, i);
    for (0..inputs(s).len) |i| if (inputRect(s, i).contains(x, y)) return welcome.inputTarget(i);
    return .none;
}

pub fn draw(u: *ui.Ui, s: State, t: *const Theme, window: *platform.Window) !void {
    try drawCards(u, s, t);
    if (s.kinds.len == 0) return;
    if (none(s)) {
        try drawCreate(u, s, t);
    } else {
        try drawComposer(u, s, t, window);
    }
    if (s.build_problem) |problem| try u.text(.{
        .x = left(s),
        .y = belowTop(s) + (if (none(s)) button_height else composerHeight(s)) + 10,
        .w = width,
        .h = 18,
    }, problem, .{
        .size = 13,
        .weight = 500,
        .color = t.danger,
        .@"align" = .center,
    });
}

/// No app: the one button, wide, as the welcome's main buttons are.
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

/// The composer's box, each input in it, and its bar.
fn drawComposer(u: *ui.Ui, s: State, t: *const Theme, window: *platform.Window) !void {
    const c = composerRect(s);
    try u.box(c, .{
        .fill = t.sidebar,
        .border = t.border,
        .radius = 18,
    });
    const typing = s.building == null;
    for (inputs(s), 0..) |input, i| {
        const r = inputRect(s, i);
        const focused = typing and s.focus == i;
        if (input.multiline) {
            try ui.TextArea.draw(&s.fields[i], u, .{
                .x = r.x + composer_pad,
                .y = r.y + 8,
                .w = r.w - 2 * composer_pad,
                .h = r.h - 8,
            }, .{
                .text = t.text,
                .placeholder = t.text3,
                .selection = t.select,
                .caret = t.text,
                .size = 16,
            }, focused, input.placeholder, window);
        } else {
            try drawRow(u, s, t, window, i, input, focused);
        }
    }
    try drawBar(u, s, t);
}

/// A short answer: its label on the left, the field filling the rest, a line under it.
fn drawRow(u: *ui.Ui, s: State, t: *const Theme, window: *platform.Window, i: usize, input: Input, focused: bool) !void {
    const r = inputRect(s, i);
    try u.text(.{
        .x = r.x + composer_pad,
        .y = r.y,
        .w = row_label_width - 12,
        .h = r.h,
    }, input.label, .{
        .size = 14,
        .weight = 500,
        .color = t.text2,
    });
    try s.fields[i].draw(u, .{
        .x = r.x + composer_pad + row_label_width - 10,
        .y = r.y + 6,
        .w = r.w - 2 * composer_pad - row_label_width + 10,
        .h = r.h - 12,
    }, .{
        .text = t.text,
        .placeholder = t.text3,
        .background = t.sidebar,
        .border = t.sidebar,
        .focus = t.sidebar,
        .selection = t.select,
        .caret = t.text,
        .size = 15,
        .radius = 8,
    }, focused, input.placeholder, window);
    try u.rect(.{
        .x = r.x + composer_pad,
        .y = r.y + r.h - 1,
        .w = r.w - 2 * composer_pad,
        .h = 1,
    }, t.border, 0);
}

/// "Build with" and its pills on the left; the send button, or its progress, on the right.
fn drawBar(u: *ui.Ui, s: State, t: *const Theme) !void {
    const c = composerRect(s);
    const y = barY(s);
    try u.text(.{
        .x = c.x + composer_pad,
        .y = y + (bar_height - 16) / 2,
        .w = 120,
        .h = 16,
    }, chooserLabel(), .{
        .size = pill_text.size,
        .weight = pill_text.weight,
        .color = t.text3,
    });
    for (0..s.builders.len) |i| {
        const p = pillRect(s, u, i) orelse continue;
        const chosen = pillChosen(s, i);
        try u.box(p, .{
            .fill = if (chosen) t.selected else if (s.hover == pillTarget(s, i)) t.hover else t.sidebar,
            .border = if (chosen) t.input else t.border,
            .radius = pill_height / 2,
        });
        try u.text(p, pillLabel(s, i), .{
            .size = pill_text.size,
            .weight = pill_text.weight,
            .color = if (chosen) t.text else t.text2,
            .@"align" = .center,
        });
    }

    const r = sendRect(s);
    if (s.building) |words| {
        const w = u.measure(words, pill_text);
        try u.text(.{
            .x = r.x - 12 - w,
            .y = y + (bar_height - 16) / 2,
            .w = w + 4,
            .h = 16,
        }, words, .{
            .size = pill_text.size,
            .weight = pill_text.weight,
            .color = t.text2,
        });
    }
    var fill = t.primary;
    if (!welcome.ready(s)) fill.a = 0.3 else if (s.hover == .confirm) fill.a = 0.86;
    try u.rect(r, fill, send_size / 2);
    try u.icon(.{
        .x = r.x + 9,
        .y = r.y + 9,
        .w = 18,
        .h = 18,
    }, icons.arrow_up, t.on_primary);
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
