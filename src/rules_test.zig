const std = @import("std");
const g = @import("gantry.zig");
const f = @import("testing/support.zig");
const a = std.testing.allocator;
const eq = std.testing.expectEqual;
const expect = std.testing.expect;
test "path globs are component-aware and double-star covers zero directories" {
    const cases = [_]struct { pattern: []const u8, path: []const u8, want: bool }{
        .{ .pattern = "src/**/*.zig", .path = "src/main.zig", .want = true },
        .{ .pattern = "src/**/*.zig", .path = "src/deep/main.zig", .want = true },
        .{ .pattern = "src/*.zig", .path = "src/deep/main.zig", .want = false },
        .{ .pattern = "**/main.zig", .path = "main.zig", .want = true },
        .{ .pattern = "**/a/**/b", .path = "x/a/z/a/b", .want = true },
        .{ .pattern = "**/a/**/b", .path = "x/a/z/a/c", .want = false },
        .{ .pattern = "a?c*", .path = "abcde", .want = true },
        .{ .pattern = "a?c*", .path = "dir/abcde", .want = false },
        .{ .pattern = "**/a?c*", .path = "dir/abcde", .want = true },
        .{ .pattern = "src/*", .path = "src/deep/x", .want = false },
        .{ .pattern = "src/**", .path = "src", .want = false },
        .{ .pattern = "src/**", .path = "src/x", .want = true },
        .{ .pattern = "src/[ab].zig", .path = "src/b.zig", .want = true },
        .{ .pattern = "src/[ab].zig", .path = "src/[ab].zig", .want = false },
        .{ .pattern = "src/\\*.zig", .path = "src/*.zig", .want = true },
        .{ .pattern = "src/\\*.zig", .path = "src/a.zig", .want = false },
        .{ .pattern = "src/**", .path = "src2/x", .want = false },
        .{ .pattern = "**", .path = "", .want = true },
        .{ .pattern = "*.zig", .path = "main.ZIG", .want = false },
        .{ .pattern = "a*b?d", .path = "a12b3d", .want = true },
    };
    for (cases) |case| try eq(case.want, try g.rules.matches(case.pattern, case.path));
}
test "fixture: layers entry exceptions required modules and no cycles are data" {
    var graph = try g.Graph.fromEdges(a, &.{ "daemon/leaf.zig", "daemon/station.zig", "daemon/main.zig", "daemon/tests.zig", "daemon/a.zig", "daemon/b.zig" }, &.{
        .{ .from = "daemon/leaf.zig", .to = "daemon/station.zig" },
        .{ .from = "daemon/station.zig", .to = "daemon/main.zig" },
        .{ .from = "daemon/tests.zig", .to = "daemon/main.zig" },
        .{ .from = "daemon/a.zig", .to = "daemon/b.zig" },
        .{ .from = "daemon/b.zig", .to = "daemon/a.zig" },
    });
    defer graph.deinit();
    var findings_owned = try graph.check(a, .{
        .ordered = &.{.{ .name = "layers", .layers = &.{
            .{ .name = "leaves", .patterns = &.{} }, .{ .name = "station", .patterns = &.{"daemon/station.zig"} }, .{ .name = "entry", .patterns = &.{"daemon/main.zig"} }, .{ .name = "tests", .patterns = &.{"daemon/tests.zig"} },
        } }},
        .nothing_imports = &.{.{ .name = "entry", .to = "**/main.zig" }},
        .allowed = &.{.{ .rule = "entry", .from = "daemon/tests.zig", .to = "daemon/main.zig" }},
        .required = &.{.{ .name = "named modules", .paths = &.{ "daemon/station.zig", "daemon/missing.zig" } }},
        .cycles = &.{.{ .name = "acyclic" }},
    });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(5, findings.len);
    try eq(.upward, findings[0].reason);
    try eq(.upward, findings[1].reason);
    try eq(.entry, findings[2].reason);
    try eq(.missing, findings[3].reason);
    try eq(.cycle, findings[4].reason);
    try std.testing.expectEqualStrings("daemon/station.zig", findings[2].edge.?.from);
}
test "every matching edge restriction reports and allowances waive only their named rule" {
    var graph = try g.Graph.fromEdges(a, &.{ "a", "b" }, &.{ .{ .from = "a", .to = "b" }, .{ .from = "a", .to = "b", .kind = .asset } });
    defer graph.deinit();
    var findings_owned = try graph.check(a, .{
        .forbidden = &.{ .{ .name = "first" }, .{ .name = "second", .kind = .import } },
        .allowed = &.{.{ .rule = "first", .from = "a", .to = "b" }},
    });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(1, findings.len);
    try std.testing.expectEqualStrings("second", findings[0].rule);
    try eq(g.Kind.import, findings[0].edge.?.kind);
}
test "fixture: proto packages confined packages and forbidden member access" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "proto/root.zig", .text = "const s = @import(\"std\"); const l = @import(\"strand\"); const x = @import(\"lookout\"); const y = @import(\"../daemon/main.zig\");" },
        .{ .path = "daemon/main.zig", .text = "const p = @import(\"proto\"); const m = p\n.mirror; const m2 = @import(\"proto\").mirror; const l = @import(\"lookout\");" },
        .{ .path = "daemon/filewatch.zig", .text = "const l = @import(\"lookout\");" },
    } }).scan(a, .{ .named_modules = &.{.{ .name = "proto", .path = "proto/root.zig" }} });
    defer graph.deinit();
    var findings_owned = try graph.check(a, .{
        .forbidden = &.{.{ .name = "proto siblings", .from = "proto/**", .to = "**" }},
        .allowed = &.{.{ .rule = "proto siblings", .from = "proto/**", .to = "proto/*" }},
        .references = &.{
            .{ .name = "proto packages", .from = "proto/**", .unresolved_only = true, .except_targets = &.{ "std", "strand" } },
            .{ .name = "watcher owner", .target = "lookout", .except_from = &.{"daemon/filewatch.zig"} },
            .{ .name = "client mirror", .from = "daemon/**", .target = "proto", .member = "mirror" },
        },
    });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(7, findings.len);
    // No file of proto imports another, so nothing needs the allowance.
    try eq(.stale, findings[6].reason);
    var members: usize = 0;
    for (findings) |v| if (std.mem.eql(u8, v.rule, "client mirror")) {
        members += 1;
        try expect(v.reference.?.member != null);
    };
    try eq(2, members);
}
test "a member rule sees uses through a Zig import however it is declared" {
    for ([_][]const u8{
        "const p = @import(\"proto\"); const m = p.mirror;",
        "pub const p = @import(\"proto\"); const m = p.mirror;",
        "threadlocal var p = @import(\"proto\"); const m = p.mirror;",
        "id: u32, map: Map(u8, u8), const p = @import(\"proto\"); const m = p.mirror;",
        "pub const p: Map(u8, u8) = @import(\"proto\"); const m = p.mirror;",
    }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        var graph = try (f.Fixture{ .items = &.{.{ .path = "daemon/main.zig", .text = text }} }).scan(a, .{});
        defer graph.deinit();
        var findings = try graph.check(a, .{ .references = &.{.{ .name = "client mirror", .target = "proto", .member = "mirror" }} });
        defer findings.deinit();
        try eq(1, findings.items().len);
    }
}
test "first matching layer wins and unspecified paths default to zero" {
    var graph = try g.Graph.fromEdges(a, &.{ "leaf", "high" }, &.{ .{ .from = "leaf", .to = "high" }, .{ .from = "high", .to = "leaf" } });
    defer graph.deinit();
    var findings_owned = try graph.check(a, .{ .ordered = &.{.{ .name = "layers", .layers = &.{ .{ .name = "empty", .patterns = &.{} }, .{ .name = "high", .patterns = &.{"high"} }, .{ .name = "fallback", .patterns = &.{"**"} } } }} });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(1, findings.len);
    try std.testing.expectEqualStrings("high", findings[0].edge.?.from);
}

