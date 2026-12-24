const std = @import("std");
/// `InvalidPath` for a path `normalize` refuses.
pub const Error = error{ InvalidPath, OutOfMemory };
/// Always returns an owned slash-separated relative path. Refuses traversal
/// above the root, absolute paths, a drive (`C:` starting the path), a
/// backslash and NUL. A colon anywhere else is an ordinary byte.
pub fn normalize(gpa: std.mem.Allocator, raw: []const u8) Error![]const u8 {
    if (!valid(raw)) return error.InvalidPath;
    const out = try gpa.dupe(u8, raw);
    errdefer gpa.free(out);
    const len = try fold(out);
    // `./C:/x` spells a drive once it is folded.
    if (drive(out[0..len])) return error.InvalidPath;
    return if (len == out.len) out else try gpa.realloc(out, len);
}
/// Resolves `raw`'s empty, `.` and `..` parts in place and gives the length
/// left. What is kept never moves past where it was read.
fn fold(raw: []u8) error{InvalidPath}!usize {
    var len: usize = 0;
    var start: usize = 0;
    while (start < raw.len) {
        const end = std.mem.findScalarPos(u8, raw, start, '/') orelse raw.len;
        const part = raw[start..end];
        start = end + 1;
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) {
            if (len == 0) return error.InvalidPath;
            len = std.mem.findScalarLast(u8, raw[0..len], '/') orelse 0;
            continue;
        }
        if (len > 0) {
            raw[len] = '/';
            len += 1;
        }
        @memmove(raw[len..][0..part.len], part);
        len += part.len;
    }
    return len;
}
/// Whether `normalize` takes these bytes, before traversal is resolved.
pub fn valid(raw: []const u8) bool {
    if (raw.len > 0 and (raw[0] == '/' or raw[0] == '\\')) return false;
    if (drive(raw)) return false;
    return std.mem.findScalar(u8, raw, '\\') == null and std.mem.findScalar(u8, raw, 0) == null;
}
fn drive(p: []const u8) bool {
    return p.len >= 2 and std.ascii.isAlphabetic(p[0]) and p[1] == ':';
}
pub fn dir(p: []const u8) []const u8 {
    return if (std.mem.findScalarLast(u8, p, '/')) |i| p[0..i] else "";
}
pub fn base(p: []const u8) []const u8 {
    return if (std.mem.findScalarLast(u8, p, '/')) |i| p[i + 1 ..] else p;
}
pub fn within(root: []const u8, p: []const u8) bool {
    return root.len == 0 or std.mem.eql(u8, root, p) or (std.mem.startsWith(u8, p, root) and p.len > root.len and p[root.len] == '/');
}
pub fn directory(p: []const u8, depth: usize) []const u8 {
    const d = dir(p);
    if (depth == 0 or d.len == 0) return ".";
    var n: usize = 1;
    for (d, 0..) |c, i| if (c == '/') {
        if (n == depth) return d[0..i];
        n += 1;
    };
    return d;
}
