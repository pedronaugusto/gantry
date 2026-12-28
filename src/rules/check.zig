//! Rules are caller data. All matching restrictions report, in rule order.
const path_module = @import("../path.zig");
const allowances_module = @import("allowances.zig");
const chains_module = @import("chains.zig");
const std = @import("std");
const sweep = @import("sweep");
const t = @import("../types.zig");
const data = @import("data.zig");
const patterns_module = @import("patterns.zig");
const Globs = patterns_module.Globs;
const anyOf = patterns_module.anyOf;
const Rules = data.Rules;
const Allowances = allowances_module.Allowances;
const Layering = chains_module.Layering;
const Walks = chains_module.Walks;
const Grouping = @import("groups.zig").Grouping;
const files_module = @import("files.zig");
const Collector = data.Collector;
/// Every pattern of a set of rules compiled, so one sweep refuses fails the check
/// whatever the graph holds, and the pattern being compiled, for `refused`.
const Preparation = struct {
    globs: *Globs,
    rule: []const u8 = "",
    pattern: []const u8 = "",

    fn one(p: *Preparation, dialect: patterns_module.Dialect, rule: []const u8, pattern: []const u8) sweep.CompileError!void {
        p.rule = rule;
        p.pattern = pattern;
        _ = try p.globs.get(dialect, pattern);
    }
    fn each(p: *Preparation, dialect: patterns_module.Dialect, rule: []const u8, patterns: []const []const u8) sweep.CompileError!void {
        for (patterns) |pattern| try p.one(dialect, rule, pattern);
    }
    fn all(p: *Preparation, rules: Rules) sweep.CompileError!void {
        for (rules.ordered) |r| {
            for (r.layers) |l| try p.each(.path, r.name, l.patterns);
            if (r.covers) |pattern| try p.one(.path, r.name, pattern);
        }
        for (rules.forbidden) |r| try p.each(.path, r.name, &.{ r.from, r.to });
        for (rules.allowed) |r| try p.each(.path, r.rule, &.{ r.from, r.to });
        for (rules.nothing_imports) |r| try p.one(.path, r.name, r.to);
        for (rules.independent) |r| try p.each(.path, r.name, r.groups);
        for (rules.references) |r| {
            try p.one(.path, r.name, r.from);
            try p.one(.name, r.name, r.target);
            if (r.member) |member| try p.one(.path, r.name, member);
            try p.each(.name, r.name, r.except_targets);
            try p.each(.path, r.name, r.except_from);
        }
        for (rules.tokens) |r| try p.token(r);
        for (rules.reachable) |r| {
            try p.each(.path, r.name, r.entries);
            try p.one(.path, r.name, r.files);
        }
        for (rules.cycles) |r| try p.one(.path, r.name, r.files);
        for (rules.must_import) |r| {
            try p.one(.path, r.name, r.from);
            try p.each(.path, r.name, r.to);
            try p.each(.name, r.name, r.targets);
            try p.each(.path, r.name, r.except_from);
        }
        for (rules.limits) |r| try p.each(.path, r.name, &.{ r.files, r.others });
        for (rules.dependencies) |r| {
            try p.one(.path, r.name, r.from);
            try p.each(.token, r.name, r.ignore);
        }
    }
    fn token(p: *Preparation, r: data.TokenRule) sweep.CompileError!void {
        p.rule = r.name;
        p.pattern = "";
        if (r.kind == .sequence) return error.InvalidPattern;
        try p.each(.token, r.name, r.tokens);
        for (r.sequences) |parts| {
            p.pattern = if (parts.len > 0) parts[0] else "";
            _ = try p.globs.sequence(parts);
        }
        try p.each(.path, r.name, r.owners);
    }
};
/// The first pattern of `rules` a check would refuse, in the order it compiles
/// them, or null.
pub fn refused(gpa: std.mem.Allocator, rules: Rules) error{OutOfMemory}!?data.Refusal {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    var globs: Globs = .{ .arena = scratch.allocator() };
    var preparation: Preparation = .{ .globs = &globs };
    preparation.all(rules) catch |cause| switch (cause) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidPattern, error.PatternTooLong => |refusal| return .{ .rule = preparation.rule, .pattern = preparation.pattern, .cause = refusal },
    };
    return null;
}
/// Findings borrow graph storage, rule names, required-path strings and the
/// allowances. Keep the graph and those of the caller's rules alive until findings are released.
/// `dependencies` joins imports to manifests: `check(arena, g, rule, globs, out)`.
pub fn check(comptime dependencies: type, gpa: std.mem.Allocator, g: anytype, rules: Rules) (sweep.CompileError || error{OutOfMemory})!data.Findings {
    var out: Collector = .{ .gpa = gpa };
    errdefer out.deinit();
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    var globs: Globs = .{ .arena = arena };
    var preparation: Preparation = .{ .globs = &globs };
    try preparation.all(rules);
    const allowances: Allowances = try .init(arena, &globs, rules.allowed);
    // Adjacency is built only for a rule that follows chains.
    const walks: ?Walks = if (chained(rules)) try .init(arena, &globs, g.paths(), g.edges()) else null;
    for (rules.ordered) |r| {
        var layering: Layering = try .init(arena, &globs, r);
        const allowed = try allowances.of(arena, r.name);
        if (r.transitive) {
            try walks.?.layers(&out, allowed, &layering);
        } else for (g.edges()) |*e| {
            if (try layering.layer(arena, e.to) > try layering.layer(arena, e.from) and !allowances_module.take(allowed, e.*)) try out.append(r, .upward, .{ .edge = e });
        }
        if (r.covers) |pattern| {
            const covered = try globs.get(.path, pattern);
            for (g.paths()) |path| if (covered.matches(path) and layering.named(path) == null) try out.append(r, .unlayered, .{ .path = path });
        }
    }
    for (rules.forbidden) |r| {
        const allowed = try allowances.of(arena, r.name);
        if (r.transitive) try walks.?.forbidden(&out, allowed, r) else try restricted(&globs, allowed, g.edges(), r, r.from, .forbidden, &out);
    }
    for (rules.nothing_imports) |r| try restricted(&globs, try allowances.of(arena, r.name), g.edges(), r, "**", .entry, &out);
    for (rules.independent) |r| {
        const allowed = try allowances.of(arena, r.name);
        var grouping: Grouping = try .init(&globs, r.groups);
        if (r.transitive) {
            try walks.?.independent(&out, allowed, r, &grouping);
        } else for (g.edges()) |*e| {
            if (r.kind != null and r.kind.? != e.kind) continue;
            const from = try grouping.of(arena, e.from) orelse continue;
            const to = try grouping.of(arena, e.to) orelse continue;
            if (from != to and !allowances_module.take(allowed, e.*)) try out.append(r, .sibling, .{ .edge = e });
        }
    }
    for (rules.references) |r| try references(gpa, &globs, g, r, &out);
    for (rules.tokens) |r| try tokens(arena, &globs, g, r, &out);
    for (rules.required) |r| for (r.paths) |path| if (!g.contains(path)) {
        try out.append(r, .missing, .{ .path = path });
    };
    for (rules.cycles) |r| try walks.?.cycles(&out, try allowances.of(arena, r.name), r);
    for (rules.reachable) |r| try walks.?.unreached(&out, r);
    for (rules.must_import) |r| try files_module.mustImport(arena, &globs, g, walks, r, &out);
    for (rules.limits) |r| try files_module.limit(arena, &globs, g, r, &out);
    for (rules.dependencies) |r| try dependencies.check(arena, g, r, &globs, &out);
    try allowances.stale(&out, rules);
    return out.finish();
}
/// Whether some rule follows chains.
fn chained(rules: Rules) bool {
    for (rules.ordered) |r| if (r.transitive) return true;
    for (rules.forbidden) |r| if (r.transitive) return true;
    for (rules.independent) |r| if (r.transitive) return true;
    for (rules.must_import) |r| if (r.transitive) return true;
    return rules.cycles.len > 0 or rules.reachable.len > 0;
}
/// Each edge of the rule's kind from a file matching `from` to one matching
/// the rule's `to`.
fn restricted(globs: *Globs, allowed: []const *allowances_module.Entry, edges: []const t.Edge, r: data.EdgeRule, from: []const u8, reason: data.Violation.Reason, out: *Collector) !void {
    const sources = try globs.get(.path, from);
    const targets = try globs.get(.path, r.to);
    for (edges) |*e| {
        if ((r.kind == null or r.kind.? == e.kind) and sources.matches(e.from) and targets.matches(e.to) and !allowances_module.take(allowed, e.*)) try out.append(r, reason, .{ .edge = e });
    }
}
fn tokens(arena: std.mem.Allocator, globs: *Globs, g: anytype, r: data.TokenRule, out: *Collector) !void {
    const names = try globs.list(.token, r.tokens);
    const owners = try globs.list(.path, r.owners);
    const sequences = try arena.alloc([]const *const sweep.Pattern, r.sequences.len);
    for (r.sequences, sequences) |sequence, *compiled| compiled.* = try globs.sequence(sequence);
    for (g.tokens()) |*token| {
        if (token.kind == .sequence) {
            for (sequences) |sequence| {
                if (sequenceMatches(sequence, token.parts)) break;
            } else continue;
        } else if (token.kind != r.kind or !anyOf(names, token.text)) continue;
        if (!anyOf(owners, token.path)) try out.append(r, .token, .{ .token = token });
    }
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
        try out.append(r, .reference, .{ .reference = ref });
    }
}
fn sequenceMatches(patterns: []const *const sweep.Pattern, parts: []const []const u8) bool {
    if (patterns.len != parts.len) return false;
    for (patterns, parts) |pattern, part| if (!pattern.matches(part)) return false;
    return true;
}
