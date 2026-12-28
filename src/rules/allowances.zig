//! The edges a caller's allowances take from the rules they name, and which
//! allowances took one.
const data = @import("data.zig");
const patterns_module = @import("patterns.zig");
const std = @import("std");
const sweep = @import("sweep");
const t = @import("../types.zig");

/// An allowance with its patterns compiled.
pub const Entry = struct {
    rule: *const data.Allow,
    from: *const sweep.Pattern,
    to: *const sweep.Pattern,
    /// Whether it took an edge from a rule that would have had it.
    used: bool = false,

    fn matches(a: *const Entry, e: t.Edge) bool {
        return (a.rule.kind == null or a.rule.kind.? == e.kind) and a.from.matches(e.from) and a.to.matches(e.to);
    }
};

/// Every allowance of a check, in the caller's order.
pub const Allowances = struct {
    list: []Entry,

    pub fn init(arena: std.mem.Allocator, globs: *patterns_module.Globs, allowed: []const data.Allow) sweep.CompileError!Allowances {
        const list = try arena.alloc(Entry, allowed.len);
        for (allowed, list) |*rule, *a| a.* = .{ .rule = rule, .from = try globs.get(.path, rule.from), .to = try globs.get(.path, rule.to) };
        return .{ .list = list };
    }
    /// Those for the rule `name`.
    pub fn of(a: Allowances, arena: std.mem.Allocator, name: []const u8) std.mem.Allocator.Error![]const *Entry {
        var result: std.ArrayList(*Entry) = .empty;
        for (a.list) |*entry| if (std.mem.eql(u8, entry.rule.rule, name)) try result.append(arena, entry);
        return result.items;
    }
    /// A finding for each that took nothing, at the heaviest severity of the
    /// rules it names: `error` when it names none.
    pub fn stale(a: Allowances, out: *data.Collector, rules: data.Rules) std.mem.Allocator.Error!void {
        for (a.list) |entry| if (!entry.used) {
            const rule = entry.rule;
            try out.append(.{ .name = rule.rule, .severity = weight(rules, rule.rule) orelse .@"error", .because = rule.because }, .stale, .{ .allowance = rule });
        };
    }
};

/// Whether one of `list` allows `e`.
pub fn allows(list: []const *Entry, e: t.Edge) bool {
    for (list) |entry| if (entry.matches(e)) return true;
    return false;
}
/// Marks each of `list` that allows `e`, an edge its rule would have had but for
/// them, and tells whether there is one. Two that allow one edge both count.
pub fn take(list: []const *Entry, e: t.Edge) bool {
    var taken = false;
    for (list) |entry| if (entry.matches(e)) {
        entry.used = true;
        taken = true;
    };
    return taken;
}

/// The heaviest severity of the rules named `name` that take allowances.
fn weight(rules: data.Rules, name: []const u8) ?data.Severity {
    var found: ?data.Severity = null;
    inline for (data.allowing) |list| for (@field(rules, list)) |r| {
        if (std.mem.eql(u8, r.name, name) and (found == null or @backingInt(r.severity) > @backingInt(found.?))) found = r.severity;
    };
    return found;
}
