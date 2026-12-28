//! The edges a caller's allowances take from the rules they name.
const data = @import("data.zig");
const patterns_module = @import("patterns.zig");
const std = @import("std");
const sweep = @import("sweep");
const t = @import("../types.zig");

pub const Allowances = struct {
    list: []const Entry,

    const Entry = struct {
        rule: data.Allow,
        from: *const sweep.Pattern,
        to: *const sweep.Pattern,

        fn matches(a: Entry, name: []const u8, e: t.Edge) bool {
            return std.mem.eql(u8, a.rule.rule, name) and (a.rule.kind == null or a.rule.kind.? == e.kind) and a.from.matches(e.from) and a.to.matches(e.to);
        }
    };

    pub fn init(arena: std.mem.Allocator, globs: *patterns_module.Globs, allowed: []const data.Allow) sweep.CompileError!Allowances {
        const list = try arena.alloc(Entry, allowed.len);
        for (allowed, list) |rule, *a| a.* = .{ .rule = rule, .from = try globs.get(.path, rule.from), .to = try globs.get(.path, rule.to) };
        return .{ .list = list };
    }
    /// Whether some allowance takes `e` from the rule `name`.
    pub fn covers(a: Allowances, name: []const u8, e: t.Edge) bool {
        for (a.list) |entry| if (entry.matches(name, e)) return true;
        return false;
    }
};
