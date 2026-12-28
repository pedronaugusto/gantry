//! The rules about one file and what it is joined to: that it imports
//! something, and how many files it imports or is imported by.
const chains_module = @import("chains.zig");
const data = @import("data.zig");
const patterns_module = @import("patterns.zig");
const reach = @import("../analysis/reach.zig");
const std = @import("std");
const sweep = @import("sweep");
const t = @import("../types.zig");
const anyOf = patterns_module.anyOf;
const Collector = data.Collector;
const Globs = patterns_module.Globs;

/// A set of paths.
const Paths = std.StringHashMapUnmanaged(void);

/// The files that name one of the rule's raw targets in an import of its kind.
fn naming(arena: std.mem.Allocator, globs: *Globs, references: []const t.Reference, r: data.MustImport) sweep.CompileError!Paths {
    var found: Paths = .empty;
    if (r.targets.len == 0) return found;
    const targets = try globs.list(.name, r.targets);
    for (references) |ref| {
        if ((r.kind == null or r.kind.? == ref.kind) and anyOf(targets, ref.name)) try found.put(arena, ref.from, {});
    }
    return found;
}

/// A finding for each file `from` matches that imports nothing the rule asks
/// for. `walks` is there when the rule is transitive.
pub fn mustImport(arena: std.mem.Allocator, globs: *Globs, g: anytype, walks: ?chains_module.Walks, r: data.MustImport, out: *Collector) sweep.CompileError!void {
    const from = try globs.get(.path, r.from);
    const except = try globs.list(.path, r.except_from);
    const to = try globs.list(.path, r.to);
    var met = try naming(arena, globs, g.references(), r);
    if (r.transitive) {
        const w = walks.?;
        const targets = try arena.alloc(bool, w.paths.len);
        for (w.paths, targets) |path, *target| target.* = met.contains(path) or anyOf(to, path);
        const dist = try arena.alloc(u32, w.paths.len);
        try reach.distances(arena, w.backward, targets, .{ .follow = try w.follow(r.kind, &.{}) }, dist);
        for (w.paths, dist) |path, steps| if (steps != reach.unreached) try met.put(arena, path, {});
    } else for (g.edges()) |e| {
        if ((r.kind == null or r.kind.? == e.kind) and anyOf(to, e.to)) try met.put(arena, e.from, {});
    }
    for (g.paths()) |path| {
        if (!from.matches(path) or anyOf(except, path) or anyOf(to, path) or met.contains(path)) continue;
        try out.append(r, .unmet, .{ .path = path });
    }
}

/// A finding for each count of a file that is outside the rule's limits.
pub fn limit(arena: std.mem.Allocator, globs: *Globs, g: anytype, r: data.Limit, out: *Collector) sweep.CompileError!void {
    const files = try globs.get(.path, r.files);
    const others = try globs.get(.path, r.others);
    const Counts = struct { dependents: usize = 0, dependencies: usize = 0 };
    var counts: std.StringHashMapUnmanaged(Counts) = .empty;
    for (g.paths()) |path| if (files.matches(path)) try counts.put(arena, path, .{});
    // Edges of several kinds between two files are neighbours: they count once.
    var last: ?t.Edge = null;
    for (g.edges()) |e| {
        if ((r.kind != null and r.kind.? != e.kind) or std.mem.eql(u8, e.from, e.to)) continue;
        if (last) |l| if (std.mem.eql(u8, l.from, e.from) and std.mem.eql(u8, l.to, e.to)) continue;
        last = e;
        if (counts.getPtr(e.from)) |c| if (others.matches(e.to)) {
            c.dependencies += 1;
        };
        if (counts.getPtr(e.to)) |c| if (others.matches(e.from)) {
            c.dependents += 1;
        };
    }
    for (g.paths()) |path| {
        const c = counts.get(path) orelse continue;
        if (outside(c.dependents, r.min_dependents, r.max_dependents)) |bound| try out.append(r, .dependents, .{ .path = path, .measure = data.Measure{ .count = c.dependents, .limit = bound } });
        if (outside(c.dependencies, 0, r.max_dependencies)) |bound| try out.append(r, .dependencies, .{ .path = path, .measure = data.Measure{ .count = c.dependencies, .limit = bound } });
    }
}
/// The limit `count` is under or over, or null.
fn outside(count: usize, least: usize, most: ?usize) ?usize {
    if (count < least) return least;
    return if (most != null and count > most.?) most else null;
}