test "raw import name rules are exact across package paths" {
    var graph = try (f.Fixture{ .items = &.{.{ .path = "a.ts", .text = "import 'lookout'; import 'vendor/lookout';" }} }).scan(a, .{});
    defer graph.deinit();
    var findings_owned = try graph.check(a, .{ .references = &.{.{ .name = "owner", .target = "lookout" }} });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(1, findings.len);
    try std.testing.expectEqualStrings("lookout", findings[0].reference.?.name);
}
test "fixture: proto sibling boundary covers unresolved and normalized literal paths" {
    var graph = try (f.Fixture{ .items = &.{.{ .path = "proto/root.zig", .text = "const a = @import(\"./ok.zig\"); const b = @import(\"x/../ok.zig\"); const c = @import(\"../daemon/missing.zig\"); const d = @import(\"nested/missing.zig\"); const s = @import(\"std\");" }} }).scan(a, .{});
    defer graph.deinit();
    var findings_owned = try graph.check(a, .{ .references = &.{.{ .name = "siblings", .from = "proto/*", .suffix = ".zig", .relative = true, .except_targets = &.{"proto/*.zig"} }} });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(2, findings.len);
    try std.testing.expectEqualStrings("../daemon/missing.zig", findings[0].reference.?.name);
    try std.testing.expectEqualStrings("nested/missing.zig", findings[1].reference.?.name);
}

