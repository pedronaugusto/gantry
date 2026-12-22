//! A listed frontend reads its language in every pass of a scan.
const std = @import("std");
const g = @import("../gantry.zig");
const f = @import("support.zig");
const python = @import("../lang/python.zig");
const a = std.testing.allocator;

/// A frontend that reads one import, `name`, and one unit, `given`, from a file that says `own`,
/// and nothing from any other; `fails` says it cannot read the first at all.
fn stub(comptime language: g.Language, comptime name: []const u8, comptime form: @FieldType(g.Spec, "form"), comptime fails: bool) g.Frontend {
    return .{ .language = language, .recover = struct {
        fn recover(arena: std.mem.Allocator, source: []const u8, seen: ?*g.frontend.Observer) g.frontend.RecoverError!g.frontend.Recovery {
            const package = if (std.mem.startsWith(u8, source, "package q")) "q" else "";
            if (std.mem.find(u8, source, "own") == null) return .{ .package = package };
            if (fails) return error.InvalidLiteral;
            if (seen) |observer| try observer.token(observer, &.{.{ .kind = .word, .text = "given", .offset = 0, .end = 0 }});
            return .{ .specs = try arena.dupe(g.Spec, &.{.{ .name = name, .offset = 0, .form = form }}), .package = package };
        }
    }.recover };
}

const any: []const g.rules.TokenRule = &.{.{ .name = "any", .tokens = &.{"*"} }};

/// `files` scanned with `stub`: the first file's one edge is to `to`, its one token the frontend's.
fn expectListed(comptime language: g.Language, comptime name: []const u8, comptime form: @FieldType(g.Spec, "form"), files: []const f.Item, to: []const u8) !void {
    const fixture: f.Fixture = .{ .items = files };
    var graph = try fixture.scan(a, .{ .tokens = any, .frontends = &.{stub(language, name, form, false)} });
    defer graph.deinit();
    try std.testing.expectEqual(1, graph.edges().len);
    try f.edge(&graph, files[0].path, to, .import, 1);
    try std.testing.expectEqual(1, graph.tokens().len);
    try std.testing.expectEqualStrings("given", graph.tokens()[0].text);

    var tokens = try fixture.scan(a, .{ .tokens = any, .kinds = &.{.link}, .frontends = &.{stub(language, name, form, false)} });
    defer tokens.deinit();
    try std.testing.expectEqual(0, tokens.edges().len);
    try std.testing.expectEqual(1, tokens.tokens().len);
    try std.testing.expectEqualStrings("given", tokens.tokens()[0].text);

    var failed = try fixture.scan(a, .{ .tokens = any, .frontends = &.{stub(language, name, form, true)} });
    defer failed.deinit();
    try f.invalid(&failed, files[0].path, error.InvalidLiteral);
    try std.testing.expectEqual(0, failed.edges().len);
    try std.testing.expectEqual(0, failed.tokens().len);
}

test "a listed Zig frontend reads in gantry's place in a scan" {
    try expectListed(.zig, "fixed.zig", .literal, &.{ .{ .path = "a.zig", .text = "const x = @import(\"own.zig\");" }, .{ .path = "fixed.zig" }, .{ .path = "own.zig" } }, "fixed.zig");
}

test "a listed C frontend reads in gantry's place in a scan" {
    try expectListed(.c, "fixed.h", .literal, &.{ .{ .path = "a.c", .text = "#include \"own.h\"\n" }, .{ .path = "fixed.h" }, .{ .path = "own.h" } }, "fixed.h");
}

test "a listed JavaScript frontend reads in gantry's place in a scan" {
    try expectListed(.javascript, "./fixed.js", .literal, &.{ .{ .path = "a.js", .text = "import x from \"./own.js\";" }, .{ .path = "fixed.js" }, .{ .path = "own.js" } }, "fixed.js");
}

test "a listed Python frontend reads in gantry's place in a scan" {
    try expectListed(.python, "fixed", .python, &.{ .{ .path = "a.py", .text = "import own\n" }, .{ .path = "fixed.py" }, .{ .path = "own.py" } }, "fixed.py");
}

