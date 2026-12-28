//! The rules that follow chains of edges, over the graph as adjacency arrays
//! labelled by edge index: transitive restrictions, cycles and reachability.
//! Everything here lives in the check's scratch.
const cycle_module = @import("../analysis/cycle.zig");
const walk = @import("../analysis/reach.zig");
const allowances_module = @import("allowances.zig");
const data = @import("data.zig");
const groups_module = @import("groups.zig");
const patterns_module = @import("patterns.zig");
const std = @import("std");
const sweep = @import("sweep");
const t = @import("../types.zig");
const Allowed = []const *allowances_module.Entry;
const Collector = data.Collector;
const Globs = patterns_module.Globs;

/// An ordered rule's patterns in order, compiled, each with its layer.
pub const Layering = struct {
    rule: data.OrderedLayers,
    patterns: []const Placed,
    /// The layer each path has, as edges ask for it.
    places: std.StringHashMapUnmanaged(usize) = .empty,
    const Placed = struct { at: usize, pattern: *const sweep.Pattern };

    pub fn init(arena: std.mem.Allocator, globs: *Globs, rule: data.OrderedLayers) sweep.CompileError!Layering {
        var patterns: std.ArrayList(Placed) = .empty;
        for (rule.layers, 0..) |item, i| for (item.patterns) |p| try patterns.append(arena, .{ .at = i, .pattern = try globs.get(.path, p) });
        return .{ .rule = rule, .patterns = patterns.items };
    }
    /// The first layer one of whose patterns names `path`.
    pub fn named(l: *const Layering, path: []const u8) ?usize {
        for (l.patterns) |p| if (p.pattern.matches(path)) return p.at;
        return null;
    }
    /// Each path's layer is found once, however many edges touch it.
    pub fn layer(l: *Layering, arena: std.mem.Allocator, path: []const u8) error{OutOfMemory}!usize {
        const entry = try l.places.getOrPut(arena, path);
        if (!entry.found_existing) entry.value_ptr.* = l.named(path) orelse l.rule.default_layer;
        return entry.value_ptr.*;
    }
};