fn expectChain(want: []const []const u8, got: []const []const u8) !void {
    try eq(want.len, got.len);
    for (want, got) |w, x| try std.testing.expectEqualStrings(w, x);
}

test "a transitive rule catches the chain one intermediate file hides from a direct rule" {
    var graph = try g.Graph.fromEdges(a, &.{ "ui/view.zig", "ui/panel.zig", "core/model.zig", "core/cache.zig", "db/store.zig", "db/index.zig", "ui/alone.zig" }, &.{
        .{ .from = "ui/view.zig", .to = "core/model.zig" },
        .{ .from = "core/model.zig", .to = "db/store.zig" },
        .{ .from = "ui/view.zig", .to = "core/cache.zig" },
        .{ .from = "core/cache.zig", .to = "db/index.zig" },
        .{ .from = "ui/panel.zig", .to = "db/index.zig", .kind = .type_only },
        .{ .from = "db/store.zig", .to = "db/index.zig" },
    });
    defer graph.deinit();
    // The direct rule sees only ui/panel's edge.
    var direct_owned = try graph.check(a, .{ .forbidden = &.{.{ .name = "ui to db", .from = "ui/**", .to = "db/**" }} });
    defer direct_owned.deinit();
    const direct = direct_owned.items();
    try eq(1, direct.len);
    try std.testing.expectEqualStrings("ui/panel.zig", direct[0].edge.?.from);
    try eq(0, direct[0].chain.len);

    var findings_owned = try graph.check(a, .{ .forbidden = &.{.{ .name = "ui to db", .from = "ui/**", .to = "db/**", .transitive = true }} });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(2, findings.len);
    // Two chains of two edges: the first path at each position wins.
    try expectChain(&.{ "ui/panel.zig", "db/index.zig" }, findings[0].chain);
    try expectChain(&.{ "ui/view.zig", "core/cache.zig", "db/index.zig" }, findings[1].chain);
    try eq(.forbidden, findings[1].reason);
    try std.testing.expectEqualStrings("core/cache.zig", findings[1].edge.?.to);
    try std.testing.expectEqualStrings("db/index.zig", findings[1].path.?);

    // An allowance takes its edges out of the chains; a kind narrows them.
    var allowed_owned = try graph.check(a, .{
        .forbidden = &.{ .{ .name = "ui to db", .from = "ui/**", .to = "db/**", .transitive = true }, .{ .name = "values", .from = "ui/**", .to = "db/**", .kind = .type_only, .transitive = true } },
        .allowed = &.{ .{ .rule = "ui to db", .from = "core/cache.zig" }, .{ .rule = "ui to db", .kind = .type_only } },
    });
    defer allowed_owned.deinit();
    const allowed = allowed_owned.items();
    try eq(2, allowed.len);
    try expectChain(&.{ "ui/view.zig", "core/model.zig", "db/store.zig" }, allowed[0].chain);
    try std.testing.expectEqualStrings("values", allowed[1].rule);
    try expectChain(&.{ "ui/panel.zig", "db/index.zig" }, allowed[1].chain);
}

