//! A graph owns every path and slice it exposes until deinit.
const data_module = @import("../rules/data.zig");
const build_module = @import("../lang/go/build.zig");
const diagnostic_module = @import("../scan/diagnostic.zig");
const path_module = @import("../path.zig");
const patterns_module = @import("../rules/patterns.zig");
const reach_module = @import("../analysis/reach.zig");
const std = @import("std");
const aegis = @import("aegis");
const t = @import("../types.zig");
const Storage = @This();
allocator: std.mem.Allocator,
arena: std.heap.ArenaAllocator,
paths: []const []const u8 = &.{},
edges: []const t.Edge = &.{},
dependencies: []const t.Dependency = &.{},
/// The packages the manifests are of, for those that name one.
packages: []const Package = &.{},
references: []const t.Reference = &.{},
unsupported: []const t.UnsupportedReference = &.{},
tokens: []const t.Token = &.{},
/// The tokens the scan recorded occurrences for.
scanned_tokens: []const ScannedToken = &.{},
/// Whether the scan read manifest declarations, which dependency rules need.
manifests: bool = false,
/// Selected files for which the caller returned null; never silently omitted.
unread: []const []const u8 = &.{},
/// Selected files read but not usable as their format.
invalid: []const diagnostic_module.InvalidFile = &.{},
go_files: []const build_module.File = &.{},
files: std.StringHashMapUnmanaged(void) = .empty,

