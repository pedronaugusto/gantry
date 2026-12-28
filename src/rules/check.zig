//! Rules are caller data. All matching restrictions report, in rule order.
const path_module = @import("../path.zig");
const reach_module = @import("../analysis/reach.zig");
const std = @import("std");
const sweep = @import("sweep");
const t = @import("../types.zig");
const data = @import("data.zig");
const patterns_module = @import("patterns.zig");
const Globs = patterns_module.Globs;
const anyOf = patterns_module.anyOf;
const Rules = data.Rules;
const Allow = data.Allow;
const Collector = data.Collector;
/// Compiles every pattern `rules` names, so a pattern sweep refuses fails
/// the check whatever the graph holds.
fn prepare(g: *Globs, rules: Rules) sweep.CompileError!void {
    for (rules.ordered) |r| for (r.layers) |l| for (l.patterns) |p| {
        _ = try g.get(.path, p);
    };
    for (rules.forbidden) |r| _ = .{ try g.get(.path, r.from), try g.get(.path, r.to) };
    for (rules.allowed) |r| _ = .{ try g.get(.path, r.from), try g.get(.path, r.to) };
    for (rules.nothing_imports) |r| _ = try g.get(.path, r.to);
    for (rules.references) |r| {
        _ = .{ try g.get(.path, r.from), try g.get(.name, r.target) };
        if (r.member) |member| _ = try g.get(.path, member);
        for (r.except_targets) |p| _ = try g.get(.name, p);
        for (r.except_from) |p| _ = try g.get(.path, p);
    }
    for (rules.tokens) |r| {
        if (r.kind == .sequence) return error.InvalidPattern;
        for (r.tokens) |p| _ = try g.get(.token, p);
        for (r.sequences) |parts| _ = try g.sequence(parts);
        for (r.owners) |p| _ = try g.get(.path, p);
    }
    for (rules.reachable) |r| {
        for (r.entries) |p| _ = try g.get(.path, p);
        _ = try g.get(.path, r.files);
    }
    for (rules.dependencies) |r| {
        _ = try g.get(.path, r.from);
        for (r.ignore) |p| _ = try g.get(.token, p);
    }
}
/// An allowance with its patterns compiled.
const Allowance = struct { rule: Allow, from: *const sweep.Pattern, to: *const sweep.Pattern };
/// What a check reads besides the graph: the rules, their compiled patterns
/// and allowances.
const Context = struct {
    rules: Rules,
    globs: *Globs,
    allowances: []const Allowance,

    fn init(arena: std.mem.Allocator, rules: Rules, globs: *Globs) !Context {
        try prepare(globs, rules);
        const allowances = try arena.alloc(Allowance, rules.allowed.len);
        for (rules.allowed, allowances) |r, *a| a.* = .{ .rule = r, .from = try globs.get(.path, r.from), .to = try globs.get(.path, r.to) };
        return .{ .rules = rules, .globs = globs, .allowances = allowances };
    }
    fn allowed(c: Context, name: []const u8, e: t.Edge) bool {
        for (c.allowances) |a| if (std.mem.eql(u8, a.rule.rule, name) and (a.rule.kind == null or a.rule.kind.? == e.kind) and a.from.matches(e.from) and a.to.matches(e.to)) return true;
        return false;
    }
};
/// An ordered rule's patterns in order, compiled, each with its layer.
const Layering = struct {
    rule: data.OrderedLayers,
    patterns: []const Placed,
    /// The layer each path has, as edges ask for it.
    places: std.StringHashMapUnmanaged(usize) = .empty,
    const Placed = struct { at: usize, pattern: *const sweep.Pattern };

    fn init(arena: std.mem.Allocator, globs: *Globs, rule: data.OrderedLayers) !Layering {
        var patterns: std.ArrayList(Placed) = .empty;
        for (rule.layers, 0..) |item, i| for (item.patterns) |p| try patterns.append(arena, .{ .at = i, .pattern = try globs.get(.path, p) });
        return .{ .rule = rule, .patterns = patterns.items };
    }
    fn named(l: *const Layering, path: []const u8) ?usize {
        for (l.patterns) |p| if (p.pattern.matches(path)) return p.at;
        return null;
    }
    /// Each path's layer is found once, however many edges touch it.
    fn layer(l: *Layering, arena: std.mem.Allocator, path: []const u8) !usize {
        const entry = try l.places.getOrPut(arena, path);
        if (!entry.found_existing) entry.value_ptr.* = l.named(path) orelse l.rule.default_layer;
        return entry.value_ptr.*;
    }
};
/// Findings borrow graph storage, rule names and required-path strings.
/// Keep the graph and those caller strings alive until findings are released.
/// `dependencies` joins imports to manifests: `check(arena, g, rule, globs, out)`.
pub fn check(comptime dependencies: type, gpa: std.mem.Allocator, g: anytype, rules: Rules) (sweep.CompileError || error{OutOfMemory})!data.Findings {
    var out: Collector = .{ .gpa = gpa };
    errdefer out.deinit();
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    var globs: Globs = .{ .arena = arena };
    const c: Context = try .init(arena, rules, &globs);
    var walks: ?Walks = null;
    for (rules.ordered) |r| {
        var layering: Layering = try .init(arena, &globs, r);
        if (r.transitive) {
            if (walks == null) walks = try .init(arena, g.paths(), g.edges());
            try walks.?.layers(&out, g.edges(), c, &layering);
        } else for (g.edges()) |*e| {
            if (try layering.layer(arena, e.to) > try layering.layer(arena, e.from) and !c.allowed(r.name, e.*)) try out.items.append(out.gpa, .{ .rule = r.name, .reason = .upward, .edge = e });
        }
    }
    for (rules.forbidden) |r| {
        if (r.transitive) {
            if (walks == null) walks = try .init(arena, g.paths(), g.edges());
            try walks.?.forbidden(&out, g.edges(), c, r);
            continue;
        }
        const from = try globs.get(.path, r.from);
        const to = try globs.get(.path, r.to);
        for (g.edges()) |*e| {
            if ((r.kind == null or r.kind.? == e.kind) and from.matches(e.from) and to.matches(e.to) and !c.allowed(r.name, e.*)) try out.items.append(out.gpa, .{ .rule = r.name, .reason = .forbidden, .edge = e });
        }
    }
    for (rules.nothing_imports) |r| {
        const to = try globs.get(.path, r.to);
        for (g.edges()) |*e| {
            if ((r.kind == null or r.kind.? == e.kind) and to.matches(e.to) and !c.allowed(r.name, e.*)) try out.items.append(out.gpa, .{ .rule = r.name, .reason = .entry, .edge = e });
        }
    }
    for (rules.references) |r| try references(gpa, &globs, g, r, &out);
    for (rules.tokens) |r| {
        const tokens = try globs.list(.token, r.tokens);
        const owners = try globs.list(.path, r.owners);
        const sequences = try arena.alloc([]const *const sweep.Pattern, r.sequences.len);
        for (r.sequences, sequences) |sequence, *compiled| compiled.* = try globs.sequence(sequence);
        for (g.tokens()) |*token| {
            if (token.kind == .sequence) {
                for (sequences) |sequence| {
                    if (sequenceMatches(sequence, token.parts)) break;
                } else continue;
            } else if (token.kind != r.kind or !anyOf(tokens, token.text)) continue;
            if (!anyOf(owners, token.path)) try out.items.append(out.gpa, .{ .rule = r.name, .reason = .token, .token = token });
        }
    }
    for (rules.required) |r| for (r.paths) |path| if (!g.contains(path)) {
        try out.items.append(out.gpa, .{ .rule = r.name, .reason = .missing, .path = path });
    };
    if (rules.no_cycles) |name| {
        var analysis = try g.analyze(gpa);
        defer analysis.deinit();
        for (analysis.cycles()) |cycle| {
            // Return the first witness edge; its paths borrow the graph, not analysis.
            var low: usize = 0;
            var high = g.edges().len;
            const key: t.Edge = .{ .from = cycle.path[0], .to = cycle.path[1] };
            while (low < high) {
                const mid = low + (high - low) / 2;
                if (t.edgesLess({}, g.edges()[mid], key)) low = mid + 1 else high = mid;
            }
            try out.items.append(out.gpa, .{ .rule = name, .reason = .cycle, .edge = &g.edges()[low] });
        }
    }
    for (rules.reachable) |r| {
        if (walks == null) walks = try .init(arena, g.paths(), g.edges());
        try walks.?.unreached(&out, g.edges(), c, r);
    }
    for (rules.dependencies) |r| try dependencies.check(arena, g, r, &globs, &out);
    return out.finish();
}
fn references(gpa: std.mem.Allocator, globs: *Globs, g: anytype, r: data.ReferenceRule, out: *Collector) !void {
    const from = try globs.get(.path, r.from);
    const target = try globs.get(.name, r.target);
    const except_targets = try globs.list(.name, r.except_targets);
    const except_from = try globs.list(.path, r.except_from);
    for (g.references()) |*ref| {
        if ((r.unresolved_only and ref.resolved) or (r.kind != null and r.kind.? != ref.kind) or !from.matches(ref.from)) continue;
        if (r.suffix) |suffix| if (!std.mem.endsWith(u8, ref.name, suffix)) continue;
        var normalized: ?[]const u8 = null;
        defer if (normalized) |path| gpa.free(path);
        if (r.relative) {
            const dir = path_module.dir(ref.from);
            const raw = try std.mem.join(gpa, "/", if (dir.len == 0) &.{ref.name} else &.{ dir, ref.name });
            defer gpa.free(raw);
            normalized = path_module.normalize(gpa, raw) catch |err| switch (err) {
                error.InvalidPath => null,
                else => |e| return e,
            };
        }
        const target_name = normalized orelse ref.name;
        if (!target.matches(target_name)) continue;
        if (r.member) |member| {
            if (ref.member == null or !(try globs.get(.path, member)).matches(ref.member.?)) continue;
        } else if (ref.member != null) continue;
        if (anyOf(except_targets, target_name) or anyOf(except_from, ref.from)) continue;
        try out.items.append(out.gpa, .{ .rule = r.name, .reason = .reference, .reference = ref });
    }
}
/// The graph as adjacency arrays labelled by edge index, for the rules
/// that follow chains. Lives in the check's scratch.
const Walks = struct {
    arena: std.mem.Allocator,
    paths: []const []const u8,
    forward: walk.Adjacency,
    backward: walk.Adjacency,
    const walk = reach_module;
    fn init(arena: std.mem.Allocator, paths: []const []const u8, edges: []const t.Edge) !Walks {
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
        return .{ .arena = arena, .paths = paths, .forward = try .init(arena, paths.len, from, to, true), .backward = try .init(arena, paths.len, to, from, true) };
    }
    /// Which edges a rule's chains follow: its kind, less its allowances.
    fn follow(w: Walks, edges: []const t.Edge, c: Context, name: []const u8, kind: ?t.Kind) ![]const bool {
        const result = try w.arena.alloc(bool, edges.len);
        for (edges, result) |e, *dest| dest.* = (kind == null or kind.? == e.kind) and !c.allowed(name, e);
        return result;
    }
    fn forbidden(w: Walks, out: *Collector, edges: []const t.Edge, c: Context, r: data.EdgeRule) !void {
        const filter: walk.Filter = .{ .follow = try w.follow(edges, c, r.name, r.kind) };
        const from = try c.globs.get(.path, r.from);
        const to = try c.globs.get(.path, r.to);
        const targets = try w.arena.alloc(bool, w.paths.len);
        for (w.paths, targets) |path, *dest| dest.* = to.matches(path);
        const dist = try w.arena.alloc(u32, w.paths.len);
        try walk.distances(w.arena, w.backward, targets, filter, dist);
        var nodes: std.ArrayList(u32) = .empty;
        for (w.paths, 0..) |path, v| if (from.matches(path)) {
            nodes.clearRetainingCapacity();
            const first = try walk.chain(w.arena, w.forward, dist, filter, @intCast(v), &nodes) orelse continue;
            try out.appendChain(.{ .rule = r.name, .reason = .forbidden, .edge = &edges[first], .path = w.paths[nodes.items[nodes.items.len - 1]] }, w.paths, nodes.items);
        };
    }
    fn layers(w: Walks, out: *Collector, edges: []const t.Edge, c: Context, layering: *const Layering) !void {
        const r = layering.rule;
        const filter_edges = try w.follow(edges, c, r.name, null);
        const place = try w.arena.alloc(?usize, w.paths.len);
        const passable = try w.arena.alloc(bool, w.paths.len);
        for (w.paths, place, passable) |path, *at, *through| {
            at.* = layering.named(path);
            through.* = at.* == null;
        }
        const filter: walk.Filter = .{ .follow = filter_edges, .passable = passable };
        // Distances to each layer's files, through unlayered files alone.
        const dist = try w.arena.alloc([]u32, r.layers.len);
        const targets = try w.arena.alloc(bool, w.paths.len);
        for (dist, 0..) |*d, j| {
            for (place, targets) |at, *dest| dest.* = at == j;
            d.* = try w.arena.alloc(u32, w.paths.len);
            try walk.distances(w.arena, w.backward, targets, filter, d.*);
        }
        var nodes: std.ArrayList(u32) = .empty;
        for (place, 0..) |at, v| if (at) |low| for (low + 1..r.layers.len) |j| {
            nodes.clearRetainingCapacity();
            const first = try walk.chain(w.arena, w.forward, dist[j], filter, @intCast(v), &nodes) orelse continue;
            try out.appendChain(.{ .rule = r.name, .reason = .upward, .edge = &edges[first], .path = w.paths[nodes.items[nodes.items.len - 1]] }, w.paths, nodes.items);
        };
    }
    fn unreached(w: Walks, out: *Collector, edges: []const t.Edge, c: Context, r: data.Reachable) !void {
        const files = try c.globs.get(.path, r.files);
        const marks = try w.arena.alloc(bool, w.paths.len);
        @memset(marks, false);
        var queue: std.ArrayList(u32) = .empty;
        const entries = try c.globs.list(.path, r.entries);
        for (w.paths, 0..) |path, v| if (anyOf(entries, path)) {
            marks[v] = true;
            try queue.append(w.arena, @intCast(v));
        };
        var head: usize = 0;
        while (head < queue.items.len) : (head += 1) {
            const v = queue.items[head];
            for (w.forward.offsets[v]..w.forward.offsets[v + 1]) |k| {
                const next = w.forward.targets[k];
                if (marks[next] or (r.kind != null and edges[w.forward.labels[k]].kind != r.kind.?)) continue;
                marks[next] = true;
                try queue.append(w.arena, next);
            }
        }
        for (w.paths, marks) |path, mark| if (!mark and files.matches(path)) try out.items.append(out.gpa, .{ .rule = r.name, .reason = .unreached, .path = path });
    }
};
fn sequenceMatches(patterns: []const *const sweep.Pattern, parts: []const []const u8) bool {
    if (patterns.len != parts.len) return false;
    for (patterns, parts) |pattern, part| if (!pattern.matches(part)) return false;
    return true;
}