test "a transitive chain stops at its first target and a file in both sets needs an edge" {
    var graph = try g.Graph.fromEdges(a, &.{ "x/a", "x/b", "x/c" }, &.{
        .{ .from = "x/a", .to = "x/b" },
        .{ .from = "x/b", .to = "x/c" },
    });
    defer graph.deinit();
    var findings_owned = try graph.check(a, .{ .forbidden = &.{.{ .name = "inside", .from = "x/*", .to = "x/*", .transitive = true }} });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(2, findings.len);
    try expectChain(&.{ "x/a", "x/b" }, findings[0].chain);
    try expectChain(&.{ "x/b", "x/c" }, findings[1].chain);
}

test "transitive layers report chains through unlayered files, once per file and higher layer" {
    var graph = try g.Graph.fromEdges(a, &.{ "low/a", "low/b", "util/u", "util/v", "mid/m", "high/h" }, &.{
        .{ .from = "low/a", .to = "util/u" },
        .{ .from = "util/u", .to = "util/v" },
        .{ .from = "util/v", .to = "high/h" },
        .{ .from = "util/u", .to = "mid/m" },
        .{ .from = "low/b", .to = "mid/m" },
        .{ .from = "mid/m", .to = "high/h" },
        .{ .from = "high/h", .to = "util/u" },
    });
    defer graph.deinit();
    const layers = [_]g.rules.Layer{
        .{ .name = "low", .patterns = &.{"low/**"} },
        .{ .name = "mid", .patterns = &.{"mid/**"} },
        .{ .name = "high", .patterns = &.{"high/**"} },
    };
    // Directly, util is the default (lowest) layer: its edges up are found,
    // but not that low/a reaches high through it.
    var direct_owned = try graph.check(a, .{ .ordered = &.{.{ .name = "layers", .layers = &layers }} });
    defer direct_owned.deinit();
    const direct = direct_owned.items();
    try eq(4, direct.len);
    var findings_owned = try graph.check(a, .{ .ordered = &.{.{ .name = "layers", .layers = &layers, .transitive = true }} });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(4, findings.len);
    try expectChain(&.{ "low/a", "util/u", "mid/m" }, findings[0].chain);
    try expectChain(&.{ "low/a", "util/u", "util/v", "high/h" }, findings[1].chain);
    try expectChain(&.{ "low/b", "mid/m" }, findings[2].chain);
    // low/b reaches high only through mid, a layered file: that chain is mid's.
    try expectChain(&.{ "mid/m", "high/h" }, findings[3].chain);
    try eq(.upward, findings[3].reason);
    try std.testing.expectEqualStrings("high/h", findings[3].path.?);
}

test "files no chain from an entry reaches are unreached, orphans included" {
    var graph = try g.Graph.fromEdges(a, &.{ "src/main.zig", "src/used.zig", "src/deep.zig", "src/orphan.zig", "src/fixture.zig", "src/main_test.zig", "docs/x.md" }, &.{
        .{ .from = "src/main.zig", .to = "src/used.zig" },
        .{ .from = "src/used.zig", .to = "src/deep.zig" },
        .{ .from = "src/main_test.zig", .to = "src/fixture.zig", .kind = .@"test" },
        .{ .from = "src/main.zig", .to = "src/main_test.zig", .kind = .@"test" },
    });
    defer graph.deinit();
    var findings_owned = try graph.check(a, .{ .reachable = &.{
        .{ .name = "reached", .entries = &.{"src/main.zig"}, .files = "src/**" },
        .{ .name = "shipped", .entries = &.{"**/main.zig"}, .files = "src/**", .kind = .import },
    } });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(4, findings.len);
    try std.testing.expectEqualStrings("src/orphan.zig", findings[0].path.?);
    try eq(.unreached, findings[0].reason);
    try std.testing.expectEqualStrings("shipped", findings[1].rule);
    try std.testing.expectEqualStrings("src/fixture.zig", findings[1].path.?);
    try std.testing.expectEqualStrings("src/main_test.zig", findings[2].path.?);
    try std.testing.expectEqualStrings("src/orphan.zig", findings[3].path.?);
}

