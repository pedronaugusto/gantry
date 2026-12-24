const g = @import("../gantry.zig");
const config = @import("../lang/go/config.zig");
const std = @import("std");
const f = @import("support.zig");
const a = std.testing.allocator;

test "Go local replacements are scoped and workspace overrides win" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "go.work", .text = "use (\n ./app\n ./shared\n)\nreplace example.org/dep => ./override\n" },
        .{ .path = "app/go.mod", .text = "module example.org/app\nrequire example.org/dep v1.0.0\nreplace (\n example.org/dep v1.0.0 => ../dep\n example.org/out => ../../outside\n)" },
        .{ .path = "app/a.go", .text = "import (\"example.org/shared/pkg\"; \"example.org/dep/pkg\"; \"example.org/out/pkg\")" },
        .{ .path = "shared/go.mod", .text = "module example.org/shared" },
        .{ .path = "shared/pkg/a.go" },
        .{ .path = "dep/go.mod", .text = "module fork.org/dep" },
        .{ .path = "dep/pkg/a.go" },
        .{ .path = "override/go.mod", .text = "module fork.org/override" },
        .{ .path = "override/pkg/a.go" },
        .{ .path = "other/go.mod", .text = "module example.org/other" },
        .{ .path = "other/a.go", .text = "import \"example.org/shared/pkg\"" },
    } }).scan(a, .{ .manifests = false });
    defer graph.deinit();
    try f.edge(&graph, "app/a.go", "shared/pkg/a.go", .import, 1);
    try f.edge(&graph, "app/a.go", "override/pkg/a.go", .import, 1);
    try std.testing.expectEqual(2, graph.edges().len);
}

test "a go.mod block opens and closes at its bracket, spaced or not" {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const block = try g.manifests.parse(arena.allocator(), "go.mod", "module m\nrequire(\n\tgithub.com/x/y v1.0.0\n)\nreplace(\n\tgithub.com/x/y => ../y\n)\n");
    try std.testing.expectEqual(1, block.len);
    try std.testing.expectEqualStrings("github.com/x/y", block[0].name);
    const empty = try g.manifests.parse(arena.allocator(), "go.mod", "module m\nrequire ()\nexclude()\nrequire github.com/x/y v1.0.0\n");
    try std.testing.expectEqual(1, empty.len);
    const work = try config.parse(arena.allocator(), "", "use(\n ./app\n)\nuse ./lib\n");
    try std.testing.expectEqual(2, work.uses.len);
}

test "Go replacement routes module aliases and versions inside the repository" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "go.mod", .text = "module example.org/main\nrequire example.org/lib v1.2.0\nreplace example.org/lib v1.1.0 => ./wrong\nreplace example.org/lib v1.2.0 => \"./local lib\" // local\n" },
        .{ .path = "a.go", .text = "import \"example.org/lib/pkg\"" },
        .{ .path = "local lib/go.mod", .text = "module fork.org/lib" },
        .{ .path = "local lib/pkg/a.go" },
        .{ .path = "wrong/pkg/a.go" },
    } }).scan(a, .{});
    defer graph.deinit();
    try f.edge(&graph, "a.go", "local lib/pkg/a.go", .import, 1);
    try std.testing.expectEqual(1, graph.edges().len);
}

test "Go exact replacement precedes wildcard and workspace members cannot be replaced" {
    const replacements = &[_]config.Replacement{
        .{ .name = "lib", .version = "v1.0.0", .root = "exact" },
        .{ .name = "lib", .version = "", .root = "wildcard" },
    };
    try std.testing.expectEqualStrings("exact", config.replacement(replacements, "lib", "v1.0.0").?.root.?);
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "go.work", .text = "use (\n ./app\n ./shared\n)\nreplace example.org/shared => ./override" },
        .{ .path = "app/go.mod", .text = "module example.org/app\nrequire example.org/shared v1.0.0" },
        .{ .path = "app/a.go", .text = "import \"example.org/shared/pkg\"" },
        .{ .path = "shared/go.mod", .text = "module example.org/shared" },
        .{ .path = "shared/pkg/a.go" },
        .{ .path = "override/go.mod", .text = "module example.org/override" },
        .{ .path = "override/pkg/a.go" },
    } }).scan(a, .{});
    defer graph.deinit();
    try f.edge(&graph, "app/a.go", "shared/pkg/a.go", .import, 1);
}

