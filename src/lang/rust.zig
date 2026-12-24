const std = @import("std");
const l = @import("../lexer.zig");
const types = @import("../types.zig");
const Spec = types.Spec;
const room_module = @import("room.zig");
const Room = room_module.Room;
/// The references read so far, and the room left for their names and scopes.
const Out = struct {
    list: std.ArrayList(Spec) = .empty,
    room: Room,
    fn append(out: *Out, arena: std.mem.Allocator, spec: Spec) room_module.Error!void {
        try out.room.take(spec.name.len + spec.scope.len);
        try out.list.append(arena, spec);
    }
};
/// The token stream recovery reads; `seen` observes it as it grows.
pub fn lex(arena: std.mem.Allocator, source: []const u8, seen: ?*l.Observer) std.mem.Allocator.Error![]const l.Token {
    return l.lexCompact(.rust, arena, source, seen);
}
pub fn recover(arena: std.mem.Allocator, source: []const u8) room_module.Error!types.Recovery {
    return recoverTokens(arena, source, try lex(arena, source, null));
}
/// A file whose module scopes and use trees name far more than it holds is
/// `SourceTooLarge`.
pub fn recoverTokens(arena: std.mem.Allocator, source: []const u8, ts: []const l.Token) room_module.Error!types.Recovery {
    var out: Out = .{ .room = .of(source) };
    var unsupported: std.ArrayList(types.UnsupportedReference) = .empty;
    // `depth` counts the `(` and `[` open since the brace.
    const Frame = struct { test_item: bool, scope: []const u8, depth: usize = 0, marked: ?Marked = null };
    var frames: std.ArrayList(Frame) = .empty;
    var current: Frame = .{ .test_item = false, .scope = "" };
    var pending_path = false;
    var pending_scope: ?[]const u8 = null;
    var names: Names = .{ .ts = ts, .room = &out.room };
    // A crate a path names once per file and kind.
    var crates: std.StringHashMapUnmanaged(void) = .empty;
    var test_crates: std.StringHashMapUnmanaged(void) = .empty;
    // Where the last use tree stopped reading.
    var tree_end: usize = 0;
    var i: usize = 0;
    while (i < ts.len) : (i += 1) {
        const t = ts[i];
        // A word before `:` may start a crate path; `extern` before `crate`
        // names one. Other tokens skip both.
        if (t.kind == .word and i + 2 < ts.len and ((ts[i + 1].text.len != 0 and ts[i + 1].text[0] == ':') or t.text.len == "extern".len)) {
            const testing = current.test_item or current.marked != null;
            const seen = if (testing) &test_crates else &crates;
            const like: Spec = .{ .name = "", .offset = 0, .kind = if (testing) .@"test" else .import, .scope = current.scope };
            if (ts[i + 1].kind == .punctuation) {
                if (crateRoot(ts, i) and !(try names.get(arena)).all.contains(t.text)) try noteCrate(arena, t, seen, like, &out);
            } else if (keyword(t, "extern") and ts[i + 1].is("crate") and ts[i + 2].kind == .word and !ts[i + 2].is("self")) {
                var spec = like;
                spec.name = ts[i + 2].text;
                spec.offset = t.offset;
                spec.form = .rust_crate;
                try out.append(arena, spec);
                try seen.put(arena, ts[i + 2].text, {});
            }
        }
        if (t.is("include") and i + 2 < ts.len and ts[i + 1].is("!") and (ts[i + 2].is("(") or ts[i + 2].is("{") or ts[i + 2].is("[")))
            try unsupported.append(arena, .{ .offset = t.offset, .expression = .rust_include });
        const inner = t.is("#") and i + 2 < ts.len and ts[i + 1].is("!") and ts[i + 2].is("[");
        if (inner or (t.is("#") and i + 1 < ts.len and ts[i + 1].is("["))) {
            // To its own `]`: `#[case([1], 2)]` holds brackets.
            var j = i + 1;
            var open: usize = 0;
            while (j < ts.len) : (j += 1) {
                if (ts[j].is("[")) open += 1;
                if (!ts[j].is("]")) continue;
                open -= 1;
                if (open == 0) break;
            }
            const begin = i + (if (inner) @as(usize, 3) else 2);
            // `#[tokio::main]`, `#[derive(serde::Serialize)]`.
            for (i + 1..j) |k| if (crateRoot(ts, k) and !(try names.get(arena)).all.contains(ts[k].text)) try noteCrate(arena, ts[k], if (current.test_item) &test_crates else &crates, .{ .name = "", .offset = 0, .kind = if (current.test_item) .@"test" else .import, .scope = current.scope }, &out);
            if (begin < j and ts[begin].is("path")) {
                try unsupported.append(arena, .{ .offset = t.offset, .expression = .rust_path });
                pending_path = true;
            }
            // Only an explicit cfg(test) is proof; cfg(not(test)) and cfg_attr
            // remain ordinary lexical items, without guessed evaluation.
            if (begin + 3 < j and ts[begin].is("cfg") and ts[begin + 1].is("(") and ts[begin + 2].is("test") and ts[begin + 3].is(")")) {
                if (inner) current.test_item = true else current.marked = .{ .depth = current.depth };
            }
            i = j;
            continue;
        }
        if (t.is("(") or t.is("[")) current.depth += 1;
        if (t.is(")") or t.is("]")) current.depth -|= 1;
        if (current.marked) |*marked| if (marked.ends(t, current.depth, i > 0 and ts[i - 1].is("-"))) {
            current.marked = null;
        };
        if (keyword(t, "mod") and i + 2 < ts.len and ts[i + 1].kind == .word) {
            if (ts[i + 1].is("tests")) current.marked = .{ .depth = current.depth, .what = .item };
            if (ts[i + 2].is(";") and !pending_path) try out.append(arena, .{ .name = ts[i + 1].text, .offset = t.offset, .form = .rust_mod, .kind = if (current.test_item or current.marked != null) .@"test" else .import, .scope = current.scope });
            if (ts[i + 2].is("{")) pending_scope = try nested(arena, &out.room, current.scope, ts[i + 1].text);
        } else if (keyword(t, "use") and i + 1 < ts.len and i >= tree_end) {
            var j = i + 1;
            const start = out.list.items.len;
            try tree(arena, ts, &j, &names, current.scope, t.offset, &out);
            // A `use` the tree read is part of it, not a declaration of its own.
            tree_end = j;
            for (out.list.items[start..]) |*spec| spec.kind = if (current.test_item or current.marked != null) .@"test" else .import;
        }
        if (t.is("{")) {
            const testing = current.test_item or current.marked != null;
            // The body of what is marked ends it; a brace in a bracket before
            // the body (`[u8; { N }]`) does not.
            if (current.marked) |marked| if (current.depth == marked.depth) {
                current.marked = null;
            };
            try frames.append(arena, current);
            current = .{ .test_item = testing, .scope = pending_scope orelse current.scope };
            pending_path = false;
            pending_scope = null;
        } else if (t.is("}")) {
            if (frames.pop()) |frame| current = frame else current.marked = null;
            pending_path = false;
            pending_scope = null;
        } else if (t.is(";")) {
            pending_path = false;
            pending_scope = null;
        }
    }
    return .{ .specs = try out.list.toOwnedSlice(arena), .unsupported = try unsupported.toOwnedSlice(arena) };
}
/// What a `#[cfg(test)]` marks, until it ends.
const Marked = struct {
    /// The brackets open in its braces where it starts.
    depth: usize,
    /// An item runs to its body or a `;`. A part, a field, variant, parameter
    /// or arm, ends at a `,` too.
    what: enum { unread, item, part } = .unread,
    /// The `<` open in a part's type.
    angles: usize = 0,
    /// Past a part's `=`, where a `<` compares.
    value: bool = false,

    const items: std.StaticStringMap(void) = .initComptime(.{
        .{"fn"},   .{"mod"},    .{"impl"}, .{"struct"}, .{"enum"},   .{"trait"}, .{"const"},
        .{"type"}, .{"static"}, .{"use"},  .{"extern"}, .{"unsafe"}, .{"async"}, .{"let"},
    });

    /// Reads `t`, `depth` brackets in and after a `-` or not, and says
    /// whether the marked thing ends there.
    fn ends(marked: *Marked, t: l.Token, depth: usize, after_dash: bool) bool {
        if (depth < marked.depth) return true;
        if (depth > marked.depth or t.is(")") or t.is("]")) return false;
        if (t.is(";")) return true;
        // `pub(crate)` is before an item and a field alike.
        if (marked.what == .unread and !t.is("pub")) marked.what = if (t.end - t.offset == t.text.len and items.has(t.text)) .item else .part;
        if (marked.what != .part) return false;
        if (t.is("=")) {
            marked.value = true;
            marked.angles = 0;
        } else if (t.is("<") and !marked.value) {
            marked.angles += 1;
        } else if (t.is(">") and !after_dash) {
            marked.angles -|= 1;
        }
        return t.is(",") and marked.angles == 0;
    }
};
/// Whether `t` is the keyword `word`, not the name `r#word` spells.
fn keyword(t: l.Token, comptime word: []const u8) bool {
    return t.is(word) and t.end - t.offset == word.len;
}
/// The scope of the module `name` opens inside `scope`.
fn nested(arena: std.mem.Allocator, room: *Room, scope: []const u8, name: []const u8) room_module.Error![]const u8 {
    if (scope.len == 0) return name;
    try room.take(scope.len + name.len);
    return std.mem.join(arena, "/", &.{ scope, name });
}
/// `name` in `scope`, as `Names` finds a declaration.
fn scoped(arena: std.mem.Allocator, room: *Room, scope: []const u8, name: []const u8) room_module.Error![]const u8 {
    try room.take(scope.len + name.len);
    return arena.print("{s}\x00{s}", .{ scope, name });
}
// Nested use trees are walked on an explicit stack: source nesting never
// consumes the machine's call stack.
/// Each brace's prefix is a length of the one path buffer, so nesting never
/// copies the path, and a segment must follow `::`, `{` or `,`, so the path
/// only grows by the tree's own spelling.
fn tree(arena: std.mem.Allocator, ts: []const l.Token, j: *usize, names: *Names, scope: []const u8, offset: usize, out: *Out) room_module.Error!void {
    var prefixes: std.ArrayList(usize) = .empty;
    var path: std.ArrayList(u8) = .empty;
    var segment_allowed = true;
    while (j.* < ts.len) : (j.* += 1) {
        const t = ts[j.*];
        if (t.is(";")) break;
        if (t.is("{")) {
            if (!segment_allowed) break;
            try prefixes.append(arena, path.items.len);
            continue;
        }
        if (t.is(",") or t.is("}")) {
            try emit(arena, path.items, names, scope, offset, out);
            if (t.is("}") and prefixes.items.len > 0) _ = prefixes.pop();
            path.shrinkRetainingCapacity(prefixes.last() orelse 0);
            segment_allowed = true;
            continue;
        }
        if (keyword(t, "as")) {
            j.* += 1;
            segment_allowed = false;
            continue;
        }
        if (t.is(":")) {
            try path.appendSlice(arena, t.text);
            segment_allowed = std.mem.endsWith(u8, path.items, "::");
        } else if ((t.kind == .word or t.is("*")) and segment_allowed) {
            try path.appendSlice(arena, t.text);
            segment_allowed = false;
        } else break;
    }
    try emit(arena, path.items, names, scope, offset, out);
}
fn emit(arena: std.mem.Allocator, raw: []const u8, names: *Names, scope: []const u8, offset: usize, out: *Out) room_module.Error!void {
    if (raw.len == 0 or std.mem.endsWith(u8, raw, "::")) return;
    if (std.mem.startsWith(u8, raw, "crate::") or std.mem.startsWith(u8, raw, "super::") or std.mem.startsWith(u8, raw, "self::")) {
        try out.append(arena, .{ .name = try arena.dupe(u8, raw), .offset = offset, .form = .rust_use, .scope = scope });
        return;
    }
    // `::serde::X` names a crate whatever this module declares.
    const global = std.mem.startsWith(u8, raw, "::");
    const name = if (global) raw[2..] else raw;
    const root = name[0 .. std.mem.find(u8, name, "::") orelse name.len];
    if (!crateName(root)) return;
    if (!global) {
        const found = try names.get(arena);
        const key = try scoped(arena, &out.room, scope, root);
        // A module this module declares is what a 2018 `use` path names
        // first, as rustc resolves it, unless an `extern crate` here takes
        // the same name: rustc refuses both (E0260), and so no edge.
        if (found.declared.get(key)) |place| {
            // An inline module is this file; a `#[path]` one is not read.
            if (place != .file) return;
            if (!found.externs.contains(key)) {
                try out.append(arena, .{ .name = try arena.dupe(u8, name), .offset = offset, .form = .rust_use, .scope = scope });
                return;
            }
        }
        // A name another `use` of the module binds (`use std::io; use
        // io::Read;`) leads where that one does, which is recorded there.
        if (found.bound.contains(key) and !found.externs.contains(key)) return;
        // A module declared in another module is not in scope here: the
        // name is an extern crate's, as rustc reads it.
    }
    try out.append(arena, .{ .name = try arena.dupe(u8, name), .offset = offset, .form = .rust_crate, .scope = scope });
}
/// A crate a path names, once per file and kind: `like` gives its kind
/// and scope.
fn noteCrate(arena: std.mem.Allocator, t: l.Token, seen: *std.StringHashMapUnmanaged(void), like: Spec, out: *Out) room_module.Error!void {
    const entry = try seen.getOrPut(arena, t.text);
    if (entry.found_existing) return;
    var spec = like;
    spec.name = t.text;
    spec.offset = t.offset;
    spec.form = .rust_crate;
    try out.append(arena, spec);
}
/// The names a file brings into scope: its modules, every word of its
/// `use` trees, and `extern crate` aliases. A path rooted at one is local.
/// Gathered on the first path that could name a crate.
const Names = struct {
    ts: []const l.Token,
    room: *Room,
    found: ?Found = null,
    const Found = struct {
        all: std.StringHashMapUnmanaged(void),
        modules: std.StringHashMapUnmanaged(void),
        /// Modules by `scope\x00name`, and where their items are.
        declared: std.StringHashMapUnmanaged(enum { file, here, path_attribute }),
        /// `extern crate` names, or their aliases, by `scope\x00name`.
        externs: std.StringHashMapUnmanaged(void),
        /// What a module's own `use` declarations bind, by `scope\x00name`,
        /// but a name its path starts with, which is the crate's still.
        bound: std.StringHashMapUnmanaged(void),
    };
    fn get(self: *Names, arena: std.mem.Allocator) room_module.Error!*const Found {
        if (self.found == null) {
            const ts = self.ts;
            var all: std.StringHashMapUnmanaged(void) = .empty;
            var modules: std.StringHashMapUnmanaged(void) = .empty;
            var declared: @FieldType(Found, "declared") = .empty;
            var externs: std.StringHashMapUnmanaged(void) = .empty;
            var bound: std.StringHashMapUnmanaged(void) = .empty;
            // Module scopes as recovery tracks them: only `mod name {` opens
            // one, and a `use` in any other brace binds for that block alone.
            const Scope = struct { name: []const u8, module: bool };
            var scopes: std.ArrayList(Scope) = .empty;
            var scope: Scope = .{ .name = "", .module = true };
            var pending: ?[]const u8 = null;
            var i: usize = 0;
            while (i < ts.len) : (i += 1) {
                if (keyword(ts[i], "mod") and i + 1 < ts.len and ts[i + 1].kind == .word) {
                    const name = ts[i + 1].text;
                    try modules.put(arena, name, {});
                    try all.put(arena, name, {});
                    const inline_body = i + 2 < ts.len and ts[i + 2].is("{");
                    try declared.put(arena, try scoped(arena, self.room, scope.name, name), if (inline_body) .here else if (pathAttribute(ts, i)) .path_attribute else .file);
                    if (i + 2 < ts.len and ts[i + 2].is("{")) pending = try nested(arena, self.room, scope.name, name);
                } else if (keyword(ts[i], "use") and !(i + 1 < ts.len and ts[i + 1].is("<"))) {
                    // A type's `use<'a, T>` is no declaration.
                    const start = i + 1;
                    while (i < ts.len and !ts[i].is(";")) : (i += 1) if (ts[i].kind == .word) try all.put(arena, ts[i].text, {});
                    if (scope.module) try bindings(arena, self.room, scope.name, ts[start..i], &bound);
                } else if (keyword(ts[i], "extern") and i + 2 < ts.len and ts[i + 1].is("crate") and ts[i + 2].kind == .word) {
                    const alias = i + 4 < ts.len and keyword(ts[i + 3], "as") and ts[i + 4].kind == .word;
                    const name = ts[i + (if (alias) @as(usize, 4) else 2)].text;
                    if (alias) try all.put(arena, name, {});
                    try externs.put(arena, try scoped(arena, self.room, scope.name, name), {});
                } else if (ts[i].is("{")) {
                    try scopes.append(arena, scope);
                    scope = .{ .name = pending orelse scope.name, .module = pending != null };
                    pending = null;
                } else if (ts[i].is("}")) {
                    scope = scopes.pop() orelse .{ .name = "", .module = true };
                    pending = null;
                } else if (ts[i].is(";")) pending = null;
            }
            self.found = .{ .all = all, .modules = modules, .declared = declared, .externs = externs, .bound = bound };
        }
        return &self.found.?;
    }
};
/// The names the `use` tree `ts` binds in `scope`: each path's last segment,
/// the one before a `self`, or its alias.
fn bindings(arena: std.mem.Allocator, room: *Room, scope: []const u8, ts: []const l.Token, bound: *std.StringHashMapUnmanaged(void)) room_module.Error!void {
    // Where a path read inside a brace starts, and the segment before it.
    const Prefix = struct { root: []const u8 = "", parent: []const u8 = "" };
    var prefixes: std.ArrayList(Prefix) = .empty;
    var path: Prefix = .{};
    var last: []const u8 = "";
    var i: usize = 0;
    while (true) : (i += 1) {
        const end = i >= ts.len or ts[i].is(",") or ts[i].is("}");
        if (end) {
            const name = if (std.mem.eql(u8, last, "self")) path.parent else last;
            if (name.len > 0 and !std.mem.eql(u8, name, "_") and !std.mem.eql(u8, name, path.root)) try bound.put(arena, try scoped(arena, room, scope, name), {});
            if (i >= ts.len) return;
            if (ts[i].is("}")) path = prefixes.pop() orelse .{} else path = prefixes.last() orelse .{};
            last = "";
        } else if (ts[i].is("{")) {
            path.parent = last;
            try prefixes.append(arena, path);
            last = "";
        } else if (keyword(ts[i], "as")) {
            // The alias is the word after it, which takes the name's place.
            last = "";
        } else if (ts[i].kind == .word) {
            last = ts[i].text;
            if (path.root.len == 0) path.root = last;
        } else if (ts[i].is("*")) last = "";
    }
}
/// Whether `#[path = ...]` stands right before the `mod` at `i`.
fn pathAttribute(ts: []const l.Token, i: usize) bool {
    if (i == 0 or !ts[i - 1].is("]")) return false;
    var k = i - 1;
    while (k > 0 and !ts[k].is("[")) k -= 1;
    return k + 1 < i and ts[k + 1].is("path");
}
/// A word a path starts with, `name::`, that could name a crate: not
/// after `::`, `.` or `$`, not a function called with `::<`, and not a
/// primitive type (`u32::MAX`). The caller rules out names the file brought
/// in itself.
fn crateRoot(ts: []const l.Token, i: usize) bool {
    const t = ts[i];
    // `::` first: most words are not followed by one.
    if (i + 3 >= ts.len or ts[i + 1].offset != t.end or !ts[i + 1].is(":") or !ts[i + 2].is(":") or ts[i + 2].offset != ts[i + 1].end) return false;
    // Inside a path, after a method's `.`, or in a macro's `$crate`; the
    // `..` of a range or a struct update starts an expression, and the one
    // `:` of `name: serde::Value` a type or a value.
    if (i > 0 and (l.memberDot(ts, i - 1) or ts[i - 1].is("$"))) return false;
    if (i > 1 and ts[i - 1].is(":") and ts[i - 2].is(":") and ts[i - 2].end == ts[i - 1].offset) return false;
    if (ts[i + 3].is("<")) return false;
    return t.kind == .word and crateName(t.text) and !primitives.has(t.text);
}
/// The types every scope has, whose names shadow no crate a `use` spells.
const primitives: std.StaticStringMap(void) = .initComptime(.{
    .{"bool"}, .{"char"}, .{"str"},
    .{"u8"},   .{"u16"},  .{"u32"},
    .{"u64"},  .{"u128"}, .{"usize"},
    .{"i8"},   .{"i16"},  .{"i32"},
    .{"i64"},  .{"i128"}, .{"isize"},
    .{"f16"},  .{"f32"},  .{"f64"},
    .{"f128"},
});
/// A crate's name as code spells it: lower case or `_` first, and not a
/// keyword a path can start with.
fn crateName(word: []const u8) bool {
    if (word.len == 0 or !(std.ascii.isLower(word[0]) or word[0] == '_')) return false;
    if (word[0] != 'c' and word[0] != 's') return true;
    for ([_][]const u8{ "crate", "self", "super" }) |own| if (std.mem.eql(u8, word, own)) return false;
    return true;
}

