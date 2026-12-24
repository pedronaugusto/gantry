const std = @import("std");
const g = @import("../gantry.zig");
const f = @import("support.zig");
const a = std.testing.allocator;

test "test imports remain edges with kind and rules can exempt them" {
    const fixture: f.Fixture = .{ .items = &.{
        .{ .path = "go.mod", .text = "module example.org/app" },
        .{ .path = "main.go", .text = "package app\nimport \"example.org/app/lib\"" },
        .{ .path = "main_test.go", .text = "package app_test\nimport \"example.org/app/lib\"" },
        .{ .path = "lib/a.go", .text = "package lib" },
        .{ .path = "lib/a_test.go", .text = "package lib_test" },
        .{ .path = "tests/test_app.py", .text = "import util" },
        .{ .path = "util.py" },
        .{ .path = "app.spec.ts", .text = "import './util';" },
        .{ .path = "util.ts" },
        .{ .path = "testimony.ts", .text = "import './util';" },
    } };
    var graph = try fixture.scan(a, .{});
    defer graph.deinit();
    try f.edge(&graph, "main_test.go", "lib/a.go", .@"test", 1);
    try f.edge(&graph, "main.go", "lib/a_test.go", .@"test", 1);
    try f.edge(&graph, "tests/test_app.py", "util.py", .@"test", 1);
    try f.edge(&graph, "app.spec.ts", "util.ts", .@"test", 1);
    try f.edge(&graph, "testimony.ts", "util.ts", .import, 1);
    var findings_owned = try graph.check(a, .{
        .forbidden = &.{.{ .name = "imports" }},
        .allowed = &.{.{ .rule = "imports", .kind = .@"test" }},
    });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try std.testing.expectEqual(2, findings.len);
    var production = try fixture.scan(a, .{ .kinds = &.{.import} });
    defer production.deinit();
    try std.testing.expectEqual(2, production.edges().len);
}

test "Rust cfg test items inline modules and file modules propagate test kind" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "src/lib.rs", .text = "mod util; #[cfg(test)] mod fixture; mod tests; mod production { use crate::util; } #[cfg(test)] fn check() { use crate::fixture; }" },
        .{ .path = "src/util.rs", .text = "#[cfg(test)] mod tests { use super::Thing; use crate::fixture; } use crate::fixture;" },
        .{ .path = "src/fixture.rs", .text = "mod child; use crate::util;" },
        .{ .path = "src/fixture/child.rs", .text = "use crate::util;" },
        .{ .path = "src/tests.rs", .text = "use crate::util;" },
    } }).scan(a, .{});
    defer graph.deinit();
    try f.edge(&graph, "src/lib.rs", "src/util.rs", .import, 2);
    try f.edge(&graph, "src/lib.rs", "src/fixture.rs", .@"test", 2);
    try f.edge(&graph, "src/lib.rs", "src/tests.rs", .@"test", 1);
    try f.edge(&graph, "src/fixture.rs", "src/fixture/child.rs", .@"test", 1);
    try f.edge(&graph, "src/fixture/child.rs", "src/util.rs", .@"test", 1);
    // The `use` outside cfg(test) is a production import of test code.
    try f.edge(&graph, "src/util.rs", "src/fixture.rs", .@"test", 1);
    try f.edge(&graph, "src/util.rs", "src/fixture.rs", .import, 1);
}

test "Rust cfg test marks what follows it to its end and no further" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "src/lib.rs", .text =
        \\mod fixture;
        \\#[cfg(test)] pub(crate) fn key<A, B>(a: A) -> [u8; { 32 }] where A: X, B: Y { use crate::fixture::KEY; KEY }
        \\use crate::fixture::Used;
        },
        .{ .path = "src/fixture.rs" },
    } }).scan(a, .{ .kinds = &.{ .import, .@"test" } });
    defer graph.deinit();
    try f.edge(&graph, "src/lib.rs", "src/fixture.rs", .@"test", 1);
    try f.edge(&graph, "src/lib.rs", "src/fixture.rs", .import, 2);

    for ([_]struct { []const u8, g.Kind }{
        .{ "struct S { #[cfg(test)] probe: u8, client: x::Client }", .import },
        .{ "struct S { #[cfg(test)] pub(crate) probe: Map<u8, x::Probe>, }", .@"test" },
        .{ "struct S { #[cfg(test)] probe: fn(u8, u8) -> Map<u8, u8>, client: x::Client }", .import },
        .{ "enum E { #[cfg(test)] A(u8, x::A), B }", .@"test" },
        .{ "enum E { #[cfg(test)] A = 1 << 3, B(x::B) }", .import },
        .{ "fn f(#[cfg(test)] a: u8) -> x::R {}", .import },
        .{ "fn f() { match v { #[cfg(test)] 1 => a < b, _ => x::f() } }", .import },
        .{ "#[cfg(test)] static A: Map<u8, x::A> = f(1, 2);", .@"test" },
        .{ "#[cfg(test)] #[case([1], [2; 3])] fn f() { x::f() }", .@"test" },
    }) |case| {
        var found = try f.imports(a, .rust, case[0]);
        defer found.deinit();
        try std.testing.expectEqual(1, found.items().len);
        try std.testing.expectEqual(case[1], found.items()[0].kind);
    }
}