test "transitive findings agree with an independent nearest-target search" {
    const n = 10;
    const paths = &[_][]const u8{ "a0", "a1", "a2", "a3", "a4", "b0", "b1", "b2", "b3", "b4" };
    const far = std.math.maxInt(usize) / 4;
    var random: std.Random.DefaultPrng = .init(0x7265616368);
    for (0..128) |_| {
        var list: std.ArrayList(g.Edge) = .empty;
        defer list.deinit(a);
        var direct: [n][n]bool = @splat(@splat(false));
        for (0..n) |v| for (0..n) |w| if (random.random().uintLessThan(u8, 10) < 2) {
            direct[v][w] = true;
            try list.append(a, .{ .from = paths[v], .to = paths[w] });
        };
        // Distance to the nearest b file, chains stopping at the first one.
        var near: [n]usize = @splat(far);
        for (5..n) |v| near[v] = 0;
        for (0..n) |_| for (0..n) |v| if (v < 5) for (0..n) |w| if (direct[v][w]) {
            near[v] = @min(near[v], near[w] + 1);
        };
        var graph = try g.Graph.fromEdges(a, paths, list.items);
        defer graph.deinit();
        var findings_owned = try graph.check(a, .{ .forbidden = &.{.{ .name = "a to b", .from = "a*", .to = "b*", .transitive = true }} });
        defer findings_owned.deinit();
        const findings = findings_owned.items();
        var k: usize = 0;
        for (0..5) |v| {
            var best: usize = far;
            for (0..n) |w| if (direct[v][w]) {
                best = @min(best, near[w] + 1);
            };
            if (best >= far) continue;
            const chain = findings[k].chain;
            k += 1;
            try eq(best + 1, chain.len);
            try std.testing.expectEqualStrings(paths[v], chain[0]);
            try eq('b', chain[chain.len - 1][0]);
            for (chain[0 .. chain.len - 1], chain[1..]) |from, to| try std.testing.expect(direct[from[1] - '0' + @as(usize, if (from[0] == 'b') 5 else 0)][to[1] - '0' + @as(usize, if (to[0] == 'b') 5 else 0)]);
        }
        try eq(k, findings.len);
    }
}
test "path patterns: ** is a whole component, a/** is what lies under a, a slashless pattern a file of the root" {
    const m = g.rules.matches;
    try std.testing.expect(!try m("a/**", "a"));
    try std.testing.expect(try m("a/**", "a/b/c"));
    try std.testing.expect(try m("a/**/c", "a/c"));
    try std.testing.expect(!try m("a**/c", "ax/y/c"));
    try std.testing.expect(try m("a**/c", "ax/c"));
    try std.testing.expect(try m("a.zig", "a.zig"));
    try std.testing.expect(!try m("a.zig", "src/a.zig"));
    try std.testing.expect(!try m("*.zig", "src/x/a.zig"));
    try std.testing.expect(try m("**/a.zig", "a.zig"));
    try std.testing.expect(try m("**/a.zig", "src/x/a.zig"));
    try std.testing.expect(!try m("src/*.zig", "src/x/a.zig"));
}
test "a rule names a file of the root by its name alone, and one at any depth after **/" {
    var graph = try g.Graph.fromEdges(a, &.{ "app.zig", "main.zig", "src/main.zig" }, &.{
        .{ .from = "app.zig", .to = "main.zig" },
        .{ .from = "app.zig", .to = "src/main.zig" },
    });
    defer graph.deinit();
    var root = try graph.check(a, .{ .nothing_imports = &.{.{ .name = "entry", .to = "main.zig" }} });
    defer root.deinit();
    try eq(1, root.items().len);
    try std.testing.expectEqualStrings("main.zig", root.items()[0].edge.?.to);
    var any = try graph.check(a, .{ .nothing_imports = &.{.{ .name = "entry", .to = "**/main.zig" }} });
    defer any.deinit();
    try eq(2, any.items().len);
}
test "a rule pattern sweep refuses fails the check, whatever the graph holds" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "a.zig", .text = "const b = @import(\"b.zig\");" },
        .{ .path = "b.zig", .text = "" },
    } }).scan(a, .{});
    defer graph.deinit();
    try std.testing.expectError(error.InvalidPattern, graph.check(a, .{ .forbidden = &.{.{ .name = "bad", .from = "src/[a", .to = "**" }} }));
    try std.testing.expectError(error.InvalidPattern, graph.check(a, .{ .ordered = &.{.{ .name = "layers", .layers = &.{.{ .name = "x", .patterns = &.{"[z"} }} }} }));
    // A pattern no edge reaches still fails: the rule is wrong for every graph.
    try std.testing.expectError(error.InvalidPattern, graph.check(a, .{ .reachable = &.{.{ .name = "r", .entries = &.{"no/[such"} }} }));
}
test "a test path sweep refuses fails the scan" {
    try std.testing.expectError(error.InvalidPattern, (f.Fixture{ .items = &.{.{ .path = "a.zig", .text = "" }} }).scan(a, .{ .test_paths = &.{"src/[x"} }));
    try std.testing.expectError(error.InvalidPattern, (f.Fixture{ .items = &.{.{ .path = "a.zig", .text = "" }} }).scan(a, .{ .named_modules = &.{.{ .name = "m", .path = "a.zig", .from = "\\" }} }));
}
test "public path matching returns malformed pattern errors" {
    try std.testing.expectError(error.InvalidPattern, g.rules.matches("[", "x"));
    try std.testing.expectError(error.InvalidPattern, g.rules.matches("trailing\\", ""));
}