/// What building a graph from paths fails with: a path `path.normalize` refuses, or memory.
pub const InitError = error{ InvalidPath, OutOfMemory };
/// `InitError`, an endpoint that is not among the paths, a zero count, or
/// counts that merge past `usize`.
pub const FromEdgesError = error{ InvalidPath, UnknownPath, InvalidCount, CountOverflow, OutOfMemory };
/// What aggregating a graph into directories fails with.
pub const AggregateError = error{ InvalidPath, CountOverflow, OutOfMemory };
/// What taking a graph's neighbourhood fails with: a pattern sweep refuses, or memory.
pub const NeighboursError = error{ InvalidPattern, PatternTooLong, OutOfMemory };
/// What coalescing pending scan edges fails with: more paths than a node position holds, or a count past `usize`.
pub const CoalesceError = error{ CountOverflow, OutOfMemory };
pub fn init(gpa: std.mem.Allocator, paths: []const []const u8) InitError!*Storage {
    return initTracked(gpa, paths, null);
}
pub fn initTracked(gpa: std.mem.Allocator, paths: []const []const u8, progress: ?*diagnostic_module.Progress) InitError!*Storage {
    const g = try gpa.create(Storage);
    g.* = .{ .allocator = gpa, .arena = .init(gpa) };
    errdefer g.deinit();
    const a = g.arena.allocator();
    var list: std.ArrayList([]const u8) = .empty;
    for (paths) |raw| {
        if (progress) |current| current.at(.paths, raw);
        const path = try path_module.normalize(a, raw);
        if (path.len == 0) return error.InvalidPath;
        const entry = try g.files.getOrPut(a, path);
        if (!entry.found_existing) try list.append(a, path);
    }
    if (progress) |current| current.at(.paths, null);
    std.mem.sort([]const u8, list.items, {}, t.stringsLess);
    g.paths = try list.toOwnedSlice(a);
    aegis.assert.invariant(g.paths.len == g.files.count(), "every file has its path");
    return g;
}
/// The package a manifest is of, by the name its imports use (`manifests.Declarations.name`).
pub const Package = struct { manifest: []const u8, name: []const u8 };
pub const ScannedToken = struct { kind: t.Token.Kind, text: []const u8 };
/// Whether the scan recorded every token `rule` names.
pub fn scannedFor(g: *const Storage, rule: data_module.TokenRule) bool {
    for (rule.tokens) |token| {
        for (g.scanned_tokens) |scanned| {
            if (scanned.kind == rule.kind and std.mem.eql(u8, scanned.text, token)) break;
        } else return false;
    }
    for (rule.sequences) |sequence| {
        for (g.scanned_tokens) |scanned| {
            if (scanned.kind != .sequence) continue;
            var parts = std.mem.splitScalar(u8, scanned.text, ' ');
            for (sequence) |part| {
                if (!std.mem.eql(u8, part, parts.next() orelse break)) break;
            } else if (parts.next() == null) break;
        } else return false;
    }
    return true;
}
pub fn deinit(g: *Storage) void {
    const gpa = g.allocator;
    g.arena.deinit();
    defer gpa.destroy(g);
    g.* = undefined;
}
/// Build a graph from caller edges. Endpoints must be among paths.
pub fn fromEdges(gpa: std.mem.Allocator, paths: []const []const u8, edges: []const t.Edge) FromEdgesError!*Storage {
    const g = try init(gpa, paths);
    errdefer g.deinit();
    const a = g.arena.allocator();
    const owned = try a.alloc(t.Edge, edges.len);
    for (edges, owned) |edge, *dest| {
        if (edge.count == t.ReferenceCount.fromRaw(0)) return error.InvalidCount;
        const from = try path_module.normalize(a, edge.from);
        const to = try path_module.normalize(a, edge.to);
        if (!g.files.contains(from) or !g.files.contains(to)) return error.UnknownPath;
        dest.* = .{ .from = from, .to = to, .kind = edge.kind, .count = edge.count, .at = edge.at };
    }
    g.edges = try coalesce(owned);
    for (g.edges) |edge| {
        aegis.assert.invariant(edge.count != t.ReferenceCount.fromRaw(0), "edge.count != t.ReferenceCount.fromRaw(0)");
        aegis.assert.invariant(g.files.contains(edge.from), "g.files.contains(edge.from)");
        aegis.assert.invariant(g.files.contains(edge.to), "g.files.contains(edge.to)");
    }
    return g;
}
/// Directory nodes at depth (0 is the root, 1 the first component).
/// The returned graph is independent of this one, with no manifest references.
/// Unsupported imports retain their original source paths and byte offsets.
/// Directory self edges are retained: they describe coupling within a directory.
pub fn aggregate(g: *const Storage, gpa: std.mem.Allocator, depth: usize) AggregateError!*Storage {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    const paths = try a.alloc([]const u8, g.paths.len);
    for (g.paths, paths) |path, *dest| dest.* = path_module.directory(path, depth);
    const edges = try a.alloc(t.Edge, g.edges.len);
    for (g.edges, edges) |edge, *dest| dest.* = .{ .from = path_module.directory(edge.from, depth), .to = path_module.directory(edge.to, depth), .kind = edge.kind, .count = edge.count };
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var list: std.ArrayList([]const u8) = .empty;
    for (paths) |path| if (!(try seen.getOrPut(a, path)).found_existing) try list.append(a, path);
    std.mem.sort([]const u8, list.items, {}, t.stringsLess);
    return subgraph(gpa, list.items, try coalesce(edges), g.unsupported);
}
/// The files `patterns` match and those within `steps` edges of one, either way,
/// with the edges those steps took.
pub fn neighbours(g: *const Storage, gpa: std.mem.Allocator, patterns: []const []const u8, steps: usize) NeighboursError!*Storage {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    const n = g.paths.len;
    if (n >= std.math.maxInt(u32)) return error.OutOfMemory;
    var globs: patterns_module.Globs = .{ .arena = a };
    const compiled = try globs.list(.path, patterns);
    var ids: std.StringHashMapUnmanaged(u32) = .empty;
    try ids.ensureTotalCapacity(a, @intCast(n)); // safe: `n` was checked above.
    const matched = try a.alloc(bool, n);
    for (g.paths, matched, 0..) |path, *is, i| {
        ids.putAssumeCapacity(path, @intCast(i)); // safe: `i` is below `n`.
        is.* = patterns_module.anyOf(compiled, path);
    }
    const from = try a.alloc(u32, g.edges.len);
    const to = try a.alloc(u32, g.edges.len);
    for (g.edges, from, to) |edge, *v, *w| {
        v.* = ids.get(edge.from).?;
        w.* = ids.get(edge.to).?;
    }
    // Steps from a matched file to each it leads to, and from each that leads to one.
    const down = try a.alloc(u32, n);
    const up = try a.alloc(u32, n);
    try reach_module.distances(a, try .init(a, n, from, to, false), matched, .{}, down);
    try reach_module.distances(a, try .init(a, n, to, from, false), matched, .{}, up);
    var paths: std.ArrayList([]const u8) = .empty;
    const kept = try a.alloc(bool, n);
    for (g.paths, down, up, kept) |path, d, u, *is| {
        // `unreached` is the highest distance, and no path is that long.
        is.* = @min(d, u) != reach_module.unreached and @min(d, u) <= steps;
        if (is.*) try paths.append(a, path);
    }
    var edges: std.ArrayList(t.Edge) = .empty;
    for (g.edges, from, to) |edge, v, w| if ((down[v] != reach_module.unreached and down[v] < steps) or (up[w] != reach_module.unreached and up[w] < steps)) try edges.append(a, edge);
    var unsupported: std.ArrayList(t.UnsupportedReference) = .empty;
    for (g.unsupported) |record| if (record.from) |file| if (ids.get(file)) |i| if (kept[i]) try unsupported.append(a, record);
    return subgraph(gpa, paths.items, edges.items, unsupported.items);
}
/// A graph of its own of `paths`, sorted and each once, and `edges` among them,
/// sorted and merged. A path here is any node's name: `.` is an aggregate's root.
fn subgraph(gpa: std.mem.Allocator, paths: []const []const u8, edges: []const t.Edge, unsupported: []const t.UnsupportedReference) error{OutOfMemory}!*Storage {
    const result = try gpa.create(Storage);
    result.* = .{ .allocator = gpa, .arena = .init(gpa) };
    errdefer result.deinit();
    const a = result.arena.allocator();
    const own_paths = try a.alloc([]const u8, paths.len);
    try result.files.ensureTotalCapacity(a, aegis.int.cast(u32, paths.len) catch return error.OutOfMemory);
    for (paths, own_paths) |path, *dest| {
        dest.* = try a.dupe(u8, path);
        result.files.putAssumeCapacity(dest.*, {});
    }
    const own_edges = try a.alloc(t.Edge, edges.len);
    for (edges, own_edges) |edge, *dest| {
        dest.* = edge;
        dest.from = result.files.getKey(edge.from).?;
        dest.to = result.files.getKey(edge.to).?;
    }
    const own_unsupported = try a.alloc(t.UnsupportedReference, unsupported.len);
    for (unsupported, own_unsupported) |record, *dest| {
        dest.* = record;
        if (record.from) |from| dest.from = try a.dupe(u8, from);
    }
    result.paths = own_paths;
    result.edges = own_edges;
    result.unsupported = own_unsupported;
    return result;
}
/// Sorts and merges `edges` in place: the counts of one edge add up, and its
/// first place stays, whatever order they came in.
pub fn coalesce(edges: []t.Edge) error{CountOverflow}![]const t.Edge {
    std.mem.sort(t.Edge, edges, {}, t.edgesLess);
    var n: usize = 0;
    for (edges) |edge| {
        if (n > 0 and std.mem.eql(u8, edges[n - 1].from, edge.from) and std.mem.eql(u8, edges[n - 1].to, edge.to) and edges[n - 1].kind == edge.kind) {
            const kept = &edges[n - 1];
            kept.count = kept.count.add(edge.count) catch return error.CountOverflow;
            if (edge.at) |at| if (kept.at == null or at.before(kept.at.?)) {
                kept.at = at;
            };
        } else {
            edges[n] = edge;
            n += 1;
        }
    }
    return edges[0..n];
}

