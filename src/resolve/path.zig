//! Join repository-relative names without turning absolute names into relative ones.
const std = @import("std");
const path = @import("../path.zig");

/// The normalized path of `name` and `suffix` under `root`. Everything else it
/// allocates is freed newest first, so an arena takes it back.
pub fn join(gpa: std.mem.Allocator, root: []const u8, name: []const u8, suffix: []const u8) error{ InvalidPath, OutOfMemory }![]const u8 {
    const raw = try spell(gpa, root, name, suffix);
    defer gpa.free(raw);
    return path.normalize(gpa, raw);
}
/// The path `join` normalizes, as spelled.
pub fn spell(gpa: std.mem.Allocator, root: []const u8, name: []const u8, suffix: []const u8) error{ InvalidPath, OutOfMemory }![]const u8 {
    if (name.len > 0 and name[0] == '/') return error.InvalidPath;
    const separator: []const u8 = if (root.len == 0) "" else "/";
    return std.mem.concat(gpa, u8, &.{ root, separator, name, suffix });
}