pub const Walks = struct {
    arena: std.mem.Allocator,
    globs: *Globs,
    paths: []const []const u8,
    edges: []const t.Edge,
    forward: walk.Adjacency,
    backward: walk.Adjacency,

    pub fn init(arena: std.mem.Allocator, globs: *Globs, paths: []const []const u8, edges: []const t.Edge) error{OutOfMemory}!Walks {
        var ids: std.StringHashMapUnmanaged(u32) = .empty;
        if (paths.len >= std.math.maxInt(u32)) return error.OutOfMemory;
        try ids.ensureTotalCapacity(arena, @intCast(paths.len));
        for (paths, 0..) |path, i| ids.putAssumeCapacity(path, @intCast(i));
        const from = try arena.alloc(u32, edges.len);
        const to = try arena.alloc(u32, edges.len);
        for (edges, from, to) |e, *v, *w| {
            v.* = ids.get(e.from).?;
            w.* = ids.get(e.to).?;
        }
        return .{ .arena = arena, .globs = globs, .paths = paths, .edges = edges, .forward = try .init(arena, paths.len, from, to, true), .backward = try .init(arena, paths.len, to, from, true) };
    }
    /// The edges a rule's chains follow: those of its kind, less those in
    /// `allowed`.
    pub fn follow(w: *const Walks, kind: ?t.Kind, allowed: Allowed) error{OutOfMemory}![]const bool {
        const result = try w.arena.alloc(bool, w.edges.len);
        for (w.edges, result) |e, *dest| dest.* = (kind == null or kind.? == e.kind) and !allowances_module.allows(allowed, e);
        return result;
    }
    /// Takes the allowances of each edge on a chain the rule would follow had
    /// it none: from a file of `starts`, through files `passable` holds, to one
    /// of `targets`.
    fn take(w: *const Walks, allowed: Allowed, kind: ?t.Kind, starts: []const bool, passable: []const bool, targets: []const bool) error{OutOfMemory}!void {
        if (allowed.len == 0) return;
        const filter: walk.Filter = .{ .follow = try w.follow(kind, &.{}), .passable = passable };
        const dist = try w.arena.alloc(u32, w.paths.len);
        try walk.distances(w.arena, w.backward, targets, filter, dist);
        const seen = try w.arena.dupe(bool, starts);
        var queue: std.ArrayList(u32) = .empty;
        for (starts, 0..) |start, v| if (start) try queue.append(w.arena, @intCast(v)); // safe: `init` refuses more paths than u32 counts.
        var head: usize = 0;
        while (head < queue.items.len) : (head += 1) {
            const v = queue.items[head];
            for (w.forward.offsets[v]..w.forward.offsets[v + 1]) |k| {
                const next = w.forward.targets[k];
                if (dist[next] == walk.unreached or !filter.takes(w.forward, k)) continue;
                _ = allowances_module.take(allowed, w.edges[w.forward.label(k)]);
                if (seen[next] or !filter.through(next)) continue;
                seen[next] = true;
                try queue.append(w.arena, next);
            }
        }
    }
    /// Whether each path matches `pattern`.
    fn marks(w: *const Walks, pattern: []const u8) sweep.CompileError![]bool {
        const compiled = try w.globs.get(.path, pattern);
        const result = try w.arena.alloc(bool, w.paths.len);
        for (w.paths, result) |path, *dest| dest.* = compiled.matches(path);
        return result;
    }
    /// The finding of `rule` that the chain at `nodes` makes.
    fn report(w: *const Walks, out: *Collector, rule: anytype, reason: data.Violation.Reason, first: u32, nodes: []const u32) error{OutOfMemory}!void {
        try out.appendChain(rule, reason, .{ .edge = &w.edges[first], .path = w.paths[nodes[nodes.len - 1]] }, w.paths, nodes);
    }
    pub fn forbidden(w: *const Walks, out: *Collector, allowed: Allowed, r: data.EdgeRule) sweep.CompileError!void {
        const filter: walk.Filter = .{ .follow = try w.follow(r.kind, allowed) };
        const starts = try w.marks(r.from);
        const targets = try w.marks(r.to);
        // A chain ends at the first target it meets.
        const between_them = try w.arena.alloc(bool, w.paths.len);
        for (targets, between_them) |target, *through| through.* = !target;
        try w.take(allowed, r.kind, starts, between_them, targets);
        const dist = try w.arena.alloc(u32, w.paths.len);
        try walk.distances(w.arena, w.backward, targets, filter, dist);
        var nodes: std.ArrayList(u32) = .empty;
        for (starts, 0..) |start, v| if (start) {
            nodes.clearRetainingCapacity();
            const first = try walk.chain(w.arena, w.forward, dist, filter, @intCast(v), &nodes) orelse continue;
            try w.report(out, r, .forbidden, first, nodes.items);
        };
    }
    pub fn layers(w: *const Walks, out: *Collector, allowed: Allowed, layering: *const Layering) error{OutOfMemory}!void {
        const r = layering.rule;
        const place = try w.arena.alloc(?usize, w.paths.len);
        const passable = try w.arena.alloc(bool, w.paths.len);
        for (w.paths, place, passable) |path, *at, *through| {
            at.* = layering.named(path);
            through.* = at.* == null;
        }
        const filter: walk.Filter = .{ .follow = try w.follow(null, allowed), .passable = passable };
        // Distances to each layer's files, through unlayered files alone.
        const dist = try w.arena.alloc([]u32, r.layers.len);
        const targets = try w.arena.alloc(bool, w.paths.len);
        const below = try w.arena.alloc(bool, w.paths.len);
        for (dist, 0..) |*d, j| {
            for (place, targets, below) |at, *target, *low| {
                target.* = at == j;
                low.* = at != null and at.? < j;
            }
            try w.take(allowed, null, below, passable, targets);
            d.* = try w.arena.alloc(u32, w.paths.len);
            try walk.distances(w.arena, w.backward, targets, filter, d.*);
        }
        var nodes: std.ArrayList(u32) = .empty;
        for (place, 0..) |at, v| if (at) |low| for (low + 1..r.layers.len) |j| {
            nodes.clearRetainingCapacity();
            const first = try walk.chain(w.arena, w.forward, dist[j], filter, @intCast(v), &nodes) orelse continue;
            try w.report(out, r, .upward, first, nodes.items);
        };
    }
    /// For each file of a group and each other group it reaches, the shortest
    /// chain there through files of no group.
    pub fn independent(w: *const Walks, out: *Collector, allowed: Allowed, r: data.Independent, grouping: *groups_module.Grouping) error{OutOfMemory}!void {
        const group = try w.arena.alloc(?u32, w.paths.len);
        const passable = try w.arena.alloc(bool, w.paths.len);
        for (w.paths, group, passable) |path, *at, *through| {
            at.* = try grouping.of(w.arena, path);
            through.* = at.* == null;
        }
        const filter: walk.Filter = .{ .follow = try w.follow(r.kind, allowed), .passable = passable };
        const Found = struct {
            start: u32,
            group: usize,
            first: u32,
            nodes: []const u32,
            fn less(_: void, x: @This(), y: @This()) bool {
                return if (x.start != y.start) x.start < y.start else x.group < y.group;
            }
        };
        var found: std.ArrayList(Found) = .empty;
        const starts = try w.arena.alloc(bool, w.paths.len);
        const targets = try w.arena.alloc(bool, w.paths.len);
        const dist = try w.arena.alloc(u32, w.paths.len);
        // Groups are numbered by their first file, so theirs is a fixed order.
        for (0..grouping.ids.count()) |id| {
            for (group, starts, targets) |at, *start, *target| {
                target.* = at != null and at.? == id;
                start.* = at != null and at.? != id;
            }
            try w.take(allowed, r.kind, starts, passable, targets);
            try walk.distances(w.arena, w.backward, targets, filter, dist);
            for (starts, 0..) |start, v| if (start) {
                var nodes: std.ArrayList(u32) = .empty;
                const from: u32 = @intCast(v); // safe: `init` refuses more paths than u32 counts.
                const first = try walk.chain(w.arena, w.forward, dist, filter, from, &nodes) orelse continue;
                try found.append(w.arena, .{ .start = from, .group = id, .first = first, .nodes = nodes.items });
            };
        }
        std.mem.sort(Found, found.items, {}, Found.less);
        for (found.items) |f| try w.report(out, r, .sibling, f.first, f.nodes);
    }
    /// One finding for each component of the edges the rule follows that has a
    /// cycle through one of its files: the shortest.
    pub fn cycles(w: *const Walks, out: *Collector, allowed: Allowed, r: data.CycleRule) sweep.CompileError!void {
        const filter: walk.Filter = .{ .follow = try w.follow(r.kind, allowed) };
        const files = try w.marks(r.files);
        try w.takeCyclic(allowed, r.kind, files);
        const groups = try cycle_module.components(w.arena, w.forward, w.backward, filter);
        var search: cycle_module.Search = try .init(w.arena, w.forward, w.backward, filter, groups);
        var nodes: std.ArrayList(u32) = .empty;
        for (groups, 0..) |members, id| {
            if (!try search.shortest(id, members, files, &nodes)) continue;
            try w.report(out, r, .cycle, w.between(filter, nodes.items[0], nodes.items[1]), nodes.items);
        }
    }
    /// Takes the allowances of each edge among files that all reach each other,
    /// one of `files` among them, when none is allowed.
    fn takeCyclic(w: *const Walks, allowed: Allowed, kind: ?t.Kind, files: []const bool) error{OutOfMemory}!void {
        if (allowed.len == 0) return;
        const filter: walk.Filter = .{ .follow = try w.follow(kind, &.{}) };
        const group = try w.arena.alloc(usize, w.paths.len);
        const groups = try cycle_module.components(w.arena, w.forward, w.backward, filter);
        for (groups, 0..) |members, id| {
            for (members) |v| group[v] = id;
        }
        for (groups, 0..) |members, id| {
            for (members) |v| {
                if (files[v]) break;
            } else continue;
            for (members) |v| for (w.forward.offsets[v]..w.forward.offsets[v + 1]) |k| {
                if (group[w.forward.targets[k]] == id and filter.takes(w.forward, k)) _ = allowances_module.take(allowed, w.edges[w.forward.label(k)]);
            };
        }
    }
    /// The first followed edge from `v` to `next`, which the walk took.
    fn between(w: *const Walks, filter: walk.Filter, v: u32, next: u32) u32 {
        for (w.forward.offsets[v]..w.forward.offsets[v + 1]) |k| {
            if (w.forward.targets[k] == next and filter.takes(w.forward, k)) return w.forward.label(k);
        }
        unreachable; // unreachable: a cycle's steps are edges the filter follows.
    }
    pub fn unreached(w: *const Walks, out: *Collector, r: data.Reachable) sweep.CompileError!void {
        const files = try w.globs.get(.path, r.files);
        const reached = try w.arena.alloc(bool, w.paths.len);
        @memset(reached, false);
        var queue: std.ArrayList(u32) = .empty;
        const entries = try w.globs.list(.path, r.entries);
        for (w.paths, 0..) |path, v| if (patterns_module.anyOf(entries, path)) {
            reached[v] = true;
            try queue.append(w.arena, @intCast(v));
        };
        var head: usize = 0;
        while (head < queue.items.len) : (head += 1) {
            const v = queue.items[head];
            for (w.forward.offsets[v]..w.forward.offsets[v + 1]) |k| {
                const next = w.forward.targets[k];
                if (reached[next] or (r.kind != null and w.edges[w.forward.labels[k]].kind != r.kind.?)) continue;
                reached[next] = true;
                try queue.append(w.arena, next);
            }
        }
        for (w.paths, reached) |path, mark| if (!mark and files.matches(path)) try out.append(r, .unreached, .{ .path = path });
    }
};
