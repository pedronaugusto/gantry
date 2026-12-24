//! Zig: a file's `@import`s with their member spellings, test kinds and liveness, read from std's own
//! tokenizer with no parse tree, and what an `@import` names. The liveness is lexical and errs towards
//! live: it resolves no declaration and no type.
const std = @import("std");
const types = @import("../types.zig");
const liveness = @import("zig/liveness.zig");
const StoredToken = @import("zig/token.zig").Token;
const Spec = types.Spec;
const p = @import("../path.zig");
pub fn resolve(c: anytype, from: []const u8, spec: Spec) types.ResolveError![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const a = c.allocator;
    const dir = p.dir(from);
    const name = spec.name;
    // A `.zig` or `.zon` name is a file beside the importer; any other a module.
    if (std.mem.endsWith(u8, name, ".zig") or std.mem.endsWith(u8, name, ".zon")) {
        if (try c.candidate(dir, name, &.{""})) |v| try out.append(a, v);
    } else for (c.named_modules, c.named_from) |m, named_from| {
        if (std.mem.eql(u8, name, m.name) and named_from.matches(from)) {
            if (try c.candidate("", m.path, &.{""})) |v| try out.append(a, v);
            break;
        }
    }
    return out.toOwnedSlice(a);
}
pub const extensions = &[_][]const u8{".zig"};

/// The file's imports in source order, then each use of a member of an import's alias, and the operand of
/// every `@import` that is not a string literal. `arena` owns what the result borrows beyond `source`.
/// With `seen`, the file's units reach the observer as they are read.
pub fn read(arena: std.mem.Allocator, source: []const u8, seen: ?*types.Observer) types.RecoverError!types.Recovery {
    // A token keeps its length beside its bracket's partner, in 32 bits.
    if (source.len > std.math.maxInt(u29)) return error.SourceTooLarge;
    const text = try arena.dupeSentinel(u8, source, 0);
    return if (text.len <= 1024) readBuilt(true, arena, text, seen) else readBuilt(false, arena, text, seen);
}
fn readBuilt(comptime small: bool, arena: std.mem.Allocator, source: [:0]const u8, seen: ?*types.Observer) types.RecoverError!types.Recovery {
    var builder: liveness.Builder(small) = .{};
    var buffer: [if (small) 2048 else 0]u8 = undefined;
    var storage: std.heap.BufferFirstAllocator = .init(&buffer, arena);
    var watch: Watch = if (seen) |observer| .{ .observer = observer } else undefined;
    const ts = try tokenize(small, arena, if (small) storage.allocator() else arena, source, if (seen != null) &watch else null, &builder);
    return recoverShaped(arena, source, ts, try builder.finish(arena, ts));
}

/// Hands the file's units to an observer with the one before each, which is as far back as one reads.
const Watch = struct {
    observer: *types.Observer,
    window: [2]types.Lexeme = undefined,
    held: usize = 0,

    fn unit(w: *Watch, kind: @FieldType(types.Lexeme, "kind"), text: []const u8, start: usize, finish: usize) error{OutOfMemory}!void {
        if (kind == .punctuation and !w.observer.punctuation) return;
        if (w.held == 2) w.window[0] = w.window[1] else w.held += 1;
        w.window[w.held - 1] = .{ .kind = kind, .text = text, .offset = start, .end = finish };
        try w.observer.token(w.observer, w.window[0..w.held]);
    }
    fn boundary(w: *Watch) void {
        if (w.observer.boundary) |call| call(w.observer);
    }
};

