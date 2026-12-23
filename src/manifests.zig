//! Dependency declarations, not lockfiles or package-manager evaluation.
const gradle_module = @import("manifests/gradle.zig");
const go_config = @import("lang/go/config.zig");
const maven_module = @import("manifests/maven.zig");
const nimble_module = @import("manifests/nimble.zig");
const std = @import("std");
const aegis = @import("aegis");
const l = @import("lexer.zig");
const t = @import("types.zig");
const p = @import("path.zig");
/// The manifest file names `parse` reads, each the whole base name of a path.
pub const names = [_][]const u8{ "build.zig.zon", "package.json", "Cargo.toml", "go.mod", "pyproject.toml", "pom.xml", "build.gradle", "build.gradle.kts" };
/// The manifest extensions `parse` reads, for manifests named after their package.
pub const extensions = [_][]const u8{".nimble"};
/// The fields of a `build.zig.zon` that list packages, each the `group` of the
/// declarations it gives: Zig's own, then the three bay reads and Zig passes
/// over, so that a consumer fetches nothing they pin. `dev_dependencies` is
/// what the package's tests and benchmarks compile against, `tools` what its
/// development build runs. `overrides` is no dependency of the package: it is
/// the root's word on which copy of a package is built, wherever in the graph
/// one is asked for, so its entries' `scope()` is `override`.
pub const zon_lists = [_][]const u8{ "dependencies", "dev_dependencies", "tools", "overrides" };
/// Whether `path`'s base name is one of `names` or ends in one of `extensions`.
pub fn supported(path: []const u8) bool {
    const name = p.base(path);
    for (names) |s| if (std.mem.eql(u8, s, name)) return true;
    for (extensions) |s| if (name.len > s.len and std.mem.endsWith(u8, name, s)) return true;
    return false;
}
/// What a manifest declares, and the declarations it spells in a form that
/// is not read: each record's offset starts the construct.
pub const Declarations = struct {
    /// What an import of the manifest's own package names it by: Cargo's
    /// `[lib]` name or else the package's, npm's `name` where `exports` lets
    /// the package import itself, PEP 621's or Poetry's name, the Go module
    /// path, the ZON name, the `.nimble` file's own name. Null when it gives
    /// none, and for Maven and Gradle, whose group other packages share.
    name: ?[]const u8 = null,
    dependencies: []const t.Dependency,
    unsupported: []const t.UnsupportedReference,
};
/// What `readSupported` fails with: `InvalidManifest` and `InvalidEscape`
/// are the manifest's bytes.
pub const ReadSupportedError = error{ InvalidManifest, InvalidEscape, OutOfMemory };
/// What `read` fails with: `ReadSupportedError`, or `UnsupportedManifest`
/// for a path `supported` refuses.
pub const ReadError = error{ InvalidManifest, InvalidEscape, UnsupportedManifest, OutOfMemory };
/// What `parse` fails with: `read`'s errors.
pub const ParseError = ReadError;
/// `arena` must be an arena: parser workspaces and strings share its lifetime.
/// Returned declarations borrow text or that arena; parse does not own either.
/// ZON validates the whole document, its braces nested at most 128 deep, and
/// reads only the root struct's `zon_lists`, in that order.
/// Invalid ZON or `dependencies` shapes return InvalidManifest, with no partial result.
/// The other lists are no fields of Zig's: one of another shape declares
/// nothing and is unsupported, and the rest of the manifest is read.
pub fn parse(arena: std.mem.Allocator, path: []const u8, text: []const u8) ParseError![]const t.Dependency {
    return (try read(arena, path, text)).dependencies;
}
/// `parse`, keeping the declarations it cannot read (records without a path).
pub fn read(arena: std.mem.Allocator, path: []const u8, text: []const u8) ReadError!Declarations {
    if (!supported(path)) return error.UnsupportedManifest;
    return readSupported(arena, path, text);
}
/// `read` for a path `supported` takes.
pub fn readSupported(arena: std.mem.Allocator, path: []const u8, text: []const u8) ReadSupportedError!Declarations {
    aegis.assert.invariant(supported(path), "readSupported reads a path supported takes");
    var out: std.ArrayList(t.Dependency) = .empty;
    var unsupported: std.ArrayList(t.UnsupportedReference) = .empty;
    var own: ?[]const u8 = null;
    const name = p.base(path);
    if (std.mem.eql(u8, name, "package.json")) {
        own = try json(arena, path, text, &out);
    } else if (std.mem.eql(u8, name, "build.zig.zon")) {
        own = try zon(arena, path, text, &out, &unsupported);
    } else if (std.mem.eql(u8, name, "go.mod")) {
        own = try goMod(arena, path, text, &out);
    } else if (std.mem.eql(u8, name, "Cargo.toml") or std.mem.eql(u8, name, "pyproject.toml")) {
        own = try toml(arena, path, text, &out);
    } else if (std.mem.endsWith(u8, name, ".nimble")) {
        own = name[0 .. name.len - ".nimble".len];
        try nimble_module.parse(arena, path, text, &out, &unsupported);
    } else if (std.mem.eql(u8, name, "pom.xml")) {
        try maven_module.parse(arena, path, text, &out, &unsupported);
    } else {
        aegis.assert.invariant(std.mem.eql(u8, name, "build.gradle") or std.mem.eql(u8, name, "build.gradle.kts"), "the last supported manifest is Gradle's");
        try gradle_module.parse(arena, path, text, &out, &unsupported);
    }
    return .{ .name = own, .dependencies = try out.toOwnedSlice(arena), .unsupported = try unsupported.toOwnedSlice(arena) };
}
/// The declarations into `out`, and the package's own name (`Declarations.name`),
/// as each reader below gives them.
fn json(arena: std.mem.Allocator, path: []const u8, text: []const u8, out: *std.ArrayList(t.Dependency)) ReadSupportedError!?[]const u8 {
    // npm skips a leading byte order mark.
    const body = if (std.mem.startsWith(u8, text, l.bom)) text[l.bom.len..] else text;
    const value = std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidManifest,
    };
    if (value != .object) return error.InvalidManifest;
    for ([_][]const u8{ "dependencies", "devDependencies", "peerDependencies", "optionalDependencies" }) |group| {
        const deps = value.object.get(group) orelse continue;
        if (deps != .object) return error.InvalidManifest;
        var it = deps.object.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* != .string) return error.InvalidManifest;
            const requirement = entry.value_ptr.string;
            try out.append(arena, .{ .manifest = path, .name = entry.key_ptr.*, .requirement = requirement, .source = if (place(requirement)) requirement else "", .group = group, .origin = npmOrigin(requirement) });
        }
    }
    // Node reads a null `exports` as none.
    const exports = value.object.get("exports") orelse return null;
    if (exports == .null) return null;
    const own = value.object.get("name") orelse return null;
    return if (own == .string) own.string else null;
}
/// npm's specifier forms (`npm help package-spec`): a version or range or
/// `npm:` alias is the registry's; anything else names a place.
fn npmOrigin(s: []const u8) t.Dependency.Origin {
    if (std.mem.startsWith(u8, s, "workspace:")) return .workspace;
    if (std.mem.startsWith(u8, s, "npm:")) return .registry;
    for ([_][]const u8{ "file:", "link:", "./", "../", "/", "~/" }) |prefix| if (std.mem.startsWith(u8, s, prefix)) return .local;
    if (std.mem.find(u8, s, "://") != null or std.mem.startsWith(u8, s, "git") or std.mem.findScalar(u8, s, ':') != null) return .remote;
    // `owner/repo`, GitHub's shorthand
    if (std.mem.findScalar(u8, s, '/') != null) return .remote;
    return .registry;
}
fn place(s: []const u8) bool {
    return std.mem.findScalar(u8, s, '/') != null or std.mem.startsWith(u8, s, "git") or std.mem.startsWith(u8, s, "file:") or std.mem.startsWith(u8, s, "github:") or std.mem.startsWith(u8, s, "workspace:");
}
/// The deepest a ZON manifest's braces nest.
const max_zon_depth = 128;
/// Whether std's parser reads `source` within a bounded call stack: it
/// recurses once for each nested expression. ZON nests by its braces alone,
/// which are counted here, and has no other token an expression opens with
/// (a keyword, a parenthesis, an operator but a number's one `-`).
fn zonBounded(source: [:0]const u8) bool {
    var tokens: std.zig.Tokenizer = .init(source);
    var depth: usize = 0;
    var negated = false;
    while (true) {
        const tag = tokens.next().tag;
        switch (tag) {
            .eof => return true,
            .l_brace => {
                if (depth == max_zon_depth) return false;
                depth += 1;
            },
            .r_brace => depth -|= 1,
            .minus => if (negated) return false,
            .period, .comma, .equal, .identifier, .number_literal, .char_literal, .string_literal, .multiline_string_literal_line => {},
            else => return false,
        }
        negated = tag == .minus;
    }
}
fn zon(gpa: std.mem.Allocator, path: []const u8, text: []const u8, out: *std.ArrayList(t.Dependency), unsupported: *std.ArrayList(t.UnsupportedReference)) ReadSupportedError!?[]const u8 {
    // Zig source is UTF-8, and std's literal parsing reads past a sequence cut
    // short (`'\xc3'` panics in `std.zig.parseCharLiteral`, Zig 0.17.0).
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidManifest;
    const source = try gpa.dupeSentinel(u8, text, 0);
    defer gpa.free(source);
    if (!zonBounded(source)) return error.InvalidManifest;
    var ast = try std.zig.Ast.parse(gpa, source, .{ .mode = .zon });
    defer ast.deinit(gpa);
    if (ast.errors.len != 0) return error.InvalidManifest;
    var zoir = try std.zig.ZonGen.generate(gpa, ast, .{});
    defer zoir.deinit(gpa);
    if (zoir.hasCompileErrors()) return error.InvalidManifest;

    const root = std.zig.Zoir.Node.Index.root.get(&zoir);
    const own: ?[]const u8 = if (try zonField(&zoir, root, "name")) |name| switch (name) {
        .enum_literal => |literal| try gpa.dupe(u8, literal.get(&zoir)),
        .string_literal => |literal| try gpa.dupe(u8, literal),
        else => null,
    } else null;
    if (root != .struct_literal) return own;
    for (zon_lists, 0..) |list, order| {
        const at = for (root.struct_literal.names, 0..) |field, i| {
            if (std.mem.eql(u8, field.get(&zoir), list)) break root.struct_literal.vals.at(@intCast(i));
        } else continue;
        const before = out.items.len;
        zonList(gpa, path, &zoir, at.get(&zoir), list, out) catch |err| switch (err) {
            error.InvalidManifest => {
                if (order == 0) return err;
                out.shrinkRetainingCapacity(before);
                // A field's value follows its `.`, name and `=`.
                try unsupported.append(gpa, .{ .offset = ast.tokenStart(ast.firstToken(at.getAstNode(&zoir)) - 3), .expression = .zon_dependencies });
            },
            else => |e| return e,
        };
    }
    return own;
}
/// The packages the field `list` of a ZON manifest pins, `deps` its value.
fn zonList(gpa: std.mem.Allocator, path: []const u8, zoir: *const std.zig.Zoir, deps: std.zig.Zoir.Node, list: []const u8, out: *std.ArrayList(t.Dependency)) error{ InvalidManifest, OutOfMemory }!void {
    if (deps == .empty_literal) return;
    if (deps != .struct_literal) return error.InvalidManifest;
    for (deps.struct_literal.names, 0..) |name, i| {
        const value = deps.struct_literal.vals.at(@intCast(i)).get(zoir);
        const url = try zonString(zoir, value, "url");
        const local = try zonString(zoir, value, "path");
        const hash = try zonString(zoir, value, "hash");
        if (url != null and local != null) return error.InvalidManifest;
        if (try zonField(zoir, value, "lazy")) |lazy| {
            if (lazy != .true and lazy != .false) return error.InvalidManifest;
        }
        try out.append(gpa, .{
            .manifest = path,
            .name = try gpa.dupe(u8, name.get(zoir)),
            .source = try gpa.dupe(u8, url orelse local orelse ""),
            .requirement = try gpa.dupe(u8, hash orelse ""),
            .group = list,
            .origin = if (url != null) .remote else if (local != null) .local else .registry,
        });
    }
}
fn zonField(zoir: *const std.zig.Zoir, node: std.zig.Zoir.Node, name: []const u8) error{InvalidManifest}!?std.zig.Zoir.Node {
    if (node == .empty_literal) return null;
    if (node != .struct_literal) return error.InvalidManifest;
    for (node.struct_literal.names, 0..) |field, i| {
        if (std.mem.eql(u8, field.get(zoir), name)) return node.struct_literal.vals.at(@intCast(i)).get(zoir);
    }
    return null;
}
fn zonString(zoir: *const std.zig.Zoir, node: std.zig.Zoir.Node, name: []const u8) error{InvalidManifest}!?[]const u8 {
    const value = (try zonField(zoir, node, name)) orelse return null;
    if (value != .string_literal) return error.InvalidManifest;
    return value.string_literal;
}
fn goMod(arena: std.mem.Allocator, path: []const u8, text: []const u8, out: *std.ArrayList(t.Dependency)) ReadSupportedError!?[]const u8 {
    const parsed = try go_config.parse(arena, p.dir(path), text);
    for (parsed.requires) |req| try out.append(arena, .{ .manifest = path, .name = req.name, .source = req.name, .requirement = req.version, .group = if (req.indirect) "indirect" else "require", .origin = .remote });
    return parsed.name;
}
fn toml(arena: std.mem.Allocator, path: []const u8, text: []const u8, out: *std.ArrayList(t.Dependency)) ReadSupportedError!?[]const u8 {
    const ts = try l.lex(.python, arena, text);
    const cargo = std.mem.eql(u8, p.base(path), "Cargo.toml");
    // The table whose `name` imports use, and the one that gives it when the
    // first does not, in whichever order they stand.
    const naming: [2][]const u8 = if (cargo) .{ "lib", "package" } else .{ "project", "tool.poetry" };
    var own: [2]?[]const u8 = @splat(null);
    var group: []const u8 = "";
    // `[[name]]` starts one element of an array of tables (Cargo `[[bin]]`,
    // `[[tool.mypy.overrides]]`); none of them declares dependencies.
    var array_table = false;
    // What closes each bracket a value has open, innermost last.
    var closers: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < ts.len) {
        if (ts[i].kind == .newline) {
            i += 1;
            continue;
        }
        if (ts[i].is("[")) {
            array_table = i + 1 < ts.len and ts[i + 1].is("[") and ts[i + 1].offset == ts[i].end;
            var header: std.ArrayList(u8) = .empty;
            i += if (array_table) 2 else 1;
            while (i < ts.len and !ts[i].is("]")) : (i += 1) {
                if (ts[i].kind == .newline) return error.InvalidManifest;
                try header.appendSlice(arena, ts[i].text);
            }
            if (i == ts.len) return error.InvalidManifest;
            if (array_table) {
                if (i + 1 == ts.len or !ts[i + 1].is("]") or ts[i + 1].offset != ts[i].end) return error.InvalidManifest;
                i += 1;
            }
            group = try header.toOwnedSlice(arena);
            i += 1;
            continue;
        }
        const start = i;
        var eq: ?usize = null;
        while (i < ts.len) : (i += 1) {
            if (ts[i].kind == .newline and closers.items.len == 0) break;
            if (ts[i].is("=") and eq == null) eq = i;
            if (ts[i].is("[") or ts[i].is("{")) {
                // A key holds no bracket, so a value's brackets balance within it.
                if (eq == null) return error.InvalidManifest;
                try closers.append(arena, if (ts[i].is("[")) "]" else "}");
            }
            if (ts[i].is("]") or ts[i].is("}")) {
                const closer = closers.pop() orelse return error.InvalidManifest;
                if (!ts[i].is(closer)) return error.InvalidManifest;
            }
        }
        if (closers.items.len != 0) return error.InvalidManifest;
        const equal = eq orelse continue;
        if (equal + 1 >= i or array_table) continue;
        const key = if (equal == start + 1 and ts[start].kind == .string) ts[start].text else std.mem.trim(u8, text[ts[start].offset..ts[equal].offset], " \t");
        const value = ts[equal + 1 .. i];
        if (value[0].kind == .string and std.mem.eql(u8, key, "name")) {
            for (naming, &own) |table, *found| if (std.mem.eql(u8, group, table)) {
                found.* = try string(arena, text, value[0]);
            };
        }
        if (cargo) {
            const dep_at = dependencyTable(group) orelse continue;
            try cargoValue(arena, path, text, group, group[dep_at..], key, ts[start..equal], value, out);
        } else if ((std.mem.eql(u8, group, "project") and std.mem.eql(u8, key, "dependencies")) or std.mem.eql(u8, group, "project.optional-dependencies") or std.mem.eql(u8, group, "dependency-groups")) {
            if (!value[0].is("[")) return error.InvalidManifest;
            const label = try arena.print("{s}.{s}", .{ group, key });
            var braces: usize = 0;
            for (value) |token| {
                if (token.is("{")) braces += 1;
                if (token.is("}")) braces -= 1;
                if (braces == 0 and token.kind == .string) try pythonDep(arena, path, label, try string(arena, text, token), out);
            }
        } else if (std.mem.startsWith(u8, group, "tool.poetry.") and std.mem.endsWith(u8, group, "dependencies") and !std.mem.eql(u8, key, "python")) {
            var dep: t.Dependency = .{ .manifest = path, .name = key, .group = group };
            if (value[0].kind == .string) dep.requirement = try string(arena, text, value[0]) else for (value, 0..) |token, j| {
                if (j + 2 < value.len and value[j + 1].is("=") and value[j + 2].kind == .string) {
                    const v = try string(arena, text, value[j + 2]);
                    if (token.is("version")) dep.requirement = v;
                    if (token.is("git") or token.is("path") or token.is("url")) {
                        dep.source = v;
                        dep.origin = if (token.is("path")) .local else .remote;
                    }
                }
            }
            try out.append(arena, dep);
        }
    }
    return own[0] orelse own[1];
}
/// One key under a Cargo dependency table; `tail` is `group` from its
/// `dependencies` part on.
fn cargoValue(arena: std.mem.Allocator, path: []const u8, text: []const u8, group: []const u8, tail: []const u8, key: []const u8, key_tokens: []const l.Token, value: []const l.Token, out: *std.ArrayList(t.Dependency)) ReadSupportedError!void {
    // `[dependencies.name]` names the dependency in its header and
    // `name.field = value` under `[dependencies]` in the key.
    var dep_name: ?[]const u8 = if (std.mem.findScalar(u8, tail, '.')) |dot| tail[dot + 1 ..] else null;
    var field = key;
    if (dep_name == null) if (try dottedKey(arena, text, key_tokens)) |dotted| {
        dep_name = dotted.name;
        field = dotted.field;
    };
    if (dep_name) |name| {
        var entry: ?*t.Dependency = null;
        for (out.items) |*item| if (std.mem.eql(u8, item.group, group) and std.mem.eql(u8, item.name, name)) {
            entry = item;
            break;
        };
        if (entry == null) {
            try out.append(arena, .{ .manifest = path, .name = name, .group = group });
            entry = &out.items[out.items.len - 1];
        }
        if (value[0].kind == .string) {
            if (std.mem.eql(u8, field, "version")) entry.?.requirement = try string(arena, text, value[0]);
            if (std.mem.eql(u8, field, "path") or std.mem.eql(u8, field, "git")) {
                entry.?.source = try string(arena, text, value[0]);
                entry.?.origin = if (std.mem.eql(u8, field, "path")) .local else .remote;
            }
        } else if (std.mem.eql(u8, field, "workspace") and value[0].is("true")) {
            entry.?.source = "workspace";
            entry.?.origin = .workspace;
        }
    } else {
        var dep: t.Dependency = .{ .manifest = path, .name = key, .group = group };
        if (value[0].kind == .string) dep.requirement = try string(arena, text, value[0]) else if (value[0].is("{")) {
            for (value, 0..) |token, j| {
                if (j + 2 >= value.len or !value[j + 1].is("=")) continue;
                if (value[j + 2].kind == .string) {
                    const v = try string(arena, text, value[j + 2]);
                    if (token.is("version")) dep.requirement = v;
                    if (token.is("path") or token.is("git")) {
                        dep.source = v;
                        dep.origin = if (token.is("path")) .local else .remote;
                    }
                } else if (token.is("workspace") and value[j + 2].is("true")) {
                    dep.source = "workspace";
                    dep.origin = .workspace;
                }
            }
        } else return error.InvalidManifest;
        try out.append(arena, dep);
    }
}
/// A dotted key's first part and the rest, or null for a key without a dot.
fn dottedKey(arena: std.mem.Allocator, text: []const u8, key: []const l.Token) ReadSupportedError!?struct { name: []const u8, field: []const u8 } {
    for (key, 0..) |token, d| {
        if (!token.is(".")) continue;
        if (d == 0 or d + 1 == key.len) return error.InvalidManifest;
        const name = if (d == 1 and key[0].kind == .string) try string(arena, text, key[0]) else std.mem.trim(u8, text[key[0].offset..token.offset], " \t");
        return .{ .name = name, .field = std.mem.trim(u8, text[token.end..key[key.len - 1].end], " \t") };
    }
    return null;
}
fn dependencyTable(group: []const u8) ?usize {
    var start: usize = 0;
    var parts = std.mem.splitScalar(u8, group, '.');
    while (parts.next()) |part| {
        if (std.mem.eql(u8, part, "dependencies") or std.mem.eql(u8, part, "dev-dependencies") or std.mem.eql(u8, part, "build-dependencies")) return start;
        start += part.len + 1;
    }
    return null;
}
fn pythonDep(arena: std.mem.Allocator, path: []const u8, group: []const u8, requirement: []const u8, out: *std.ArrayList(t.Dependency)) ReadSupportedError!void {
    const raw = std.mem.trim(u8, requirement, " \t");
    const end = std.mem.findAny(u8, raw, "<>=!~[; @(") orelse raw.len;
    if (end == 0) return error.InvalidManifest;
    const url = std.mem.find(u8, raw, " @ ");
    const source = if (url) |u| std.mem.trim(u8, raw[u + 3 .. std.mem.findScalarPos(u8, raw, u + 3, ';') orelse raw.len], " ") else "";
    const origin: t.Dependency.Origin = if (source.len == 0) .registry else if (std.mem.startsWith(u8, source, "file:")) .local else .remote;
    try out.append(arena, .{ .manifest = path, .name = raw[0..end], .requirement = raw, .source = source, .group = group, .origin = origin });
}

fn string(arena: std.mem.Allocator, text: []const u8, token: l.Token) ReadSupportedError![]const u8 {
    return if (text[token.offset] == '\'') token.text else try l.decode(arena, token.text);
}