test "Go follows the replacement of a module whose path lies inside the importing module's" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "go.mod", .text = "module example.org/otel\nrequire example.org/otel/trace v1.0.0\nreplace example.org/otel/trace => ./trace\nreplace example.org/otel/metric => ./elsewhere\n" },
        .{ .path = "a.go", .text = "package otel\nimport (\n\"example.org/otel/trace/pkg\"\n\"example.org/otel/trace\"\n\"example.org/otel/internal\"\n\"example.org/otel/metric\"\n)\n" },
        .{ .path = "internal/a.go", .text = "package internal\n" },
        .{ .path = "metric/a.go", .text = "package metric\n" },
        .{ .path = "trace/go.mod", .text = "module example.org/otel/trace\n" },
        .{ .path = "trace/a.go", .text = "package trace\n" },
        .{ .path = "trace/pkg/a.go", .text = "package pkg\n" },
    } }).scan(a, .{});
    defer graph.deinit();
    try f.edge(&graph, "a.go", "trace/pkg/a.go", .import, 1);
    try f.edge(&graph, "a.go", "trace/a.go", .import, 1);
    try f.edge(&graph, "a.go", "internal/a.go", .import, 1);
    // The outer module's own package, where the inner one has none here.
    try f.edge(&graph, "a.go", "metric/a.go", .import, 1);
    try std.testing.expectEqual(4, graph.edges().len);
}

test "conflicting workspace replacements leave the import unresolved and record it" {
    const text = "package main\nimport \"example.org/dep/pkg\"\n";
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "go.work", .text = "use (\n ./app\n ./tool\n)\n" },
        .{ .path = "app/go.mod", .text = "module example.org/app\nrequire example.org/dep v1.0.0\nreplace example.org/dep => ../one\n" },
        .{ .path = "app/a.go", .text = text },
        .{ .path = "tool/go.mod", .text = "module example.org/tool\nreplace example.org/dep => ../two\n" },
        .{ .path = "one/go.mod", .text = "module example.org/dep" },
        .{ .path = "one/pkg/a.go" },
        .{ .path = "two/go.mod", .text = "module example.org/dep" },
        .{ .path = "two/pkg/a.go" },
    } }).scan(a, .{ .manifests = false });
    defer graph.deinit();
    try std.testing.expectEqual(0, graph.edges().len);
    try f.invalid(&graph, "app/a.go", error.ConflictingReplacement);
    try std.testing.expectEqual(@as(?g.ByteOffset, .fromRaw(std.mem.find(u8, text, "import").?)), graph.invalid()[0].offset);
    try std.testing.expectEqual(1, graph.references().len);
    try std.testing.expect(!graph.references()[0].resolved);
}

test "a Go import that is no path inside its module is an unresolved reference" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "app/go.mod", .text = "module example.org/app\nrequire example.org/dep v1.0.0\nreplace example.org/dep => ../dep\n" },
        .{ .path = "app/a.go", .text =
        \\package app
        \\import (
        \\ "example.org/app//pkg"
        \\ "example.org/app/../../x"
        \\ "example.org/app/../dep/pkg"
        \\ `example.org/app/a\b`
        \\ "example.org/dep//pkg"
        \\ "example.org/dep/../../x"
        \\ "example.org/app/pkg"
        \\)
        },
        .{ .path = "app/pkg/a.go", .text = "package pkg" },
        .{ .path = "dep/pkg/a.go", .text = "package pkg" },
    } }).scan(a, .{});
    defer graph.deinit();
    try std.testing.expectEqual(7, graph.references().len);
    for (graph.references()) |ref| try std.testing.expectEqual(std.mem.eql(u8, ref.name, "example.org/app/pkg"), ref.resolved);
    try std.testing.expectEqual(1, graph.edges().len);
    try f.edge(&graph, "app/a.go", "app/pkg/a.go", .import, 1);
    try std.testing.expectEqual(0, graph.invalid().len);
}
