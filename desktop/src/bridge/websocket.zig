//! WebSocket (RFC 6455) as the terminal bridge speaks it: the opening request read whole,
//! the handshake's answer, and frames (a client's are masked, the bridge's are not).

const std = @import("std");

pub const Opcode = enum(u4) {
    continuation = 0,
    text = 1,
    binary = 2,
    close = 8,
    ping = 9,
    pong = 10,
    _,
};

/// The opening request: what the bridge looks at.
pub const Request = struct {
    method: []const u8,
    /// The path and the query.
    target: []const u8,
    origin: ?[]const u8 = null,
    key: ?[]const u8 = null,
    version: ?[]const u8 = null,
    upgrade: bool = false,
    connection_upgrade: bool = false,

    /// A WebSocket handshake, not a plain HTTP request.
    pub fn isUpgrade(r: Request) bool {
        const version = r.version orelse return false;
        return r.upgrade and r.connection_upgrade and r.key != null and std.mem.eql(u8, version, "13");
    }

    /// The target's path, without its query.
    pub fn path(r: Request) []const u8 {
        const q = std.mem.indexOfScalar(u8, r.target, '?') orelse return r.target;
        return r.target[0..q];
    }
};

/// Where the request's head ends (after its blank line), or null while it has not.
pub fn headEnd(buf: []const u8) ?usize {
    const at = std.mem.indexOf(u8, buf, "\r\n\r\n") orelse return null;
    return at + 4;
}

pub fn parseRequest(head: []const u8) error{BadRequest}!Request {
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    const first = lines.next() orelse return error.BadRequest;
    var parts = std.mem.splitScalar(u8, first, ' ');
    const method = parts.next() orelse return error.BadRequest;
    const target = parts.next() orelse return error.BadRequest;
    const protocol = parts.next() orelse return error.BadRequest;
    if (!std.mem.startsWith(u8, protocol, "HTTP/1.")) return error.BadRequest;
    if (target.len == 0 or target[0] != '/') return error.BadRequest;

    var r: Request = .{
        .method = method,
        .target = target,
    };
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.BadRequest;
        const name = line[0..colon];
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "origin")) {
            r.origin = value;
        } else if (std.ascii.eqlIgnoreCase(name, "sec-websocket-key")) {
            r.key = value;
        } else if (std.ascii.eqlIgnoreCase(name, "sec-websocket-version")) {
            r.version = value;
        } else if (std.ascii.eqlIgnoreCase(name, "upgrade")) {
            r.upgrade = std.ascii.eqlIgnoreCase(value, "websocket");
        } else if (std.ascii.eqlIgnoreCase(name, "connection")) {
            var tokens = std.mem.splitScalar(u8, value, ',');
            while (tokens.next()) |token| {
                if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, token, " \t"), "upgrade")) r.connection_upgrade = true;
            }
        }
    }
    return r;
}

/// `Sec-WebSocket-Accept` for the client's key.
pub fn acceptKey(key: []const u8, out: *[28]u8) []const u8 {
    var sha: std.crypto.hash.Sha1 = .init(.{});
    sha.update(key);
    sha.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
    var digest: [20]u8 = undefined;
    sha.final(&digest);
    return std.base64.standard.Encoder.encode(out, &digest);
}

/// The value of `name` in the target's query, decoded into `out` (`%XX`, and `+` as a space,
/// as a browser's URLSearchParams reads it). Null when it is not there or does not fit.
pub fn queryValue(target: []const u8, name: []const u8, out: []u8) ?[]const u8 {
    const q = std.mem.indexOfScalar(u8, target, '?') orelse return null;
    var pairs = std.mem.splitScalar(u8, target[q + 1 ..], '&');
    while (pairs.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse pair.len;
        if (!std.mem.eql(u8, pair[0..eq], name)) continue;
        const raw = if (eq < pair.len) pair[eq + 1 ..] else "";
        return decode(raw, out);
    }
    return null;
}

fn decode(raw: []const u8, out: []u8) ?[]const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < raw.len) : (n += 1) {
        if (n == out.len) return null;
        switch (raw[i]) {
            '+' => {
                out[n] = ' ';
                i += 1;
            },
            '%' => {
                if (i + 3 > raw.len) return null;
                out[n] = std.fmt.parseInt(u8, raw[i + 1 .. i + 3], 16) catch return null;
                i += 3;
            },
            else => |ch| {
                out[n] = ch;
                i += 1;
            },
        }
    }
    return out[0..n];
}