test "public compiled globs own keys and share the one-shot dialect" {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var globs: g.rules.Globs = .{ .arena = arena.allocator() };
    var key = [_]u8{ '*', '.', 'z', 'i', 'g' };
    const compiled = try globs.get(.path, &key);
    key[0] = 'x';
    try expect(compiled == try globs.get(.path, "*.zig"));
    const paths = try globs.list(.path, &.{ "src/**", "**/*.zig" });
    try expect(g.rules.anyOf(paths, "deep/a.zig"));
    try expect(!g.rules.anyOf(paths, "deep/a.c"));
    try expect(g.rules.literal("src/a.zig"));
    try expect(!g.rules.literal("src/[ab].zig"));
    try std.testing.expectError(error.InvalidPattern, globs.get(.path, "["));
    try std.testing.expectError(error.InvalidPattern, globs.get(.path, "["));
    try std.testing.expectError(error.InvalidPattern, globs.list(.path, &.{ "**", "[" }));
    try std.testing.expectError(error.InvalidPattern, globs.sequence(&.{}));
    try std.testing.expectError(error.InvalidPattern, globs.sequence(&.{"io . async"}));
}

test "a finding carries its rule's severity and reason, and counts by severity" {
    var graph = try g.Graph.fromEdges(a, &.{ "app/a", "db/b", "ui/c" }, &.{
        .{ .from = "app/a", .to = "db/b" },
        .{ .from = "ui/c", .to = "db/b" },
        .{ .from = "ui/c", .to = "app/a" },
    });
    defer graph.deinit();
    var findings = try graph.check(a, .{
        .forbidden = &.{
            .{ .name = "ui to db", .from = "ui/**", .to = "db/**", .because = "the ui asks the app", .severity = .warning },
            .{ .name = "ui to db by any way", .from = "ui/**", .to = "db/**", .transitive = true, .because = "as above", .severity = .note },
        },
        .required = &.{.{ .name = "readme", .paths = &.{"README.md"} }},
    });
    defer findings.deinit();
    const items = findings.items();
    try eq(3, items.len);
    try eq(.warning, items[0].severity);
    try std.testing.expectEqualStrings("the ui asks the app", items[0].because);
    try eq(.note, items[1].severity);
    try std.testing.expectEqualStrings("as above", items[1].because);
    try eq(.@"error", items[2].severity);
    try std.testing.expectEqualStrings("", items[2].because);
    try eq(1, findings.count(.@"error"));
    try eq(2, findings.count(.warning));
    try eq(3, findings.count(.note));
}

fn expectReasons(want: []const g.rules.Violation.Reason, findings: []const g.rules.Violation) !void {
    try eq(want.len, findings.len);
    for (want, findings) |reason, finding| try eq(reason, finding.reason);
}

