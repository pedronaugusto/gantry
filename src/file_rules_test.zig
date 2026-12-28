const std = @import("std");
const g = @import("gantry.zig");
const f = @import("testing/support.zig");
const formats = @import("testing/formats.zig");
const a = std.testing.allocator;
const eq = std.testing.expectEqual;
const strings = std.testing.expectEqualStrings;

const Found = struct { []const u8, g.rules.Violation.Reason };

/// `rules` finds `want`, files with their reasons, in `graph`.
fn expectFound(graph: *const g.Graph, rules: g.rules.Rules, want: []const Found) !void {
    var findings = try graph.check(a, rules);
    defer findings.deinit();
    for (want, 0..) |w, i| {
        if (i >= findings.items().len) break;
        try strings(w[0], findings.items()[i].path.?);
        try eq(w[1], findings.items()[i].reason);
    }
    try eq(want.len, findings.items().len);
}

test "files that must import something do so by file, by name or by a chain" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "cmd/by_chain.zig", .text = "const c = @import(\"by_file.zig\");" },
        .{ .path = "cmd/by_file.zig", .text = "const r = @import(\"../registry.zig\");" },
        .{ .path = "cmd/by_name.zig", .text = "const l = @import(\"logger\");" },
        .{ .path = "cmd/help.zig", .text = "const s = @import(\"std\");" },
        .{ .path = "cmd/none.zig", .text = "const s = @import(\"std\");" },
        .{ .path = "cmd/to_name.zig", .text = "const c = @import(\"by_name.zig\");" },
        .{ .path = "registry.zig" },
    } }).scan(a, .{});
    defer graph.deinit();
    const rule: g.rules.MustImport = .{ .name = "registered", .from = "cmd/*.zig", .to = &.{"registry.zig"}, .targets = &.{"log*"}, .except_from = &.{"cmd/help.zig"} };
    try expectFound(&graph, .{ .must_import = &.{rule} }, &.{ .{ "cmd/by_chain.zig", .unmet }, .{ "cmd/none.zig", .unmet }, .{ "cmd/to_name.zig", .unmet } });
    var chain = rule;
    chain.transitive = true;
    try expectFound(&graph, .{ .must_import = &.{chain} }, &.{.{ "cmd/none.zig", .unmet }});
    // An import of another kind does not count, by file or by name.
    var typed = chain;
    typed.kind = .type_only;
    typed.from = "cmd/by_*.zig";
    try expectFound(&graph, .{ .must_import = &.{typed} }, &.{ .{ "cmd/by_chain.zig", .unmet }, .{ "cmd/by_file.zig", .unmet }, .{ "cmd/by_name.zig", .unmet } });
    // The files that will do are asked nothing.
    try expectFound(&graph, .{ .must_import = &.{.{ .name = "all", .from = "registry.zig", .to = &.{"registry.zig"} }} }, &.{});
    for ([_]g.rules.MustImport{ .{ .name = "x", .from = "[" }, .{ .name = "x", .to = &.{"["} }, .{ .name = "x", .targets = &.{"["} }, .{ .name = "x", .except_from = &.{"["} } }) |bad| {
        try std.testing.expectError(error.InvalidPattern, graph.check(a, .{ .must_import = &.{bad} }));
    }
}

test "limits count distinct other files, once for several kinds and never the file itself" {
    var graph = try g.Graph.fromEdges(a, &.{ "a", "b", "c", "hub", "x/d" }, &.{
        .{ .from = "a", .to = "hub", .count = .fromRaw(9) },
        .{ .from = "a", .to = "hub", .kind = .type_only },
        .{ .from = "b", .to = "hub" },
        .{ .from = "x/d", .to = "hub" },
        .{ .from = "hub", .to = "hub" },
        .{ .from = "hub", .to = "c" },
        .{ .from = "hub", .to = "a", .kind = .type_only },
    });
    defer graph.deinit();
    // hub: a, b and x/d import it, and it imports a and c.
    const at_limit: g.rules.Limit = .{ .name = "n", .files = "hub", .min_dependents = 3, .max_dependents = 3, .max_dependencies = 2 };
    try expectFound(&graph, .{ .limits = &.{at_limit} }, &.{});
    try expectFound(&graph, .{ .limits = &.{.{ .name = "n", .files = "hub", .max_dependents = 2, .max_dependencies = 1 }} }, &.{ .{ "hub", .dependents }, .{ "hub", .dependencies } });
    try expectFound(&graph, .{ .limits = &.{.{ .name = "n", .files = "hub", .others = "*", .max_dependents = 2 }} }, &.{});
    try expectFound(&graph, .{ .limits = &.{.{ .name = "n", .files = "hub", .kind = .import, .max_dependencies = 1 }} }, &.{});
    try expectFound(&graph, .{ .limits = &.{.{ .name = "n", .min_dependents = 1 }} }, &.{ .{ "b", .dependents }, .{ "x/d", .dependents } });

    var findings = try graph.check(a, .{ .limits = &.{ .{ .name = "few", .files = "c", .min_dependents = 2 }, .{ .name = "many", .files = "hub", .max_dependencies = 0 } } });
    defer findings.deinit();
    try eq(g.rules.Measure{ .count = 1, .limit = 2 }, findings.items()[0].measure.?);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try g.report.json(&out.writer, &graph, findings.items());
    try formats.json(a, out.written());
    try std.testing.expect(std.mem.find(u8, out.written(), "\"path\": \"c\", \"measure\": {\"count\": 1, \"limit\": 2}}") != null);
    out.clearRetainingCapacity();
    try g.report.sarif(a, std.testing.io, &out.writer, findings.items(), {}, null, .{});
    try std.testing.expect(std.mem.find(u8, out.written(), "\"c is imported by 1 file, under the limit of 2\"") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), "\"hub imports 2 files, over the limit of 0\"") != null);
}
