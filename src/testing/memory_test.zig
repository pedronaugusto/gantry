const lexer_module = @import("../lexer.zig");
const std = @import("std");
const g = @import("../gantry.zig");
const f = @import("support.zig");
const Counting = @import("shakedown").alloc.Counting;
const a = std.testing.allocator;

/// A Go module whose `app` files each import package `lib`, so every one
/// has an edge to every `lib` file; `big/big.go` is read between them.
const Module = struct {
    importers: usize,
    members: usize,
    big: []const u8 = "",
    counter: Counting = .init(a),
    before_big: usize = 0,
    after_big: usize = 0,
    fn read(self: *Module, s: std.mem.Allocator, _: std.Io, path: []const u8) !?[]const u8 {
        if (std.mem.eql(u8, path, "go.mod")) return "module example.org/m";
        if (std.mem.eql(u8, path, "big/big.go")) {
            self.before_big = self.counter.live_bytes;
            return self.big;
        }
        if (std.mem.eql(u8, path, "lib/l0.go") and self.after_big == 0) self.after_big = self.counter.live_bytes;
        if (std.mem.startsWith(u8, path, "app/")) return "package app\nimport \"example.org/m/lib\"\n";
        const value = try s.dupe(u8, "package lib\n");
        return value;
    }
    /// The edges scanned, with the most bytes the scan held at once.
    fn scan(self: *Module) !struct { usize, usize } {
        var arena: std.heap.ArenaAllocator = .init(a);
        defer arena.deinit();
        const s = arena.allocator();
        var paths: std.ArrayList([]const u8) = .empty;
        try paths.append(s, "go.mod");
        if (self.big.len > 0) try paths.append(s, "big/big.go");
        for (0..self.importers) |i| try paths.append(s, try s.print("app/a{d}.go", .{i}));
        for (0..self.members) |i| try paths.append(s, try s.print("lib/l{d}.go", .{i}));
        var graph = try g.scan(self.counter.allocator(), std.testing.io, paths.items, self, read, .{ .manifests = false });
        defer graph.deinit();
        return .{ graph.edges().len, self.counter.peak_bytes };
    }
};

test "scan holds edges outside graph storage until they are coalesced" {
    var module: Module = .{ .importers = 120, .members = 120 };
    const edges, const peak = try module.scan();
    try std.testing.expectEqual(120 * 120, edges);
    // The returned edges, and no outgrown copies of them beside it.
    try std.testing.expect(peak < 4 * edges * @sizeOf(g.Edge));
}

test "scan returns a large file's scratch before reading the next" {
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(a);
    try source.appendSlice(a, "package big\n");
    // Half of these tokens are well over the scratch a scan keeps between files, also on a 32-bit
    // machine, whose tokens are half the bytes.
    for (0..40_000) |_| try source.appendSlice(a, "var x = 1\n");
    var module: Module = .{ .importers = 1, .members = 1, .big = source.items };
    _ = try module.scan();
    const tokens = 200_002 * @sizeOf(lexer_module.Token);
    try std.testing.expect(module.counter.peak_bytes > tokens);
    try std.testing.expect(module.after_big - module.before_big < tokens / 2);
}

/// A file that is `head`, `long` bytes of one name, `middle`, `unit` over and
/// over for `repeated` bytes, and `tail`.
const Dense = struct {
    path: []const u8,
    head: []const u8,
    long: usize = 0,
    middle: []const u8 = "",
    unit: []const u8,
    repeated: usize = 16 * 1024,
    tail: []const u8 = "",
    /// What the scan makes of it.
    outcome: enum { read, too_large, unsupported } = .read,
};
const dense = [_]Dense{
    .{ .path = "src/a.rs", .head = "use crate", .unit = "::a", .repeated = 4 * 1024, .tail = ";" },
    .{ .path = "src/a.rs", .head = "use ", .long = 16 * 1024, .middle = "::{", .unit = "b,", .tail = "};", .outcome = .too_large },
    .{ .path = "src/a.rs", .head = "mod ", .long = 16 * 1024, .middle = "{", .unit = "use crate::b;", .tail = "}", .outcome = .too_large },
    .{ .path = "src/a.rs", .head = "", .unit = "mod a{", .repeated = 32 * 1024, .outcome = .too_large },
    .{ .path = "a.py", .head = "from ", .long = 16 * 1024, .middle = " import ", .unit = "b,", .outcome = .too_large },
    .{ .path = "a.py", .head = "__all__ = ['b']\nfrom m import ", .unit = "b,", .repeated = 2 * 1024 },
    .{ .path = "a.nim", .head = "import ", .long = 16 * 1024, .middle = "/[", .unit = "b,", .tail = "]", .outcome = .too_large },
    .{ .path = "a.zig", .head = "const p = @import(\"", .long = 16 * 1024, .middle = "\");\n", .unit = "const x = p.m;\n", .outcome = .too_large },
    .{ .path = "a.md", .head = "[a]: ", .long = 16 * 1024, .middle = "\n\n", .unit = "[a] ", .outcome = .too_large },
    .{ .path = "pom.xml", .head = "<project><properties><p>", .long = 64 * 1024, .middle = "</p></properties><dependencies>", .unit = "<dependency><groupId>${p}</groupId><artifactId>b</artifactId></dependency>", .repeated = 64 * 1024, .tail = "</dependencies></project>", .outcome = .unsupported },
    .{ .path = "Cargo.toml", .head = "[target.", .long = 16 * 1024, .middle = ".dependencies]\n", .unit = "a=\"1\"\n" },
    .{ .path = "a.nimble", .head = "feature \"", .long = 16 * 1024, .middle = "\":\n", .unit = "  requires \"a\"\n" },
};

test "scan memory stays within a multiple of the text, however names are spelled" {
    for (dense) |case| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(a);
        try text.appendSlice(a, case.head);
        try text.appendNTimes(a, 'a', case.long);
        try text.appendSlice(a, case.middle);
        for (0..case.repeated / case.unit.len) |_| try text.appendSlice(a, case.unit);
        try text.appendSlice(a, case.tail);
        const fixture: f.Fixture = .{ .items = &.{.{ .path = case.path, .text = text.items }} };
        var counter: Counting = .init(a);
        var graph = try fixture.scan(counter.allocator(), .{ .kinds = &.{ .import, .@"test", .link } });
        defer graph.deinit();
        // A scan's own storage, then tokens, records and names by the byte.
        if (counter.peak_bytes > 4 * 1024 * 1024 + 512 * text.items.len) {
            std.debug.print("{s} ({s}…): {d} bytes held for {d} of text\n", .{ case.path, case.head, counter.peak_bytes, text.items.len });
            return error.TestUnboundedMemory;
        }
        try std.testing.expectEqual(case.outcome == .unsupported, graph.unsupported().len > 0);
        if (case.outcome == .too_large) try f.invalid(&graph, case.path, error.SourceTooLarge) else try std.testing.expectEqual(0, graph.invalid().len);
    }
}
