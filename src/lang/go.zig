const config = @import("go/config.zig");
const path_module = @import("../resolve/path.zig");
const std = @import("std");
const l = @import("../lexer.zig");
const types = @import("../types.zig");
const Spec = types.Spec;
// Go import declarations require string literals. There is no computed
// import expression to detect without adding a syntax-validation contract.
/// The token stream recovery reads; `seen` observes it as it grows.
pub fn lex(arena: std.mem.Allocator, source: []const u8, seen: ?*l.Observer) std.mem.Allocator.Error![]const l.Token {
    return l.lexCompact(.go, arena, source, seen);
}
pub fn recover(arena: std.mem.Allocator, source: []const u8) error{ InvalidEscape, OutOfMemory }!types.Recovery {
    return recoverTokens(arena, source, try lex(arena, source, null));
}
pub fn recoverTokens(arena: std.mem.Allocator, source: []const u8, ts: []const l.Token) error{ InvalidEscape, OutOfMemory }!types.Recovery {
    var out: std.ArrayList(Spec) = .empty;
    var i: usize = 0;
    while (i < ts.len) : (i += 1) {
        const t = ts[i];
        if (!t.is("import") or i + 1 >= ts.len) continue;
        var j = i + 1;
        const block = ts[j].is("(");
        if (block) j += 1;
        while (j < ts.len and !ts[j].is(")")) : (j += 1) {
            if (ts[j].kind == .string) {
                const raw = source[ts[j].offset] == '`';
                try out.append(arena, .{ .name = if (raw) ts[j].text else try l.decode(arena, ts[j].text), .offset = t.offset });
                if (!block) break;
            } else if (!block and ts[j].kind != .word and !ts[j].is(".")) break;
        }
        // Declarations do not nest: the next one starts after this one, so
        // an unclosed block is read once rather than once per `import`.
        i = @max(i, j -| 1);
    }
    return .{ .specs = try out.toOwnedSlice(arena) };
}

const p = @import("../path.zig");
/// The selected files of the package at `tail` in the module at `root`: none
/// where a module nested in it owns the folder, or where `tail` is no path
/// inside the module (`m//x`, `m/../x`), which Go refuses as an import.
fn package(c: anytype, root: []const u8, tail: []const u8) std.mem.Allocator.Error![]const []const u8 {
    const key = path_module.join(c.allocator, root, tail, "") catch |err| switch (err) {
        error.InvalidPath => return &.{},
        else => |e| return e,
    };
    if (!p.within(root, key)) return &.{};
    for (c.go_modules) |other| if (other.root.len > root.len and p.within(other.root, key)) return &.{};
    const files = c.packages.get(key) orelse return &.{};
    return c.allocator.dupe([]const u8, files.items);
}
pub fn resolve(c: anytype, from: []const u8, spec: Spec) types.ResolveError![]const []const u8 {
    const name = spec.name;
    var owner: ?config.Module = null;
    for (c.go_modules) |m| if (p.within(m.root, from) and (owner == null or m.root.len > owner.?.root.len)) {
        owner = m;
    };
    const m = owner orelse return &.{};
    var work: ?config.Workspace = null;
    for (c.go_workspaces) |w| if (p.within(w.root, from) and config.used(w, m.root) and (work == null or w.root.len > work.?.root.len)) {
        work = w;
    };
    var chosen: ?config.Module = null;
    for (c.go_modules) |other| {
        const eligible = std.mem.eql(u8, other.root, m.root) or (work != null and config.used(work.?, other.root));
        if (eligible and p.within(other.name, name) and (chosen == null or other.name.len > chosen.?.name.len)) chosen = other;
    }
    var version: []const u8 = "";
    var dependency: []const u8 = if (chosen) |v| v.name else "";
    for (m.requires) |req| if (p.within(req.name, name) and req.name.len >= dependency.len) {
        dependency = req.name;
        version = req.version;
    };
    // A replacement can name a local dependency even when its declaration is
    // absent from the selected manifest subset; wildcard directives are lexical.
    for (m.replacements) |r| if (p.within(r.name, name) and r.name.len > dependency.len) {
        dependency = r.name;
    };
    if (work) |w| {
        for (w.replacements) |r| if (p.within(r.name, name) and r.name.len > dependency.len) {
            dependency = r.name;
        };
        for (c.go_modules) |other| if (config.used(w, other.root)) {
            for (other.requires) |req| if (p.within(req.name, name) and req.name.len > dependency.len) {
                dependency = req.name;
                version = req.version;
            };
        };
    }
    // A module whose path lies inside another's (`m/trace` beside `m`) is
    // asked for the package first, as the longer path. Workspace members (and
    // the importing main module itself) use their workspace version,
    // regardless of requirements or replacements of their own path.
    if (dependency.len > (if (chosen) |main| main.name.len else 0)) {
        const files = try replaced(c, m, work, name, dependency, version);
        if (files.len > 0) return files;
    }
    const main = chosen orelse return &.{};
    return package(c, main.root, tailOf(name, main.name));
}
/// The package's path inside the module `module`, which holds `name`.
fn tailOf(name: []const u8, module: []const u8) []const u8 {
    return if (name.len == module.len) "" else name[module.len + 1 ..];
}
/// The files of the package `name` in the module `dependency`, where a
/// replacement leads it to a folder here: the importing module's own, or in a
/// workspace the workspace's, then its members'.
fn replaced(c: anytype, m: config.Module, work: ?config.Workspace, name: []const u8, dependency: []const u8, version: []const u8) types.ResolveError![]const []const u8 {
    var route = config.replacement(m.replacements, dependency, version);
    if (work) |w| {
        var workspace_route: ?config.Replacement = null;
        for (c.go_modules) |other| if (config.used(w, other.root)) {
            if (config.replacement(other.replacements, dependency, version)) |r| {
                if (workspace_route) |previous| {
                    if (!std.mem.eql(u8, previous.root orelse "", r.root orelse "") and config.replacement(w.replacements, dependency, version) == null) return error.ConflictingReplacement;
                }
                workspace_route = r;
            }
        };
        route = config.replacement(w.replacements, dependency, version) orelse workspace_route;
    }
    const replacement = route orelse return &.{};
    return package(c, replacement.root orelse return &.{}, tailOf(name, dependency));
}
pub const extensions = &[_][]const u8{".go"};