test "Rust inner cfg test marks the file including incoming edges" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "src/lib.rs", .text = "mod helper;" },
        .{ .path = "src/helper.rs", .text = "#![cfg(test)]\nuse crate::util;" },
        .{ .path = "src/util.rs" },
    } }).scan(a, .{});
    defer graph.deinit();
    try f.edge(&graph, "src/lib.rs", "src/helper.rs", .@"test", 1);
    try f.edge(&graph, "src/helper.rs", "src/util.rs", .@"test", 1);
}

test "Rust test propagation reads each source once and releases reader scratch" {
    const Reader = struct {
        const Self = @This();
        calls: usize = 0,
        fn read(self: *Self, scratch: std.mem.Allocator, _: std.Io, name: []const u8) !?[]const u8 {
            self.calls += 1;
            const value = try scratch.dupe(u8, if (std.mem.eql(u8, name, "src/lib.rs")) "#[cfg(test)] mod helper;" else if (std.mem.eql(u8, name, "src/helper.rs")) "mod child; use crate::util;" else if (std.mem.eql(u8, name, "src/helper/child.rs")) "use crate::util;" else "");
            return value;
        }
    };
    var reader: Reader = .{};
    var graph = try g.scan(a, std.testing.io, &.{ "src/lib.rs", "src/helper.rs", "src/helper/child.rs", "src/util.rs" }, &reader, Reader.read, .{});
    defer graph.deinit();
    try f.edge(&graph, "src/helper.rs", "src/util.rs", .@"test", 1);
    try f.edge(&graph, "src/helper/child.rs", "src/util.rs", .@"test", 1);
    try std.testing.expectEqual(4, reader.calls);
}
test "kindsOf says which references a scan reads from a path by its name" {
    const K = g.Kind;
    const zig = g.kindsOf("src/main.zig");
    try std.testing.expect(zig.contains(K.import) and zig.contains(K.@"test") and !zig.contains(K.link) and !zig.contains(K.asset));
    const md = g.kindsOf("notes/a.md");
    try std.testing.expect(md.contains(K.link) and md.contains(K.asset) and !md.contains(K.import));
    const json = g.kindsOf("data/x.json");
    try std.testing.expect(json.contains(K.asset) and !json.contains(K.link) and !json.contains(K.import));
    const nim = g.kindsOf("src/app.nim");
    try std.testing.expect(nim.contains(K.import) and nim.contains(K.@"test") and !nim.contains(K.asset));
    try std.testing.expectEqual(@as(usize, 0), g.kindsOf("config.nims").count());
    try std.testing.expectEqual(@as(usize, 0), g.kindsOf("image.png").count());
}

test "TypeScript type-only imports and dynamic imports are edges of their own kinds" {
    const fixture: f.Fixture = .{ .items = &.{
        .{ .path = "app.ts", .text =
        \\import type { Model } from './model';
        \\import { type A, type B } from './types';
        \\import { type C, value } from './mixed';
        \\import type from './named';
        \\import type, { other } from './named2';
        \\export type * from './reexport';
        \\export { type D } from './reexport2';
        \\import type Old = require('./legacy');
        \\const lazy = import('./lazy');
        \\type Shape = typeof import('./shape');
        \\let t: import('./types2').T;
        \\import('./later').then((m) => m);
        \\import './side';
        },
        .{ .path = "model.ts" },
        .{ .path = "types.ts" },
        .{ .path = "mixed.ts" },
        .{ .path = "named.ts" },
        .{ .path = "named2.ts" },
        .{ .path = "reexport.ts" },
        .{ .path = "reexport2.ts" },
        .{ .path = "legacy.ts" },
        .{ .path = "lazy.ts" },
        .{ .path = "shape.ts" },
        .{ .path = "types2.ts" },
        .{ .path = "later.ts" },
        .{ .path = "side.ts" },
    } };
    var graph = try fixture.scan(a, .{});
    defer graph.deinit();
    for ([_][]const u8{ "model.ts", "types.ts", "reexport.ts", "reexport2.ts", "legacy.ts", "shape.ts", "types2.ts" }) |to| try f.edge(&graph, "app.ts", to, .type_only, 1);
    for ([_][]const u8{ "lazy.ts", "later.ts" }) |to| try f.edge(&graph, "app.ts", to, .dynamic, 1);
    for ([_][]const u8{ "mixed.ts", "named.ts", "named2.ts", "side.ts" }) |to| try f.edge(&graph, "app.ts", to, .import, 1);
    try std.testing.expectEqual(13, graph.edges().len);
    var kinds: std.EnumSet(g.Kind) = .empty;
    for (graph.references()) |ref| kinds.insert(ref.kind);
    try std.testing.expect(kinds.contains(.type_only) and kinds.contains(.dynamic) and kinds.contains(.import));

    // Static edges alone; references keep every kind.
    var static = try fixture.scan(a, .{ .kinds = &.{.import} });
    defer static.deinit();
    try std.testing.expectEqual(4, static.edges().len);
    try std.testing.expectEqual(graph.references().len, static.references().len);

    // The usual exception to a layer rule: type-only edges.
    var findings_owned = try graph.check(a, .{
        .forbidden = &.{.{ .name = "values only", .to = "types*.ts" }},
        .allowed = &.{.{ .rule = "values only", .kind = .type_only }},
    });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try std.testing.expectEqual(0, findings.len);
    try std.testing.expect(g.kindsOf("app.ts").contains(.dynamic));
    try std.testing.expect(!g.kindsOf("main.zig").contains(.type_only));
}

