const tokens_module = @import("tokens.zig");
const diagnostic_module = @import("scan/diagnostic.zig");
const rust = @import("lang/rust.zig");
const std = @import("std");
const p = @import("path.zig");
const t = @import("types.zig");
const Frontend = @import("frontend.zig").Frontend;
pub fn file(language: t.Language, name: []const u8) bool {
    const base = p.base(name);
    return switch (language) {
        .go => std.mem.endsWith(u8, base, "_test.go"),
        .python => std.mem.startsWith(u8, base, "test_") or std.mem.endsWith(u8, base, "_test.py"),
        // Nimble runs `tests/**/t*.nim`; testament keeps the same layout.
        .nim => std.mem.startsWith(u8, base, "test") or (base[0] == 't' and (std.mem.startsWith(u8, name, "tests/") or std.mem.find(u8, name, "/tests/") != null)),
        .javascript => blk: {
            var dirs = std.mem.splitScalar(u8, name, '/');
            while (dirs.next()) |dir| if (std.mem.eql(u8, dir, "__tests__")) break :blk true;
            const stem = base[0 .. base.len - std.Io.Dir.path.extension(base).len];
            break :blk std.mem.endsWith(u8, stem, ".test") or std.mem.endsWith(u8, stem, ".spec");
        },
        // Maven and Gradle source sets: `src/test`, `src/testFixtures`,
        // `src/integrationTest`, `src/androidTest`.
        .java => blk: {
            var dirs = std.mem.splitScalar(u8, p.dir(name), '/');
            var after_src = false;
            while (dirs.next()) |dir| {
                if (after_src and (std.mem.startsWith(u8, dir, "test") or std.mem.endsWith(u8, dir, "Test"))) break :blk true;
                after_src = std.mem.eql(u8, dir, "src");
            }
            break :blk false;
        },
        else => false,
    };
}
/// Whether a test file as an import's target makes the edge `test`: only
/// where the import names more than the file and a non-test build leaves
/// the test file out. A Go or Java package import expands to the package's
/// files, and a Rust `mod` of a cfg(test) file is compiled out with it.
/// Elsewhere an import names one file, and only the importer decides: a
/// production import of a test file is a production edge.
pub fn targetDecides(language: t.Language, form: t.Form) bool {
    return switch (language) {
        .go, .java => true,
        .rust => form == .rust_mod,
        else => false,
    };
}
/// File-module declarations propagate cfg(test) through their descendants.
pub fn rustFiles(arena: std.mem.Allocator, gpa: std.mem.Allocator, strings: std.mem.Allocator, paths: []const []const u8, frontends: []const Frontend, ctx: anytype, context: anytype, comptime read: anytype, cached: []?t.Recovery, progress: *diagnostic_module.Progress, recorder: *tokens_module.Recorder) (diagnostic_module.ReadError(read) || t.ResolveError)!std.StringHashMapUnmanaged(void) {
    progress.at(.rust_tests, null);
    var marked: std.StringHashMapUnmanaged(void) = .empty;
    var declarations: std.ArrayList(t.Edge) = .empty;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    for (paths, 0..) |from, index| {
        if (!std.mem.endsWith(u8, from, ".rs")) continue;
        const s = scratch.allocator();
        defer _ = scratch.reset(.retain_capacity);
        const text = (try read(context, s, from)) orelse continue;
        progress.at(.rust_tests, from);
        const tokens = try recorder.lex(rust, frontends, s, index, from, .rust, text);
        if (rust.testFileTokens(tokens)) try marked.put(arena, from, {});
        const recovery = recorder.recover(rust, frontends, s, index, from, .rust, text, tokens) catch |err| {
            try progress.tolerate(err);
            if (cached.len > 0) cached[index] = .{};
            continue;
        };
        if (cached.len > 0) cached[index] = try recovery.clone(arena, strings);
        var resolver = ctx;
        resolver.allocator = s;
        for (recovery.specs) |spec| {
            if (spec.form != .rust_mod) continue;
            for (try resolver.targets(from, .rust, spec)) |to| try declarations.append(arena, .{ .from = from, .to = ctx.files.getKey(to).?, .kind = spec.kind });
        }
    }
    progress.at(.rust_tests, null);
    var changed = true;
    while (changed) {
        changed = false;
        for (declarations.items) |edge| if (edge.kind == .@"test" or marked.contains(edge.from)) {
            const entry = try marked.getOrPut(arena, edge.to);
            if (!entry.found_existing) changed = true;
        };
    }
    return marked;
}
