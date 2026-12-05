//! What a place with nothing in it shows: Publr's empty state (the UI library's `Empty`),
//! drawn natively. A centred column: an icon in a round muted chip, the title, a sentence
//! under it, and a button when there is something to do. The full one stands in the middle
//! of its place; the compact one, for a small spot in a page, is a box with a dashed edge.

const std = @import("std");
const ui = @import("ui");
const Theme = @import("theme.zig").Theme;
const centred = @import("bar.zig").centred;

/// What it says, and its button.
pub const State = struct {
    /// A Publr icon for the chip (empty: no chip).
    icon: []const u8 = "",
    title: []const u8,
    description: []const u8 = "",
    /// The button's label (null: no button).
    action: ?[]const u8 = null,
    /// The button is the main one (dark), else the admin's white one.
    primary: bool = true,
    compact: bool = false,
    /// The pointer is on the button.
    hovered: bool = false,
};

const chip: f32 = 44;
const icon_size: f32 = 20;
const chip_gap: f32 = 16;
const title_height: f32 = 28;
const line_height: f32 = 20;
const description_gap: f32 = 8;
const description_max: f32 = 384;
const action_gap: f32 = 24;
const button_height: f32 = 36;
/// The compact box's room above and below its column.
const compact_pad: f32 = 40;
const side_pad: f32 = 16;

const title_style: ui.TextStyle = .{
    .size = 20,
    .weight = 600,
    .tracking = -0.3,
    .@"align" = .center,
};
const description_style: ui.TextStyle = .{
    .size = 14,
    .@"align" = .center,
    .truncate = false,
};
const button_style: ui.TextStyle = .{
    .size = 13,
    .weight = 500,
    .@"align" = .center,
};

fn descriptionWidth(w: f32) f32 {
    return @max(0, @min(description_max, w - 2 * side_pad));
}

/// How many lines the description takes at width `w` (a little room left for where the
/// words break).
fn lines(u: *ui.Ui, s: State, w: f32) f32 {
    if (s.description.len == 0 or w <= 0) return 0;
    const len = u.measure(s.description, description_style);
    if (len <= w) return 1;
    return @ceil(len * 1.15 / w);
}

/// The column's height, at width `w`.
fn columnHeight(u: *ui.Ui, s: State, w: f32) f32 {
    var h: f32 = title_height;
    if (s.icon.len > 0) h += chip + chip_gap;
    if (s.description.len > 0) h += description_gap + lines(u, s, descriptionWidth(w)) * line_height;
    if (s.action != null) h += action_gap + button_height;
    return h;
}

/// How tall a compact one stands at width `w`: its box.
pub fn height(u: *ui.Ui, s: State, w: f32) f32 {
    return columnHeight(u, s, w) + 2 * compact_pad;
}

/// Where the column starts in `r`: in the middle (the compact box holds it by its padding).
fn top(u: *ui.Ui, r: ui.Rect, s: State) f32 {
    if (s.compact) return r.y + compact_pad;
    return r.y + @max(side_pad, (r.h - columnHeight(u, s, r.w)) / 2);
}

/// The button's place in `r` (null: none).
pub fn actionRect(u: *ui.Ui, r: ui.Rect, s: State) ?ui.Rect {
    const label = s.action orelse return null;
    const w = u.measure(label, button_style) + 28;
    return .{
        .x = r.x + (r.w - w) / 2,
        .y = top(u, r, s) + columnHeight(u, s, r.w) - button_height,
        .w = w,
        .h = button_height,
    };
}

/// Whether `x`, `y` is on the button.
pub fn hit(u: *ui.Ui, r: ui.Rect, s: State, x: f64, y: f64) bool {
    const a = actionRect(u, r, s) orelse return false;
    return a.contains(x, y);
}

pub fn draw(u: *ui.Ui, t: *const Theme, r: ui.Rect, s: State) !void {
    if (s.compact) try u.box(r, .{
        .border = t.input,
        .dash = 4,
        .radius = 12,
    });
    var y = top(u, r, s);
    if (s.icon.len > 0) {
        const c: ui.Rect = .{
            .x = r.x + (r.w - chip) / 2,
            .y = y,
            .w = chip,
            .h = chip,
        };
        try u.rect(c, t.hover, chip / 2);
        try u.icon(centred(c, icon_size), s.icon, t.text);
        y += chip + chip_gap;
    }
    var title = title_style;
    title.color = t.text;
    try u.text(.{
        .x = r.x + side_pad,
        .y = y,
        .w = @max(0, r.w - 2 * side_pad),
        .h = title_height,
    }, s.title, title);
    y += title_height;
    if (s.description.len > 0) {
        const w = descriptionWidth(r.w);
        const h = lines(u, s, w) * line_height;
        var words = description_style;
        words.color = t.text2;
        try u.text(.{
            .x = r.x + (r.w - w) / 2,
            .y = y + description_gap,
            .w = w,
            .h = h,
        }, s.description, words);
    }
    const a = actionRect(u, r, s) orelse return;
    var label = button_style;
    if (s.primary) {
        var fill = t.primary;
        if (s.hovered) fill.a = 0.86;
        try u.rect(a, fill, 8);
        label.color = t.on_primary;
    } else {
        try u.box(a, .{
            .fill = if (s.hovered) t.hover else t.bg,
            .border = t.input,
            .radius = 8,
        });
        label.color = t.text;
    }
    try u.text(a, s.action.?, label);
}
