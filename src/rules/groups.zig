//! The groups a pattern puts files in: features, plugins, packages, by one
//! pattern for all of them.
const patterns_module = @import("patterns.zig");
const std = @import("std");
const sweep = @import("sweep");

pub const Grouping = struct {
    patterns: []const *const sweep.Pattern,
    /// Each group's number by its key, in the order files ask for them.
    ids: std.array_hash_map.String(void) = .empty,
    /// The group each path has, as edges ask for it.
    places: std.StringHashMapUnmanaged(?u32) = .empty,

    pub fn init(globs: *patterns_module.Globs, patterns: []const []const u8) sweep.CompileError!Grouping {
        return .{ .patterns = try globs.list(.path, patterns) };
    }
    /// The group of `path`, null outside every group.
    pub fn of(g: *Grouping, arena: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error!?u32 {
        const entry = try g.places.getOrPut(arena, path);
        if (entry.found_existing) return entry.value_ptr.*;
        entry.value_ptr.* = null;
        const name = key(g.patterns, path) orelse return null;
        const id: u32 = @intCast((try g.ids.getOrPut(arena, name)).index); // safe: no more groups than paths, which u32 counts.
        entry.value_ptr.* = id;
        return id;
    }
};

/// The shortest leading part of `path` one of `patterns` matches, or null. When
/// that is the file itself its extension is left out, all of it from the first
/// dot but a leading one, so `cart.zig`, `cart.test.ts` and what is under
/// `cart/` are one group.
pub fn key(patterns: []const *const sweep.Pattern, path: []const u8) ?[]const u8 {
    var end: usize = 0;
    while (std.mem.findScalarPos(u8, path, end, '/')) |slash| {
        if (patterns_module.anyOf(patterns, path[0..slash])) return path[0..slash];
        end = slash + 1;
    }
    if (!patterns_module.anyOf(patterns, path)) return null;
    // `end` is where the last component starts.
    const dot = std.mem.findScalarPos(u8, path, end + 1, '.') orelse path.len;
    return path[0..dot];
}