/// The file's tokens, each told to `seen` as it is read: a name (an `@"name"` decoded), keyword or
/// number is a word, and an operator is whole. The stored stream alone keeps a range's two dots apart.
fn tokenize(comptime small: bool, arena: std.mem.Allocator, storage: std.mem.Allocator, source: [:0]const u8, seen: ?*Watch, builder: *liveness.Builder(small)) types.RecoverError![]StoredToken {
    var lexer = std.zig.Tokenizer.init(source);
    var out: std.ArrayList(StoredToken) = .empty;
    try out.ensureTotalCapacityPrecise(storage, if (source.len < 1024) @min(source.len / 2 + 4, 32) else @min(source.len / 4 + 4, 512));
    while (true) {
        const token = lexer.next();
        const raw = source[token.loc.start..token.loc.end];
        switch (token.tag) {
            .eof => break,
            .doc_comment, .container_doc_comment => {},
            .char_literal, .multiline_string_literal_line, .invalid => {
                if (seen) |watch| watch.boundary();
            },
            .string_literal => {
                const text = if (raw.len >= 2) raw[1 .. raw.len - 1] else raw;
                try emit(storage, &out, StoredToken.init(.string_literal, text, token.loc.start, token.loc.end), source.len);
                if (seen) |watch| try watch.unit(.string, text, token.loc.start, token.loc.end);
            },
            .identifier, .number_literal => {
                const escaped = std.mem.startsWith(u8, raw, "@\"");
                const text = if (escaped) try std.zig.string_literal.parseAlloc(arena, raw[1..]) else raw;
                const stored = if (escaped) StoredToken.initEscaped(text, token.loc.start, token.loc.end) else StoredToken.init(token.tag, text, token.loc.start, token.loc.end);
                try emit(storage, &out, stored, source.len);
                if (seen) |watch| try watch.unit(.word, text, token.loc.start, token.loc.end);
            },
            .builtin => {
                try emit(storage, &out, StoredToken.init(.builtin, raw[0..1], token.loc.start, token.loc.start + 1), source.len);
                try emit(storage, &out, StoredToken.init(.identifier, raw[1..], token.loc.start + 1, token.loc.end), source.len);
                if (seen) |watch| {
                    try watch.unit(.punctuation, raw[0..1], token.loc.start, token.loc.start + 1);
                    try watch.unit(.word, raw[1..], token.loc.start + 1, token.loc.end);
                }
            },
            else => {
                if (@backingInt(token.tag) >= @backingInt(std.zig.Token.Tag.keyword_addrspace)) { // safe: standard keyword tags form the final contiguous enum group.
                    try emit(storage, &out, StoredToken.init(token.tag, raw, token.loc.start, token.loc.end), source.len);
                    if (seen) |watch| try watch.unit(.word, raw, token.loc.start, token.loc.end);
                } else {
                    // Ranges retain distinct dots; other operators stay whole in the stored stream.
                    if (raw.len != 0 and raw[0] != '.') {
                        try emit(storage, &out, StoredToken.init(token.tag, raw, token.loc.start, token.loc.end), source.len);
                    } else for (raw, 0..) |_, i| {
                        try emit(storage, &out, StoredToken.init(if (raw[i] == '.') .period else .asterisk, raw[i .. i + 1], token.loc.start + i, token.loc.start + i + 1), source.len);
                    }
                    if (seen) |watch| try watch.unit(.punctuation, raw, token.loc.start, token.loc.end);
                }
            },
        }
        // The std tag tells us which tokens can change structural state. Ordinary
        // identifiers/numbers need no second string dispatch during emission.
        switch (token.tag) {
            .keyword_test, .l_paren, .r_paren, .l_bracket, .r_bracket, .l_brace, .r_brace => try builder.token(arena, out.items[out.items.len - 1], out.items),
            .identifier => if (out.items[out.items.len - 1].is("is_test")) try builder.token(arena, out.items[out.items.len - 1], out.items),
            .builtin => if (std.mem.eql(u8, raw, "@import")) try builder.imported(arena, out.items.len - 2),
            else => {},
        }
    }
    return out.toOwnedSlice(storage);
}
inline fn emit(arena: std.mem.Allocator, out: *std.ArrayList(StoredToken), token: StoredToken, total: usize) error{OutOfMemory}!void {
    if (out.items.len == out.capacity) {
        if (out.items.len < 512) {
            try out.ensureUnusedCapacity(arena, 1);
        } else {
            const n = out.items.len;
            const projected = @as(u128, n) * total / @max(token.end(), 1); // safe: widening preserves the source-bounded token count.
            const capacity = @min(@max(projected, n + n / 2 + 16), 4 * n + 16);
            try out.ensureTotalCapacityPrecise(arena, @intCast(capacity));
        }
    }
    out.appendAssumeCapacity(token);
}