/// A client's frame, unmasked where it lies.
pub const Frame = struct {
    fin: bool,
    opcode: Opcode,
    payload: []u8,
    /// Bytes of the buffer it took.
    len: usize,
};

pub const FrameError = error{
    /// A client's frames are always masked.
    Unmasked,
    TooLarge,
    /// Reserved bits, or a control frame fragmented or over 125 bytes.
    Protocol,
};

/// The first frame in `buf`, or null while it is not all there. Its payload is unmasked in
/// place.
pub fn parseFrame(buf: []u8, max_payload: usize) FrameError!?Frame {
    if (buf.len < 2) return null;
    const b0 = buf[0];
    const b1 = buf[1];
    if (b0 & 0x70 != 0) return error.Protocol;
    if (b1 & 0x80 == 0) return error.Unmasked;
    const fin = b0 & 0x80 != 0;
    const opcode: Opcode = @fromBackingInt(@intCast(@as(u4, @truncate(b0))));
    var n: u64 = b1 & 0x7f;
    var at: usize = 2;
    if (n == 126) {
        if (buf.len < 4) return null;
        n = std.mem.readInt(u16, buf[2..4], .big);
        at = 4;
    } else if (n == 127) {
        if (buf.len < 10) return null;
        n = std.mem.readInt(u64, buf[2..10], .big);
        at = 10;
    }
    if (@backingInt(opcode) >= 8 and (!fin or n > 125)) return error.Protocol;
    if (n > max_payload) return error.TooLarge;
    const size: usize = @intCast(n);
    if (buf.len < at + 4 + size) return null;
    const mask = buf[at..][0..4].*;
    at += 4;
    const payload = buf[at..][0..size];
    for (payload, 0..) |*b, i| b.* ^= mask[i % 4];
    return .{
        .fin = fin,
        .opcode = opcode,
        .payload = payload,
        .len = at + size,
    };
}

/// The head of an unmasked, final frame of `len` bytes.
pub fn frameHeader(out: *[10]u8, opcode: Opcode, len: usize) []const u8 {
    out[0] = 0x80 | @as(u8, @backingInt(opcode));
    if (len < 126) {
        out[1] = @intCast(len);
        return out[0..2];
    }
    if (len <= 0xffff) {
        out[1] = 126;
        std.mem.writeInt(u16, out[2..4], @intCast(len), .big);
        return out[0..4];
    }
    out[1] = 127;
    std.mem.writeInt(u64, out[2..10], len, .big);
    return out[0..10];
}

const testing = std.testing;

test "the handshake's accept key (RFC 6455's example)" {
    var out: [28]u8 = undefined;
    try testing.expectEqualStrings("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", acceptKey("dGhlIHNhbXBsZSBub25jZQ==", &out));
}

test "an opening request" {
    const head = "GET /pty?cols=80&rows=24&session=abc HTTP/1.1\r\n" ++
        "Host: 127.0.0.1:7342\r\n" ++
        "Connection: keep-alive, Upgrade\r\n" ++
        "upgrade: WebSocket\r\n" ++
        "Origin: chrome-extension://pglbjgoogeeiidalmpnbicncmkplpfad\r\n" ++
        "Sec-WebSocket-Version: 13\r\n" ++
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n";
    const end = headEnd(head).?;
    try testing.expectEqual(head.len, end);
    const r = try parseRequest(head[0..end]);
    try testing.expect(r.isUpgrade());
    try testing.expectEqualStrings("/pty", r.path());
    try testing.expectEqualStrings("chrome-extension://pglbjgoogeeiidalmpnbicncmkplpfad", r.origin.?);
    try testing.expectEqualStrings("dGhlIHNhbXBsZSBub25jZQ==", r.key.?);
}