test "a test file's type-only import is a test edge" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "app.spec.ts", .text = "import type { A } from './a'; const b = import('./b');" },
        .{ .path = "a.ts" },
        .{ .path = "b.ts" },
    } }).scan(a, .{});
    defer graph.deinit();
    try f.edge(&graph, "app.spec.ts", "a.ts", .@"test", 1);
    try f.edge(&graph, "app.spec.ts", "b.ts", .@"test", 1);
}

test "test_paths make every import of a matching file test" {
    const fixture: f.Fixture = .{ .items = &.{
        .{ .path = "src/app.zig", .text = "pub const util = @import(\"util.zig\");" },
        .{ .path = "src/util.zig" },
        .{ .path = "src/testing/support.zig", .text = "pub const app = @import(\"../app.zig\");" },
        .{ .path = "src/testing/deep/corpus.zig", .text = "pub const util = @import(\"../../util.zig\");" },
    } };
    var graph = try fixture.scan(a, .{ .test_paths = &.{"src/testing/**"} });
    defer graph.deinit();
    try f.edge(&graph, "src/app.zig", "src/util.zig", .import, 1);
    try f.edge(&graph, "src/testing/support.zig", "src/app.zig", .@"test", 1);
    try f.edge(&graph, "src/testing/deep/corpus.zig", "src/util.zig", .@"test", 1);
    var plain = try fixture.scan(a, .{});
    defer plain.deinit();
    try f.edge(&plain, "src/testing/support.zig", "src/app.zig", .import, 1);
}

test "a test path without a slash names a file of the root, and one after **/ a file at any depth" {
    const fixture: f.Fixture = .{ .items = &.{
        .{ .path = "support.zig", .text = "pub const util = @import(\"src/util.zig\");" },
        .{ .path = "src/support.zig", .text = "pub const util = @import(\"util.zig\");" },
        .{ .path = "src/util.zig" },
    } };
    var root = try fixture.scan(a, .{ .test_paths = &.{"support.zig"} });
    defer root.deinit();
    try f.edge(&root, "support.zig", "src/util.zig", .@"test", 1);
    try f.edge(&root, "src/support.zig", "src/util.zig", .import, 1);
    var any = try fixture.scan(a, .{ .test_paths = &.{"**/support.zig"} });
    defer any.deinit();
    try f.edge(&any, "support.zig", "src/util.zig", .@"test", 1);
    try f.edge(&any, "src/support.zig", "src/util.zig", .@"test", 1);
}

test "a production import of a test file is a production edge where an import names one file" {
    const fixture: f.Fixture = .{ .items = &.{
        .{ .path = "src/app.zig", .text = "pub const support = @import(\"testing/support.zig\");" },
        .{ .path = "src/testing/support.zig" },
        .{ .path = "app.py", .text = "import test_util" },
        .{ .path = "test_util.py" },
        .{ .path = "app.ts", .text = "import './util.test';" },
        .{ .path = "util.test.ts" },
    } };
    var graph = try fixture.scan(a, .{ .test_paths = &.{"src/testing/**"} });
    defer graph.deinit();
    try f.edge(&graph, "src/app.zig", "src/testing/support.zig", .import, 1);
    try f.edge(&graph, "app.py", "test_util.py", .import, 1);
    try f.edge(&graph, "app.ts", "util.test.ts", .import, 1);
    // So a rule can name production code reaching tests.
    var findings = try graph.check(a, .{ .forbidden = &.{.{ .name = "production reaches tests", .to = "src/testing/**", .kind = .import }} });
    defer findings.deinit();
    try std.testing.expectEqual(1, findings.items().len);
}

test "Zig test context gives test edges in a scan" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "src/app.zig", .text = "const corpus = @import(\"testing/corpus.zig\");\npub fn run() void {}\ntest { _ = corpus; _ = @import(\"util.zig\"); }" },
        .{ .path = "src/testing/corpus.zig" },
        .{ .path = "src/util.zig" },
    } }).scan(a, .{});
    defer graph.deinit();
    try f.edge(&graph, "src/app.zig", "src/testing/corpus.zig", .@"test", 1);
    try f.edge(&graph, "src/app.zig", "src/util.zig", .@"test", 1);
    try std.testing.expectEqual(2, graph.edges().len);
}
