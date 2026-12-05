//! "Busy": a command is running in the shell and producing output. It comes from the OSC 133
//! marks the bridge's zdotdir adds around every command (C = started, D = finished), refined
//! for TUIs (an agent is one long command) so that only real work counts:
//!   - output within `echo_ms` of the person's own keystrokes, or of a resize, is echo or
//!     repaint, not work;
//!   - busy starts only once counted output has been arriving for `onset_ms`;
//!   - busy ends after `quiet_ms` without counted output (an agent waiting for input), or at
//!     the D mark.

const std = @import("std");

pub const quiet_ms: i64 = 1500;
pub const onset_ms: i64 = 700;
pub const echo_ms: i64 = 400;

const mark = "\x1b]133;";
/// Long before any clock reading, without overflowing a difference.
const long_ago: i64 = -(1 << 40);

pub const Busy = struct {
    busy: bool = false,
    /// Between a C mark and a D mark.
    running: bool = false,
    /// Since when counted output has been arriving.
    active_since: ?i64 = null,
    /// When busy ends unless more output comes.
    quiet_at: ?i64 = null,
    last_user: i64 = long_ago,
    last_resize: i64 = long_ago,
    /// The end of the last output, where a mark may have started: one byte short of a whole
    /// one, so no mark is read twice.
    tail: [mark.len]u8 = undefined,
    tail_len: usize = 0,

    /// The person typed.
    pub fn typed(b: *Busy, now: i64) void {
        b.last_user = now;
    }

    pub fn resized(b: *Busy, now: i64) void {
        b.last_resize = now;
    }

    /// The shell printed `data`. True when busy changed.
    pub fn output(b: *Busy, now: i64, data: []const u8) bool {
        const marked = b.scan(data);
        if (!b.running) {
            b.active_since = null;
            b.quiet_at = null;
            return b.set(false);
        }
        // The prompt / command boundary is not output of the command.
        if (marked) b.active_since = null;
        if (now - b.last_user < echo_ms or now - b.last_resize < echo_ms) return false;
        const since = b.active_since orelse now;
        b.active_since = since;
        b.quiet_at = now + quiet_ms;
        if (now - since >= onset_ms) return b.set(true);
        return false;
    }

    /// Time passed. True when busy changed.
    pub fn tick(b: *Busy, now: i64) bool {
        const at = b.quiet_at orelse return false;
        if (now < at) return false;
        b.quiet_at = null;
        b.active_since = null;
        return b.set(false);
    }

    /// When `tick` next has something to do.
    pub fn deadline(b: *const Busy) ?i64 {
        return b.quiet_at;
    }

    fn set(b: *Busy, busy: bool) bool {
        if (b.busy == busy) return false;
        b.busy = busy;
        return true;
    }

    /// Reads the C and D marks in `data`, the last tail before it; true when there was one.
    fn scan(b: *Busy, data: []const u8) bool {
        var marked = false;
        var window: [mark.len + mark.len]u8 = undefined;
        // A mark that started in the tail ends within the first bytes of `data`.
        const head = data[0..@min(data.len, mark.len)];
        @memcpy(window[0..b.tail_len], b.tail[0..b.tail_len]);
        @memcpy(window[b.tail_len..][0..head.len], head);
        marked = b.marks(window[0 .. b.tail_len + head.len]) or marked;
        marked = b.marks(data) or marked;
        // Keep up to a mark's length less one, so a whole mark is never kept.
        const all = window[0 .. b.tail_len + head.len];
        const from_data = data.len >= mark.len;
        const source = if (from_data) data[data.len - mark.len ..] else all[all.len -| mark.len..];
        b.tail_len = source.len;
        @memcpy(b.tail[0..source.len], source);
        return marked;
    }

    fn marks(b: *Busy, text: []const u8) bool {
        var marked = false;
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, text, from, mark)) |at| {
            const kind_at = at + mark.len;
            if (kind_at >= text.len) break;
            switch (text[kind_at]) {
                'C' => {
                    b.running = true;
                    marked = true;
                },
                'D' => {
                    b.running = false;
                    marked = true;
                },
                else => {},
            }
            from = kind_at;
        }
        return marked;
    }
};

const testing = std.testing;

test "a command's output makes it busy after the onset, quiet ends it" {
    var b: Busy = .{};
    // Output before any command (the prompt) is not work.
    try testing.expect(!b.output(0, "prompt$ "));
    try testing.expect(!b.busy);
    try testing.expect(!b.output(1000, "\x1b]133;C\x07"));
    try testing.expect(b.running);
    try testing.expect(!b.output(1100, "line 1\n"));
    try testing.expect(!b.output(1500, "line 2\n"));
    try testing.expect(b.output(1800, "line 3\n"));
    try testing.expect(b.busy);
    try testing.expectEqual(@as(?i64, 1800 + quiet_ms), b.deadline());
    try testing.expect(!b.tick(1800 + quiet_ms - 1));
    try testing.expect(b.tick(1800 + quiet_ms));
    try testing.expect(!b.busy);
    try testing.expectEqual(null, b.deadline());
}

test "the D mark ends it at once" {
    var b: Busy = .{};
    _ = b.output(0, "\x1b]133;C\x07");
    _ = b.output(100, "x");
    try testing.expect(b.output(900, "y"));
    try testing.expect(b.output(950, "done\x1b]133;D;0\x07\x1b]133;A\x07$ "));
    try testing.expect(!b.busy);
    try testing.expect(!b.running);
}

test "echo of keystrokes and repaint after a resize do not count" {
    var b: Busy = .{};
    _ = b.output(0, "\x1b]133;C\x07");
    var t: i64 = 1000;
    while (t < 3000) : (t += 100) {
        b.typed(t);
        try testing.expect(!b.output(t + 10, "k"));
    }
    b.resized(5000);
    try testing.expect(!b.output(5100, "repaint"));
    try testing.expect(!b.output(5300, "repaint"));
    try testing.expect(!b.busy);
}

test "marks split across chunks are read once" {
    var b: Busy = .{};
    _ = b.output(0, "abc\x1b]13");
    try testing.expect(!b.running);
    _ = b.output(10, "3;C\x07");
    try testing.expect(b.running);
    // The tail holds part of the mark; read again it would restart the count at 100.
    _ = b.output(100, "work");
    try testing.expectEqual(@as(?i64, 10), b.active_since);
    _ = b.output(200, "\x1b");
    _ = b.output(210, "]133;D;0\x07");
    try testing.expect(!b.running);
}