test "a plain request is not an upgrade, and a broken one is refused" {
    const r = try parseRequest("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n");
    try testing.expect(!r.isUpgrade());
    try testing.expectEqual(null, r.origin);
    try testing.expectEqual(null, headEnd("GET / HTTP/1.1\r\nHost: x\r\n"));
    try testing.expectError(error.BadRequest, parseRequest("GET\r\n\r\n"));
    try testing.expectError(error.BadRequest, parseRequest("GET pty HTTP/1.1\r\n\r\n"));
    try testing.expectError(error.BadRequest, parseRequest("GET / HTTP/1.1\r\nno colon\r\n\r\n"));
}

test "query values are decoded" {
    var buf: [64]u8 = undefined;
    const target = "/pty?cols=80&cwd=%2FUsers%2Fme%2Fmy%20site&q=a+b&empty=&flag";
    try testing.expectEqualStrings("80", queryValue(target, "cols", &buf).?);
    try testing.expectEqualStrings("/Users/me/my site", queryValue(target, "cwd", &buf).?);
    try testing.expectEqualStrings("a b", queryValue(target, "q", &buf).?);
    try testing.expectEqualStrings("", queryValue(target, "empty", &buf).?);
    try testing.expectEqualStrings("", queryValue(target, "flag", &buf).?);
    try testing.expectEqual(null, queryValue(target, "rows", &buf));
    try testing.expectEqual(null, queryValue("/pty?x=%2", "x", &buf));
    var small: [2]u8 = undefined;
    try testing.expectEqual(null, queryValue(target, "cwd", &small));
}

/// A client's frame: masked with `mask`.
fn masked(buf: []u8, opcode: Opcode, fin: bool, mask: [4]u8, payload: []const u8) []u8 {
    var at: usize = 2;
    buf[0] = (if (fin) @as(u8, 0x80) else 0) | @as(u8, @backingInt(opcode));
    if (payload.len < 126) {
        buf[1] = 0x80 | @as(u8, @intCast(payload.len));
    } else {
        buf[1] = 0x80 | 126;
        std.mem.writeInt(u16, buf[2..4], @intCast(payload.len), .big);
        at = 4;
    }
    @memcpy(buf[at..][0..4], &mask);
    at += 4;
    for (payload, 0..) |b, i| buf[at + i] = b ^ mask[i % 4];
    return buf[0 .. at + payload.len];
}

test "client frames: masked, in pieces, too large, unmasked" {
    var buf: [512]u8 = undefined;
    const frame = masked(&buf, .text, true, .{ 1, 2, 3, 4 }, "{\"t\":\"in\",\"d\":\"ls\\r\"}");
    // Not all there yet.
    try testing.expectEqual(null, try parseFrame(frame[0..1], 1024));
    try testing.expectEqual(null, try parseFrame(frame[0 .. frame.len - 1], 1024));
    const f = (try parseFrame(frame, 1024)).?;
    try testing.expect(f.fin);
    try testing.expectEqual(Opcode.text, f.opcode);
    try testing.expectEqualStrings("{\"t\":\"in\",\"d\":\"ls\\r\"}", f.payload);
    try testing.expectEqual(frame.len, f.len);

    var long: [300]u8 = @splat('x');
    var buf2: [400]u8 = undefined;
    const big = masked(&buf2, .binary, false, .{ 9, 8, 7, 6 }, &long);
    const g = (try parseFrame(big, 1024)).?;
    try testing.expect(!g.fin);
    try testing.expectEqualSlices(u8, &long, g.payload);
    try testing.expectError(error.TooLarge, parseFrame(masked(&buf2, .binary, true, .{ 0, 0, 0, 0 }, &long), 100));

    var plain = [_]u8{ 0x81, 0x02, 'h', 'i' };
    try testing.expectError(error.Unmasked, parseFrame(&plain, 1024));
    var ping_frag = [_]u8{ 0x09, 0x80, 0, 0, 0, 0 };
    try testing.expectError(error.Protocol, parseFrame(&ping_frag, 1024));
}

test "frame headers for each length" {
    var out: [10]u8 = undefined;
    try testing.expectEqualSlices(u8, &.{ 0x82, 5 }, frameHeader(&out, .binary, 5));
    try testing.expectEqualSlices(u8, &.{ 0x81, 126, 0x01, 0x00 }, frameHeader(&out, .text, 256));
    try testing.expectEqualSlices(u8, &.{ 0x82, 127, 0, 0, 0, 0, 0, 1, 0, 0 }, frameHeader(&out, .binary, 65536));
}
