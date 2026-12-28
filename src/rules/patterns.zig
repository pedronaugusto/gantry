//! The dialects rules read their patterns in, over sweep: a path's, a raw
//! import name's and a token's, matched once or compiled once and kept.
const std = @import("std");
const sweep = @import("sweep");

/// The dialects a rule's patterns are read in.
pub const Dialect = enum {
    /// A path rule's pattern, as `matches` reads it.
    path,
    /// A raw import name, matched in full.
    name,
    /// A token rule's text, as `matchesToken` reads it.
    token,
};
pub fn patternOptions(dialect: Dialect) sweep.Options {
    return switch (dialect) {
        .path, .name => full_options,
        .token => token_options,
    };
}
/// Every pattern one check or scan reads, each compiled once by its text and
/// dialect. The patterns live in `arena`, each at an address of its own that
/// later patterns never move.
pub const Globs = struct {
    arena: std.mem.Allocator,
    compiled: [3]std.StringHashMapUnmanaged(*const sweep.Pattern) = @splat(.empty),

    pub fn get(g: *Globs, dialect: Dialect, text: []const u8) sweep.CompileError!*const sweep.Pattern {
        const entry = try g.compiled[@backingInt(dialect)].getOrPut(g.arena, text);
        if (entry.found_existing) return entry.value_ptr.*;
        errdefer _ = g.compiled[@backingInt(dialect)].remove(text);
        const pattern = try g.arena.create(sweep.Pattern);
        pattern.* = try .compile(g.arena, text, patternOptions(dialect));
        entry.key_ptr.* = try g.arena.dupe(u8, text);
        entry.value_ptr.* = pattern;
        return pattern;
    }
    /// Compiles one code sequence. Empty sequences or slots, and whitespace
    /// inside a slot, are invalid: a slot names exactly one code token.
    pub fn sequence(g: *Globs, parts: []const []const u8) sweep.CompileError![]const *const sweep.Pattern {
        if (parts.len == 0) return error.InvalidPattern;
        for (parts) |part| if (part.len == 0 or std.mem.findAny(u8, part, " \t\r\n") != null) return error.InvalidPattern;
        return g.list(.token, parts);
    }
    /// `patterns`, each compiled, for a loop that matches them many times.
    pub fn list(g: *Globs, dialect: Dialect, patterns: []const []const u8) sweep.CompileError![]const *const sweep.Pattern {
        const out = try g.arena.alloc(*const sweep.Pattern, patterns.len);
        for (patterns, out) |p, *compiled| compiled.* = try g.get(dialect, p);
        return out;
    }
};
/// Whether some pattern of `patterns` matches `text`.
pub fn anyOf(patterns: []const *const sweep.Pattern, text: []const u8) bool {
    for (patterns) |p| if (p.matches(text)) return true;
    return false;
}
/// A path rule's pattern, in git's dialect: `*`, `?` and brackets stay
/// within a component, `**` standing as a whole component spans zero or
/// more of them, and `\` escapes. It is matched against the whole path from
/// the graph's root, so `build.zig` names that file of the root alone and
/// `**/build.zig` one at any depth. Byte and case exact on every platform.
/// A pattern sweep refuses returns its compile error.
pub fn matches(pattern: []const u8, path: []const u8) sweep.PatternError!bool {
    return sweep.match(pattern, path, full_options);
}
const full_options: sweep.Options = .{};
/// A token rule's text: `*` matches any run of bytes, including `/`, and
/// `?` one byte; every other byte matches itself.
pub fn matchesToken(pattern: []const u8, text: []const u8) sweep.PatternError!bool {
    return sweep.match(pattern, text, token_options);
}
const token_options: sweep.Options = .{ .syntax = .{ .separator = null, .escape = false, .brackets = .none } };

/// Whether a path pattern is one literal path, rather than a glob.
pub fn literal(pattern: []const u8) bool {
    return sweep.literalPrefix(pattern, full_options.syntax) == pattern.len;
}