test "an allowance that exempts nothing is a finding, at its rule's severity and its own reason" {
    var graph = try g.Graph.fromEdges(a, &.{ "app", "db", "ui" }, &.{ .{ .from = "app", .to = "db" }, .{ .from = "ui", .to = "app" } });
    defer graph.deinit();
    const allowed = [_]g.rules.Allow{
        .{ .rule = "no db", .from = "app" }, // Takes app -> db.
        .{ .rule = "no db", .from = "a*", .to = "db" }, // So does this one.
        .{ .rule = "no db", .from = "ui", .because = "until the port", .at = .{ .path = "rules.toml", .at = .{ .offset = 90, .line = 7, .column = 1 } } }, // ui does not import db.
        .{ .rule = "no db", .from = "app", .kind = .link },
        .{ .rule = "no such rule" },
        .{ .rule = "present" }, // A rule that takes no allowance.
    };
    var findings = try graph.check(a, .{
        .forbidden = &.{ .{ .name = "no db", .to = "db", .severity = .note }, .{ .name = "no db", .from = "db", .to = "app", .severity = .warning } },
        .required = &.{.{ .name = "present", .paths = &.{"app"}, .severity = .note }},
        .allowed = &allowed,
    });
    defer findings.deinit();
    try expectReasons(&.{ .stale, .stale, .stale, .stale }, findings.items());
    for (findings.items(), allowed[2..]) |finding, *allow| {
        try eq(allow, finding.allowance.?);
        try std.testing.expectEqualStrings(allow.rule, finding.rule);
        try std.testing.expectEqualStrings(allow.because, finding.because);
    }
    try eq(g.rules.Severity.warning, findings.items()[0].severity);
    try eq(g.rules.Severity.@"error", findings.items()[2].severity);
    try eq(g.rules.Severity.@"error", findings.items()[3].severity);
    try std.testing.expectEqualStrings("rules.toml", findings.items()[0].location().path);
    try eq(7, findings.items()[0].location().at.?.line);
    try std.testing.expectEqualStrings("", findings.items()[1].location().path);
}

test "an allowance of a direct rule is used by the edges the rule would restrict, and by no other" {
    var graph = try g.Graph.fromEdges(a, &.{ "high", "low", "side" }, &.{ .{ .from = "low", .to = "high" }, .{ .from = "high", .to = "low" } });
    defer graph.deinit();
    var findings = try graph.check(a, .{
        .ordered = &.{.{ .name = "layers", .layers = &.{ .{ .name = "low", .patterns = &.{"low"} }, .{ .name = "high", .patterns = &.{"high"} } } }},
        .nothing_imports = &.{.{ .name = "entry", .to = "high" }},
        .allowed = &.{
            .{ .rule = "layers", .from = "low", .to = "high" },
            .{ .rule = "layers", .from = "high", .to = "low" }, // Down, which the layers permit.
            .{ .rule = "entry", .to = "high" },
            .{ .rule = "entry", .to = "low" },
        },
    });
    defer findings.deinit();
    try expectReasons(&.{ .stale, .stale }, findings.items());
    try std.testing.expectEqualStrings("high", findings.items()[0].allowance.?.from);
    try std.testing.expectEqualStrings("low", findings.items()[1].allowance.?.to);
}

test "an allowance of a transitive rule is used by an edge on a chain the rule would follow" {
    // ui -> mid -> db, db -> deep, mid -> aside, aside -> nothing.
    var graph = try g.Graph.fromEdges(a, &.{ "aside", "db", "deep", "mid", "ui" }, &.{
        .{ .from = "ui", .to = "mid" },
        .{ .from = "mid", .to = "db" },
        .{ .from = "db", .to = "deep" },
        .{ .from = "mid", .to = "aside" },
    });
    defer graph.deinit();
    const chain: g.rules.EdgeRule = .{ .name = "far", .from = "ui", .to = "d*", .transitive = true };
    // Both edges of the chain are allowed: each could stand alone, so both are used.
    var both = try graph.check(a, .{ .forbidden = &.{chain}, .allowed = &.{ .{ .rule = "far", .from = "ui", .to = "mid" }, .{ .rule = "far", .from = "mid", .to = "db" } } });
    defer both.deinit();
    try eq(0, both.items().len);
    // Past the first target and beside the chain there is nothing to exempt.
    var beside = try graph.check(a, .{ .forbidden = &.{chain}, .allowed = &.{ .{ .rule = "far", .from = "db", .to = "deep" }, .{ .rule = "far", .from = "mid", .to = "aside" } } });
    defer beside.deinit();
    try expectReasons(&.{ .forbidden, .stale, .stale }, beside.items());

    // The same through unlayered files: mid is in no layer.
    const layered: g.rules.OrderedLayers = .{ .name = "layers", .transitive = true, .layers = &.{ .{ .name = "low", .patterns = &.{"ui"} }, .{ .name = "high", .patterns = &.{"db"} } } };
    var layers = try graph.check(a, .{ .ordered = &.{layered}, .allowed = &.{ .{ .rule = "layers", .from = "mid", .to = "db" }, .{ .rule = "layers", .from = "mid", .to = "aside" } } });
    defer layers.deinit();
    try expectReasons(&.{.stale}, layers.items());
    try std.testing.expectEqualStrings("aside", layers.items()[0].allowance.?.to);
}

