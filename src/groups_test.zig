const std = @import("std");
const g = @import("gantry.zig");
const groups_module = @import("rules/groups.zig");
const patterns_module = @import("rules/patterns.zig");
const a = std.testing.allocator;
const eq = std.testing.expectEqual;
const strings = std.testing.expectEqualStrings;

test "a group is the shortest leading part a pattern matches, a file's less its extension" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var globs: patterns_module.Globs = .{ .arena = arena.allocator() };
    const patterns = try globs.list(.path, &.{ "src/features/*", "plugins/*/*" });
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "src/features/cart/view/a.zig", "src/features/cart" },
        .{ "src/features/cart.zig", "src/features/cart" },
        .{ "src/features/cart.test.ts", "src/features/cart" },
        .{ "src/features/cart", "src/features/cart" },
        .{ "src/features/.hidden.zig", "src/features/.hidden" },
        .{ "src/features/v1.2/a.zig", "src/features/v1.2" },
        .{ "src/features", null },
        .{ "src/main.zig", null },
        .{ "plugins/a/b/c.zig", "plugins/a/b" },
        .{ "plugins/a.zig", null },
        .{ "", null },
    };
    for (cases) |case| {
        const got = groups_module.key(patterns, case[0]);
        try std.testing.expectEqual(case[1] == null, got == null);
        if (case[1]) |want| try std.testing.expectEqualStrings(want, got.?);
    }
}

const files = [_][]const u8{ "features/a.zig", "features/a/x.zig", "features/b/x.zig", "features/b/y.zig", "features/c/x.zig", "main.zig", "shared/log.zig", "shared/net.zig" };

test "files of one pattern's groups may not import each other's" {
    var graph = try g.Graph.fromEdges(a, &files, &.{
        .{ .from = "features/a.zig", .to = "features/a/x.zig" }, // One group.
        .{ .from = "features/b/x.zig", .to = "features/b/y.zig" },
        .{ .from = "main.zig", .to = "features/a.zig" }, // From no group.
        .{ .from = "features/a/x.zig", .to = "shared/log.zig" }, // To none.
        .{ .from = "features/b/x.zig", .to = "features/a.zig" },
        .{ .from = "features/a.zig", .to = "features/c/x.zig", .kind = .@"test" },
        .{ .from = "features/c/x.zig", .to = "features/b/y.zig" },
    });
    defer graph.deinit();
    var findings = try graph.check(a, .{
        .independent = &.{.{ .name = "features", .groups = &.{"features/*"}, .kind = .import, .because = "each ships alone", .severity = .warning }},
        .allowed = &.{ .{ .rule = "features", .from = "features/c/**", .to = "features/b/**" }, .{ .rule = "features", .from = "features/a.zig" } },
    });
    defer findings.deinit();
    try eq(2, findings.items().len);
    const finding = findings.items()[0];
    try eq(.sibling, finding.reason);
    try eq(g.rules.Severity.warning, finding.severity);
    try strings("each ships alone", finding.because);
    try strings("features/b/x.zig", finding.edge.?.from);
    try strings("features/a.zig", finding.edge.?.to);
    // The test edge is not of the rule's kind, so nothing needed its allowance.
    try eq(.stale, findings.items()[1].reason);
    try eq(g.rules.Severity.warning, findings.items()[1].severity);
}

test "a transitive rule finds the chain from one group to another through files of none" {
    const edges = [_]g.Edge{
        .{ .from = "features/a.zig", .to = "shared/log.zig" },
        .{ .from = "shared/log.zig", .to = "shared/net.zig" },
        .{ .from = "shared/net.zig", .to = "features/b/x.zig" },
        .{ .from = "features/b/x.zig", .to = "features/c/x.zig" },
        .{ .from = "main.zig", .to = "features/a.zig" },
        .{ .from = "shared/net.zig", .to = "features/a/x.zig" }, // Back into a's own group.
    };
    var reversed = edges;
    std.mem.reverse(g.Edge, &reversed);
    for ([_][]const g.Edge{ &edges, &reversed }) |list| {
        var graph = try g.Graph.fromEdges(a, &files, list);
        defer graph.deinit();
        const rule: g.rules.Independent = .{ .name = "features", .groups = &.{"features/*"}, .transitive = true };
        var findings = try graph.check(a, .{ .independent = &.{rule} });
        defer findings.deinit();
        // a reaches b through shared, b imports c; a does not reach c past b.
        const want = [_][]const []const u8{
            &.{ "features/a.zig", "shared/log.zig", "shared/net.zig", "features/b/x.zig" },
            &.{ "features/b/x.zig", "features/c/x.zig" },
        };
        try eq(want.len, findings.items().len);
        for (want, findings.items()) |chain, finding| {
            try eq(.sibling, finding.reason);
            try eq(chain.len, finding.chain.len);
            for (chain, finding.chain) |path, got| try strings(path, got);
            try strings(chain[0], finding.location().path);
        }
        var allowed = try graph.check(a, .{ .independent = &.{rule}, .allowed = &.{
            .{ .rule = "features", .from = "shared/net.zig", .to = "features/b/**" },
            .{ .rule = "features", .from = "main.zig" },
        } });
        defer allowed.deinit();
        try eq(2, allowed.items().len);
        try strings("features/b/x.zig", allowed.items()[0].chain[0]);
        try eq(.stale, allowed.items()[1].reason);
        try strings("main.zig", allowed.items()[1].allowance.?.from);
    }
}