fn recoverShaped(arena: std.mem.Allocator, source: []const u8, ts: []const StoredToken, shape: liveness.Shape) error{ InvalidLiteral, OutOfMemory }!types.Recovery {
    var out: std.ArrayList(liveness.Spec) = .empty;
    var unsupported: std.ArrayList(types.UnsupportedReference) = .empty;
    var aliases: std.StringHashMapUnmanaged([]const u8) = .empty;
    for (shape.imports) |index| {
        const i: usize = index;
        const t = ts[i];
        if (i + 4 >= ts.len or !ts[i + 2].is("(") or ts[i + 3].kind() != .string or !ts[i + 4].is(")")) {
            try unsupported.append(arena, .{ .offset = t.offset, .expression = .zig_import });
            continue;
        }
        // Without an escape or a line break a literal is its own value.
        const plain = std.mem.findAny(u8, ts[i + 3].text(), "\\\n") == null;
        const name = if (plain) ts[i + 3].text() else try std.zig.string_literal.parseAlloc(arena, source[ts[i + 3].offset..ts[i + 3].end()]);
        try out.append(arena, .{ .import = .{ .name = name, .offset = t.offset }, .token = index });
        if (i + 6 < ts.len and ts[i + 5].is(".") and ts[i + 6].kind() == .word) {
            try out.append(arena, .{ .import = .{ .name = name, .member = ts[i + 6].text(), .offset = t.offset }, .token = index });
        }
        // const/var alias [: type] = @import(...); as used by layering checks.
        // The `;` comes first: it bounds the walk back to the declaration.
        if (i > 0 and ts[i - 1].is("=") and i + 5 < ts.len and ts[i + 5].is(";")) {
            var j = declarationStart(ts, i - 1);
            while (ts[j].is("pub") or ts[j].is("export") or ts[j].is("threadlocal") or ts[j].is("comptime")) j += 1;
            if (j + 1 < i and (ts[j].is("const") or ts[j].is("var")) and ts[j + 1].kind() == .word)
                try aliases.put(arena, ts[j + 1].text(), name);
        }
    }
    // Short streams have at most a handful of declarations. Specialising
    // the temporary table keeps its mask constant in the word loop.
    if (out.items.len > 0) {
        if (ts.len <= 128) try classify(64, arena, ts, shape, &out, aliases) else try classify(256, arena, ts, shape, &out, aliases);
    }
    const specs = try arena.alloc(types.Spec, out.items.len);
    for (out.items, specs) |found, *spec| spec.* = found.import;
    return .{ .specs = specs, .unsupported = try unsupported.toOwnedSlice(arena) };
}

/// Where the declaration whose `=` is at `equals` starts: after the
/// declaration, block or container field before it.
fn declarationStart(ts: []const StoredToken, equals: usize) usize {
    var j = equals;
    var depth: usize = 0;
    while (j > 0) : (j -= 1) {
        const before = ts[j - 1];
        if (before.is(")")) depth += 1;
        if (depth == 0 and (before.is(",") or before.is("("))) break;
        if (before.is("(")) depth -= 1;
        if (before.is(";") or before.is("{") or before.is("}")) break;
    }
    return j;
}

fn classify(comptime capacity: usize, arena: std.mem.Allocator, ts: []const StoredToken, shape: liveness.Shape, out: *std.ArrayList(liveness.Spec), aliases: std.StringHashMapUnmanaged([]const u8)) std.mem.Allocator.Error!void {
    // No recovered reference borrows this table after classification.
    var slots: [capacity]u32 = undefined;
    // A short stream has at most 128 members and references. Its member
    // lists, name links and grouped traversal fit in this bounded workspace.
    // One allocator owns all of that temporary state until classification.
    var buffer: [if (capacity == 64) 24 * 1024 else 0]u8 = undefined;
    var scratch: std.heap.FixedBufferAllocator = .init(&buffer);
    const workspace = if (capacity == 64) scratch.allocator() else arena;
    var words = try liveness.Words.init(workspace, ts, shape, &slots);
    var alias_lengths: u64 = 0;
    var alias_names = aliases.keyIterator();
    while (alias_names.next()) |name| alias_lengths |= @as(u64, 1) << @intCast(@min(name.len, 63));
    for (ts, 0..) |t, i| {
        if (t.kind() == .string) try words.see(capacity, i);
        if (t.kind() != .word) continue;
        try words.see(capacity, i);
        if (alias_lengths & (@as(u64, 1) << @intCast(@min(t.text().len, 63))) == 0) continue;
        if (i + 2 >= ts.len or !dot(ts[i + 1]) or ts[i + 2].kind() != .word) continue;
        if (i > 0 and dot(ts[i - 1])) continue;
        if (aliases.get(t.text())) |name| {
            try out.append(arena, .{ .import = .{ .name = name, .member = ts[i + 2].text(), .offset = t.offset }, .token = @intCast(i) });
        }
    }
    try words.classify(workspace, out.items);
}

inline fn dot(t: StoredToken) bool {
    return t.tag == .period;
}