test "a listed Go frontend reads in gantry's place in a scan" {
    try expectListed(.go, "m/fixed", .literal, &.{ .{ .path = "a.go", .text = "package a\nimport \"m/own\"\n" }, .{ .path = "fixed/fixed.go", .text = "package fixed" }, .{ .path = "go.mod", .text = "module m" }, .{ .path = "own/other.go", .text = "package other" } }, "fixed/fixed.go");
}

test "a listed Rust frontend reads in gantry's place in a scan" {
    try expectListed(.rust, "fixed", .rust_mod, &.{ .{ .path = "src/lib.rs", .text = "mod own;" }, .{ .path = "src/fixed.rs" }, .{ .path = "src/own.rs" } }, "src/fixed.rs");
}

test "a listed Nim frontend reads in gantry's place in a scan" {
    try expectListed(.nim, "fixed", .literal, &.{ .{ .path = "a.nim", .text = "import own\n" }, .{ .path = "fixed.nim" }, .{ .path = "own.nim" } }, "fixed.nim");
}

test "a listed Java frontend reads in gantry's place in a scan, a file's package too" {
    try expectListed(.java, "q.Fixed", .literal, &.{ .{ .path = "p/A.java", .text = "package p;\nimport p.own.Other;\n" }, .{ .path = "p/own/Other.java", .text = "package r;" }, .{ .path = "q/Fixed.java", .text = "package q;" } }, "q/Fixed.java");
}

test "what a frontend cannot say is gantry's: a Go constraint, a Rust test file and a Python export list" {
    const go: f.Fixture = .{ .items = &.{ .{ .path = "a.go", .text = "//go:build custom\n\npackage own\n" }, .{ .path = "fixed/fixed.go", .text = "package fixed" }, .{ .path = "go.mod", .text = "module m" } } };
    var constrained = try go.scan(a, .{ .tokens = any, .go_target = .{ .os = "linux", .arch = "amd64" }, .frontends = &.{stub(.go, "m/fixed", .literal, false)} });
    defer constrained.deinit();
    try std.testing.expectEqual(0, constrained.edges().len);
    try std.testing.expectEqualStrings("own", constrained.goFiles()[0].package);
    try std.testing.expect(!constrained.goFiles()[0].selected);
    // A token rule reads a file the target leaves out, by the frontend as by gantry.
    try std.testing.expectEqual(1, constrained.tokens().len);

    const rust: f.Fixture = .{ .items = &.{ .{ .path = "src/lib.rs", .text = "#![cfg(test)]\nmod own;" }, .{ .path = "src/fixed.rs" } } };
    var tested = try rust.scan(a, .{ .frontends = &.{stub(.rust, "fixed", .rust_mod, false)} });
    defer tested.deinit();
    try f.edge(&tested, "src/lib.rs", "src/fixed.rs", .@"test", 1);

    const exported: f.Fixture = .{ .items = &.{
        .{ .path = "pkg/__init__.py", .text = "from .api import *\n" },
        .{ .path = "pkg/api.py", .text = "from .impl import Public as Exposed\nfrom .hidden import Private\n__all__ = ['Exposed']" },
        .{ .path = "pkg/hidden.py" },
        .{ .path = "pkg/impl.py" },
    } };
    const Same = struct {
        fn recover(arena: std.mem.Allocator, source: []const u8, _: ?*g.frontend.Observer) g.frontend.RecoverError!g.frontend.Recovery {
            return python.recover(arena, source);
        }
    };
    var own = try exported.scan(a, .{ .python_initializers = .explicit });
    defer own.deinit();
    var listed = try exported.scan(a, .{ .python_initializers = .explicit, .frontends = &.{.{ .language = .python, .recover = Same.recover }} });
    defer listed.deinit();
    try f.edge(&listed, "pkg/__init__.py", "pkg/impl.py", .import, 1);
    try std.testing.expectEqualDeep(own.edges(), listed.edges());
}