test "covers asks a layer of every file it matches, direct and transitive" {
    var graph = try g.Graph.fromEdges(a, &.{ "docs/a.md", "src/core/a.zig", "src/new/b.zig", "src/main.zig" }, &.{.{ .from = "src/core/a.zig", .to = "src/new/b.zig" }});
    defer graph.deinit();
    for ([_]bool{ false, true }) |transitive| {
        var findings = try graph.check(a, .{ .ordered = &.{.{ .name = "layers", .transitive = transitive, .covers = "src/**", .severity = .warning, .layers = &.{
            .{ .name = "core", .patterns = &.{"src/core/**"} },
            .{ .name = "app", .patterns = &.{"src/*.zig"} },
        } }} });
        defer findings.deinit();
        try expectReasons(&.{.unlayered}, findings.items());
        try std.testing.expectEqualStrings("src/new/b.zig", findings.items()[0].location().path);
        try eq(g.rules.Severity.warning, findings.items()[0].severity);
    }
    try std.testing.expectError(error.InvalidPattern, graph.check(a, .{ .ordered = &.{.{ .name = "layers", .layers = &.{}, .covers = "src/[" }} }));
}

test "refused names the rule and the pattern a check would refuse" {
    const bad: []const u8 = "src/[";
    const R = g.rules.Rules;
    const cases = [_]R{
        .{ .ordered = &.{.{ .name = "r", .layers = &.{.{ .name = "l", .patterns = &.{ "src/**", bad } }} }} },
        .{ .ordered = &.{.{ .name = "r", .layers = &.{}, .covers = bad }} },
        .{ .forbidden = &.{ .{ .name = "first" }, .{ .name = "r", .to = bad } } },
        .{ .nothing_imports = &.{.{ .name = "r", .to = bad }} },
        .{ .allowed = &.{.{ .rule = "r", .from = bad }} },
        .{ .independent = &.{.{ .name = "r", .groups = &.{bad} }} },
        .{ .references = &.{.{ .name = "r", .except_targets = &.{bad} }} },
        .{ .tokens = &.{.{ .name = "r", .tokens = &.{"a"}, .owners = &.{bad} }} },
        .{ .reachable = &.{.{ .name = "r", .entries = &.{bad} }} },
        .{ .cycles = &.{.{ .name = "r", .files = bad }} },
        .{ .must_import = &.{.{ .name = "r", .targets = &.{bad} }} },
        .{ .limits = &.{.{ .name = "r", .others = bad }} },
        .{ .dependencies = &.{.{ .name = "r", .from = bad }} },
    };
    for (cases, 0..) |rules, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        const refusal = (try g.rules.refused(a, rules)).?;
        try std.testing.expectEqualStrings("r", refusal.rule);
        try eq(bad.ptr, refusal.pattern.ptr);
        try eq(error.InvalidPattern, refusal.cause);
    }
    try eq(null, try g.rules.refused(a, .{ .forbidden = &.{.{ .name = "fine", .from = "src/**" }} }));
    try std.testing.expectEqualStrings("", (try g.rules.refused(a, .{ .tokens = &.{.{ .name = "r", .kind = .sequence, .tokens = &.{} }} })).?.pattern);
}
