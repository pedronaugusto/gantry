const std = @import("std");
const g = @import("gantry.zig");
const f = @import("testing/support.zig");
const lines_module = @import("lines.zig");
const a = std.testing.allocator;
const eq = std.testing.expectEqual;

test "a line starts after each newline, and a column is counted in bytes from 1" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source = "ab\n\r\né = 1\n";
    // Offsets: a 0, b 1, \n 2, \r 3, \n 4, é 5-6, ' ' 7, = 8, \n 11, end 12.
    const lines: lines_module.Lines = try .init(arena.allocator(), source, source.len);
    const cases = [_]g.Position{
        .{ .offset = 0, .line = 1, .column = 1 },
        .{ .offset = 2, .line = 1, .column = 3 },
        .{ .offset = 3, .line = 2, .column = 1 },
        .{ .offset = 5, .line = 3, .column = 1 },
        .{ .offset = 8, .line = 3, .column = 4 },
        .{ .offset = 12, .line = 4, .column = 1 },
        .{ .offset = 20, .line = 4, .column = 9 },
    };
    for (cases) |want| try std.testing.expectEqual(want, lines.at(want.offset));
    const far = lines.at(std.math.maxInt(usize));
    try std.testing.expectEqual(4, far.line);
}

test "specs are placed in any order, an empty source among them" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const placed = try lines_module.locate(arena.allocator(), "x\ny\nz", &.{ .{ .name = "z", .offset = 4 }, .{ .name = "x", .offset = 0 }, .{ .name = "y", .offset = 2 } });
    for ([_]usize{ 3, 1, 2 }, placed) |line, spec| {
        try std.testing.expectEqual(line, spec.line);
        try std.testing.expectEqual(1, spec.column);
    }
    const past = try lines_module.locate(arena.allocator(), "", &.{.{ .name = "a", .offset = 7 }});
    try std.testing.expectEqual(1, past[0].line);
    try std.testing.expectEqual(8, past[0].column);
}

test "a scanned edge, its reference and a raw import are at the import's line, whatever the language" {
    const cases = [_]struct { path: []const u8, text: []const u8, to: []const u8, line: usize }{
        .{ .path = "a.zig", .text = "// first\nconst b =\n    @import(\"b.zig\");\n", .to = "b.zig", .line = 3 },
        .{ .path = "a.ts", .text = "\n\nimport { x } from './b';\n", .to = "b.ts", .line = 3 },
        .{ .path = "a.py", .text = "import os\nimport b\n", .to = "b.py", .line = 2 },
        .{ .path = "a.c", .text = "/* a\n */\n#include \"b.h\"\n", .to = "b.h", .line = 3 },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.path});
        var graph = try (f.Fixture{ .items = &.{ .{ .path = case.path, .text = case.text }, .{ .path = case.to } } }).scan(a, .{});
        defer graph.deinit();
        try eq(1, graph.edges().len);
        const at = graph.edges()[0].at.?;
        try eq(case.line, at.line);
        const last = graph.references()[graph.references().len - 1];
        try eq(case.line, last.line);
        try eq(last.column, at.column);
        try eq(last.offset, at.offset);
        // The column is what is left of the offset past the line's start.
        const start = if (std.mem.findScalarLast(u8, case.text[0..at.offset], '\n')) |newline| newline + 1 else 0;
        try eq(at.offset - start + 1, at.column);
        var raw = try f.imports(a, g.languageOf(case.path).?, case.text);
        defer raw.deinit();
        try eq(case.line, raw.items()[raw.items().len - 1].line);
    }
}

test "an edge read twice keeps its first place, for links and package files too" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "a.zig", .text = "const std = @import(\"std\");\nconst x = @import(\"b.zig\");\nconst y = @import(\"b.zig\");\n" },
        .{ .path = "b.zig" },
        .{ .path = "go.mod", .text = "module example.org/m\n" },
        .{ .path = "app/a.go", .text = "package app\n\nimport \"example.org/m/lib\"\n" },
        .{ .path = "lib/x.go", .text = "package lib\n" },
        .{ .path = "lib/y.go", .text = "package lib\n" },
        .{ .path = "notes.md", .text = "none\n\nsee [b](b.zig)\nand [b](b.zig)\n" },
    } }).scan(a, .{ .kinds = &.{ .import, .link } });
    defer graph.deinit();
    var seen: usize = 0;
    for (graph.edges()) |edge| {
        const at = edge.at.?;
        if (std.mem.eql(u8, edge.from, "a.zig")) {
            try eq(2, edge.count.raw());
            try eq(2, at.line);
        } else if (std.mem.eql(u8, edge.from, "app/a.go")) {
            try eq(3, at.line);
        } else {
            try eq(g.Kind.link, edge.kind);
            try eq(2, edge.count.raw());
            try eq(3, at.line);
        }
        seen += 1;
    }
    try eq(4, seen);
}

test "a caller's edges keep the first place in any order, and an aggregate has none" {
    const edges = [_]g.Edge{
        .{ .from = "src/a", .to = "lib/b" },
        .{ .from = "src/a", .to = "lib/b", .at = .{ .offset = 40, .line = 4, .column = 1 } },
        .{ .from = "src/a", .to = "lib/b", .at = .{ .offset = 9, .line = 2, .column = 3 } },
    };
    for ([_][3]usize{ .{ 0, 1, 2 }, .{ 2, 1, 0 }, .{ 1, 2, 0 } }) |order| {
        var graph = try g.Graph.fromEdges(a, &.{ "src/a", "lib/b" }, &.{ edges[order[0]], edges[order[1]], edges[order[2]] });
        defer graph.deinit();
        try eq(1, graph.edges().len);
        try eq(g.Position{ .offset = 9, .line = 2, .column = 3 }, graph.edges()[0].at.?);
        var dirs = try graph.aggregate(a, 1);
        defer dirs.deinit();
        try eq(null, dirs.edges()[0].at);
    }
}

test "every finding lies where its evidence does" {
    const token: g.rules.TokenRule = .{ .name = "word", .tokens = &.{"secret"} };
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "a.zig", .text = "const s = @import(\"std\");\nconst b = @import(\"b.zig\");\nconst c = secret;\n" },
        .{ .path = "b.zig", .text = "\nconst c = @import(\"c.zig\");\n" },
        .{ .path = "c.zig" },
    } }).scan(a, .{ .tokens = &.{token} });
    defer graph.deinit();
    var findings = try graph.check(a, .{
        .forbidden = &.{
            .{ .name = "a to b", .from = "a.zig", .to = "b.zig" },
            .{ .name = "a to c", .from = "a.zig", .to = "c.zig", .transitive = true },
        },
        .references = &.{.{ .name = "no std", .target = "std" }},
        .tokens = &.{token},
        .required = &.{.{ .name = "readme", .paths = &.{"README.md"} }},
    });
    defer findings.deinit();
    const want = [_]struct { []const u8, ?usize }{ .{ "a.zig", 2 }, .{ "a.zig", 2 }, .{ "a.zig", 1 }, .{ "a.zig", 3 }, .{ "README.md", null } };
    try eq(want.len, findings.items().len);
    for (want, findings.items()) |w, finding| {
        const location = finding.location();
        try std.testing.expectEqualStrings(w[0], location.path);
        try eq(w[1], if (location.at) |at| at.line else null);
    }
}