/// An edge between positions in sorted `paths`, before it is coalesced.
pub const Pending = struct { from: t.NodeId, to: t.NodeId, kind: t.Kind, place: Place };
/// Which of `PendingEdges.places` an edge was read at.
pub const Place = enum(u32) { _ };
/// The edges of a scan before they are coalesced, with the places they were
/// read at beside them: a package import makes many edges at one.
pub const PendingEdges = struct {
    list: std.ArrayList(Pending) = .empty,
    places: std.ArrayList(t.Position) = .empty,

    pub fn deinit(e: *PendingEdges, gpa: std.mem.Allocator) void {
        e.list.deinit(gpa);
        e.places.deinit(gpa);
        e.* = undefined;
    }
    /// Keeps `at` for the edges read there.
    pub fn place(e: *PendingEdges, gpa: std.mem.Allocator, at: t.Position) std.mem.Allocator.Error!Place {
        const index = aegis.int.cast(u32, e.places.items.len) catch return error.OutOfMemory;
        try e.places.append(gpa, at);
        return @fromBackingInt(index);
    }
    pub fn add(e: *PendingEdges, gpa: std.mem.Allocator, from: t.NodeId, to: t.NodeId, kind: t.Kind, at: Place) std.mem.Allocator.Error!void {
        try e.list.append(gpa, .{ .from = from, .to = to, .kind = kind, .place = at });
    }
};
/// Each path's position, for `Pending` edges. Paths are sorted, so position
/// order is the path order `edgesLess` sorts by.
pub fn positions(arena: std.mem.Allocator, paths: []const []const u8) std.mem.Allocator.Error!std.StringHashMapUnmanaged(t.NodeId) {
    if (paths.len > std.math.maxInt(u32)) return error.OutOfMemory;
    var result: std.StringHashMapUnmanaged(t.NodeId) = .empty;
    try result.ensureTotalCapacity(arena, aegis.int.cast(u32, paths.len) catch return error.OutOfMemory);
    for (paths, 0..) |path, i| {
        if (i > 0) aegis.assert.invariant(t.stringsLess({}, paths[i - 1], path), "t.stringsLess({}, paths[i - 1], path)");
        result.putAssumeCapacity(path, .fromRaw(@intCast(i))); // safe: paths.len fits u32 at entry.
        aegis.assert.invariant(result.count() == i + 1, "result.count() == i + 1");
    }
    return result;
}
/// `coalesce` for pending edges, into exactly the storage the result needs.
pub fn coalescePending(arena: std.mem.Allocator, paths: []const []const u8, read: *PendingEdges) CoalesceError![]const t.Edge {
    const pending = read.list.items;
    const places: []const t.Position = read.places.items;
    const end: t.NodeId = .fromRaw(aegis.int.cast(u32, paths.len) catch return error.OutOfMemory);
    for (pending) |edge| {
        aegis.assert.invariant(edge.from.compare(end) == .lt, "edge.from.compare(end) == .lt");
        aegis.assert.invariant(edge.to.compare(end) == .lt, "edge.to.compare(end) == .lt");
    }
    const Order = struct {
        fn less(at: []const t.Position, x: Pending, y: Pending) bool {
            if (x.from != y.from) return x.from.compare(y.from) == .lt;
            if (x.to != y.to) return x.to.compare(y.to) == .lt;
            if (x.kind != y.kind) return @backingInt(x.kind) < @backingInt(y.kind);
            return at[@backingInt(x.place)].before(at[@backingInt(y.place)]);
        }
        fn same(x: Pending, y: Pending) bool {
            return x.from == y.from and x.to == y.to and x.kind == y.kind;
        }
    };
    // The first of an edge's places sorts first, so it is the one kept.
    std.mem.sort(Pending, pending, places, Order.less);
    var n: usize = 0;
    for (pending, 0..) |edge, i| {
        if (i == 0 or !Order.same(edge, pending[i - 1])) n += 1;
    }
    const edges = try arena.alloc(t.Edge, n);
    n = 0;
    for (pending, 0..) |edge, i| {
        if (i > 0 and Order.same(edge, pending[i - 1])) {
            edges[n - 1].count = edges[n - 1].count.add(.fromRaw(1)) catch return error.CountOverflow;
        } else {
            edges[n] = .{ .from = paths[edge.from.raw()], .to = paths[edge.to.raw()], .kind = edge.kind, .at = places[@backingInt(edge.place)] };
            n += 1;
        }
    }
    aegis.assert.invariant(n == edges.len, "the coalesced edges fill what was counted");
    for (edges) |edge| aegis.assert.invariant(edge.count != t.ReferenceCount.fromRaw(0), "edge.count != t.ReferenceCount.fromRaw(0)");
    return edges;
}

pub fn owner(comptime Owner: type, state: *Storage) Owner {
    return @fromBackingInt(@intCast(@intFromPtr(state)));
}
pub fn get(g: anytype) *Storage {
    // glint-ignore: P007 -- design: the address owner made from the state this handle owns; the handle is an enum so its state stays behind its accessors
    return @ptrFromInt(@backingInt(g));
}

comptime {
    aegis.assert.invariant(@sizeOf(Pending) == 16, "a pending edge is two ids, a kind and a place");
    aegis.assert.invariant(@sizeOf(@FieldType(Pending, "from")) == @sizeOf(u32), "a pending edge's from is a u32 id");
    aegis.assert.invariant(@sizeOf(@FieldType(Pending, "to")) == @sizeOf(u32), "a pending edge's to is a u32 id");
}