const p = @import("../path.zig");
/// Whether `folder` is a package's: its manifest is selected, or no `src`
/// holds it, where every folder is a module's.
fn packageFolder(c: anytype, folder: []const u8) std.mem.Allocator.Error!bool {
    if ((try c.candidate(folder, "Cargo.toml", &.{""})) != null) return true;
    var above = folder;
    while (above.len > 0) : (above = p.dir(above)) if (std.mem.eql(u8, p.base(above), "src")) return false;
    return true;
}
/// Whether each `.rs` file in `folder` is the root of a crate of its own, as
/// Cargo finds a package's targets: `tests`, `benches` and `examples` beside
/// the manifest, and `src/bin`.
fn targetFolder(c: anytype, folder: []const u8) std.mem.Allocator.Error!bool {
    const name = p.base(folder);
    if (std.mem.eql(u8, name, "bin")) return std.mem.eql(u8, p.base(p.dir(folder)), "src");
    for ([_][]const u8{ "tests", "benches", "examples" }) |target| {
        if (std.mem.eql(u8, name, target)) return packageFolder(c, p.dir(folder));
    }
    return false;
}
/// Whether `from` is a crate's root, whose modules lie beside it: `lib.rs`,
/// `main.rs`, a file of a target folder, or a package's `build.rs`.
fn crateFile(c: anytype, from: []const u8) std.mem.Allocator.Error!bool {
    const name = p.base(from);
    if (std.mem.eql(u8, name, "lib.rs") or std.mem.eql(u8, name, "main.rs")) return true;
    if (std.mem.eql(u8, name, "build.rs") and try packageFolder(c, p.dir(from))) return true;
    return targetFolder(c, p.dir(from));
}
/// The folder `crate::` starts from in `from`: the nearest `src`, or in a
/// target folder that folder, or the one below it that holds a `main.rs`.
fn crateFolder(c: anytype, from: []const u8) std.mem.Allocator.Error![]const u8 {
    const dir = p.dir(from);
    const name = p.base(from);
    const root = try crateFile(c, from);
    if (root and !std.mem.eql(u8, name, "lib.rs") and !std.mem.eql(u8, name, "main.rs")) return dir;
    var below: []const u8 = "";
    var folder = dir;
    while (folder.len > 0) : (folder = p.dir(folder)) {
        if (std.mem.eql(u8, p.base(folder), "src")) return folder;
        if (try targetFolder(c, folder)) {
            if (below.len > 0 and (try c.candidate(below, "main.rs", &.{""})) != null) return below;
            return folder;
        }
        below = folder;
    }
    return if (root) dir else "";
}
pub fn resolve(c: anytype, from: []const u8, spec: Spec) types.ResolveError![]const []const u8 {
    if (spec.form == .rust_crate) return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    const a = c.allocator;
    const name = spec.name;
    var module_dir = p.dir(from);
    if (!std.mem.eql(u8, p.base(from), "mod.rs") and !try crateFile(c, from)) module_dir = from[0 .. from.len - ".rs".len];
    if (spec.scope.len > 0) module_dir = if (module_dir.len == 0) spec.scope else try std.mem.join(a, "/", &.{ module_dir, spec.scope });
    if (spec.form == .rust_mod) {
        if (try c.candidate(module_dir, name, &.{ ".rs", "/mod.rs" })) |v| try out.append(a, v);
    } else {
        var s = name;
        var base_dir = module_dir;
        // Whether the path starts in a module other than the one it stands in.
        var elsewhere = true;
        if (std.mem.startsWith(u8, s, "crate::")) {
            base_dir = try crateFolder(c, from);
            s = s[7..];
        } else if (std.mem.startsWith(u8, s, "super::")) {
            while (std.mem.startsWith(u8, s, "super::")) : (s = s[7..]) base_dir = p.dir(base_dir);
        } else {
            elsewhere = false;
            if (std.mem.startsWith(u8, s, "self::")) s = s[6..];
        }
        var rel: []const u8 = try std.mem.replaceOwned(u8, a, s, "::", "/");
        while (rel.len > 0) : (rel = p.dir(rel)) {
            if (rel.len > c.longest) continue;
            if (try c.candidate(base_dir, rel, &.{ ".rs", "/mod.rs" })) |v| {
                try out.append(a, v);
                break;
            }
        } else if (elsewhere) if (try moduleFile(c, from, base_dir)) |v| try out.append(a, v);
    }
    return out.toOwnedSlice(a);
}
/// The file of the module whose submodules lie in `dir`, which holds an item
/// no file below is named for (`use super::Thing`): `lib.rs` or else `main.rs`
/// for the crate's own folder. Null where that is `from` itself, as for an
/// inline module's `super`.
fn moduleFile(c: anytype, from: []const u8, dir: []const u8) std.mem.Allocator.Error!?[]const u8 {
    if (std.mem.eql(u8, dir, p.dir(from)) and try crateFile(c, from)) return null;
    const file = if (std.mem.eql(u8, dir, try crateFolder(c, from)))
        try c.candidate(dir, "lib.rs", &.{""}) orelse try c.candidate(dir, "main.rs", &.{""})
    else if (dir.len > 0)
        try c.candidate(p.dir(dir), p.base(dir), &.{ ".rs", "/mod.rs" })
    else
        null;
    return if (file != null and std.mem.eql(u8, file.?, from)) null else file;
}
pub const extensions = &[_][]const u8{".rs"};

pub fn testFileTokens(ts: []const l.Token) bool {
    var depth: usize = 0;
    for (ts, 0..) |t, i| {
        if (t.is("{")) depth += 1;
        if (t.is("}") and depth > 0) depth -= 1;
        if (depth == 0 and i + 7 < ts.len and t.is("#") and ts[i + 1].is("!") and ts[i + 2].is("[") and ts[i + 3].is("cfg") and ts[i + 4].is("(") and ts[i + 5].is("test") and ts[i + 6].is(")") and ts[i + 7].is("]")) return true;
    }
    return false;
}
