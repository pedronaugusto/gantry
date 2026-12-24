const std = @import("std");
const g = @import("../gantry.zig");
const f = @import("support.zig");
const a = std.testing.allocator;
const eq = std.testing.expectEqual;

/// Undeclared packages, then unused declarations, as `want` spells them.
fn expectFindings(graph: *const g.Graph, rule: g.rules.DependencyRule, undeclared: []const []const u8, unused: []const []const u8) !void {
    var findings_owned = try graph.check(a, .{ .dependencies = &.{rule} });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    var got_undeclared: std.ArrayList([]const u8) = .empty;
    defer got_undeclared.deinit(a);
    var got_unused: std.ArrayList([]const u8) = .empty;
    defer got_unused.deinit(a);
    for (findings) |finding| switch (finding.reason) {
        .undeclared => {
            try std.testing.expect(finding.reference != null and finding.path != null);
            try got_undeclared.append(a, finding.package.?);
        },
        .unused => try got_unused.append(a, finding.dependency.?.name),
        else => return error.TestUnexpectedResult,
    };
    try eq(undeclared.len, got_undeclared.items.len);
    for (undeclared, got_undeclared.items) |want, got| try std.testing.expectEqualStrings(want, got);
    try eq(unused.len, got_unused.items.len);
    for (unused, got_unused.items) |want, got| try std.testing.expectEqualStrings(want, got);
}

test "npm imports join package.json by package name, builtins and paths aside" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "web/package.json", .text = "{\"dependencies\":{\"lodash\":\"1\",\"react\":\"1\",\"left-pad\":\"1\",\"@scope/used\":\"1\"},\"devDependencies\":{\"typescript\":\"5\"}}" },
        .{ .path = "web/src/a.ts", .text = "import x from 'lodash/fp'; import type {T} from '@scope/pkg/sub'; import fs from 'node:fs'; import p from 'path/posix'; import b from './b'; import i from '#internal'; import h from '~/alias'; import r from 'react'; import u from '@scope/used'; const m = import('chalk');" },
        .{ .path = "web/src/b.ts", .text = "" },
        .{ .path = "other.ts", .text = "import z from 'zod';" },
    } }).scan(a, .{});
    defer graph.deinit();
    // other.ts has no package.json above it: nothing to judge it by.
    try expectFindings(&graph, .{ .name = "deps" }, &.{ "@scope/pkg", "chalk" }, &.{"left-pad"});
    try expectFindings(&graph, .{ .name = "deps", .unused = &.{ .runtime, .development }, .ignore = &.{"chalk"} }, &.{"@scope/pkg"}, &.{ "left-pad", "typescript" });
    try expectFindings(&graph, .{ .name = "deps", .undeclared = false, .unused = &.{} }, &.{}, &.{});
    // Files outside `from` neither import nor make their manifest's declarations unused.
    try expectFindings(&graph, .{ .name = "deps", .from = "elsewhere/**" }, &.{}, &.{});
}

test "Python imports join pyproject by normalized name, with names for other spellings" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "pyproject.toml", .text = "[project]\nname='p'\ndependencies=['PyYAML>=1','requests','Flask_Login','unused-thing']\n[dependency-groups]\ntest=['pytest']\n" },
        .{ .path = "pkg/m.py", .text = "import yaml\nfrom requests.adapters import X\nimport os.path\nimport numpy\nimport flask_login\nfrom . import sibling\n" },
    } }).scan(a, .{});
    defer graph.deinit();
    try expectFindings(&graph, .{ .name = "deps" }, &.{ "yaml", "numpy" }, &.{ "PyYAML", "unused-thing" });
    try expectFindings(&graph, .{ .name = "deps", .names = &.{.{ .import = "yaml", .package = "pyyaml" }} }, &.{"numpy"}, &.{"unused-thing"});
}

test "Rust crates join Cargo.toml through use paths, extern crates and paths in code" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "Cargo.toml", .text = "[package]\nname = \"p\"\n[dependencies]\nserde = \"1\"\nserde-json = \"1\"\ntokio = \"1\"\nunused_crate = \"1\"\n[dev-dependencies]\nproptest = \"1\"\n" },
        .{ .path = "src/lib.rs", .text =
        \\use serde::Deserialize;
        \\use std::io;
        \\use crate::util::Thing;
        \\mod util;
        \\mod local { pub fn f() {} }
        \\use local::f;
        \\extern crate libc;
        \\#[tokio::main]
        \\async fn main() { let s = serde_json::to_string(&1); io::stdout(); Vec::<u8>::new(); }
        },
        .{ .path = "src/util.rs", .text = "pub struct Thing; fn g() { rand::random::<u8>(); }" },
    } }).scan(a, .{});
    defer graph.deinit();
    try expectFindings(&graph, .{ .name = "deps" }, &.{ "libc", "rand" }, &.{"unused_crate"});
}

test "a path from a Rust primitive type names no crate" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "Cargo.toml", .text = "[package]\nname = \"p\"\n" },
        .{ .path = "src/lib.rs", .text = "#[doc = u8::X] pub fn f() -> u32 { let _ = str::from_utf8(b\"\"); let _ = f64::consts::PI; char::from(1); u32::MAX + rand::random() }" },
    } }).scan(a, .{});
    defer graph.deinit();
    try eq(1, graph.references().len);
    try expectFindings(&graph, .{ .name = "deps" }, &.{"rand"}, &.{});
}

test "a Rust use path through a name another use binds names no crate" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "Cargo.toml", .text = "[package]\nname = \"p\"\n" },
        .{ .path = "src/lib.rs", .text =
        \\use std::{io, net::{self, tcp as wire}};
        \\use io::Read; use net::IpAddr; use wire::Stream;
        \\mod util;
        \\mod inner { use crate::util; use util::Thing; }
        \\// Each of these is the crate's own name, or bound elsewhere.
        \\use serde; use serde::Serialize; use anyhow::{self, anyhow}; use anyhow::Result;
        \\mod other { use io::Write; }
        \\fn f() { use std::fmt; }
        \\use fmt::Display;
        },
        .{ .path = "src/util.rs", .text = "" },
    } }).scan(a, .{});
    defer graph.deinit();
    try expectFindings(&graph, .{ .name = "deps" }, &.{ "serde", "anyhow", "io", "fmt" }, &.{});
}

test "a Rust type's use<> brings in no names" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "Cargo.toml", .text = "[package]\nname = \"p\"\n" },
        .{ .path = "src/lib.rs", .text = "fn f<'a>(x: &'a u8) -> impl Sized + use<'a> { rand::random(); x }" },
    } }).scan(a, .{});
    defer graph.deinit();
    try expectFindings(&graph, .{ .name = "deps" }, &.{"rand"}, &.{});
}

test "a Rust module declaration names a file of its crate, never a package of the same name" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "Cargo.toml", .text = "[dependencies]\nlog = \"1\"\n" },
        .{ .path = "src/lib.rs", .text = "mod log;\nmod generated;\nuse generated::Table;\n" },
        .{ .path = "src/log.rs", .text = "" },
    } }).scan(a, .{});
    defer graph.deinit();
    try expectFindings(&graph, .{ .name = "deps" }, &.{}, &.{"log"});
    try eq(g.frontend.Form.rust_mod, graph.references()[0].form);
}

test "Go imports join go.mod by the longest module path, indirect requirements aside" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "go.mod", .text = "module example.org/app\nrequire (\n\tgithub.com/x/y v1.0.0\n\tgithub.com/x/y/v2 v2.0.0\n\tgithub.com/z/w v1.0.0 // indirect\n\tgithub.com/q/r v1.0.0\n)\n" },
        .{ .path = "main.go", .text = "package main\nimport (\n\"fmt\"\n\"C\"\n\"github.com/x/y/v2/pkg\"\n\"example.net/undeclared/pkg\"\n\"github.com/q/r\"\n)\n" },
    } }).scan(a, .{});
    defer graph.deinit();
    try expectFindings(&graph, .{ .name = "deps" }, &.{"example.net/undeclared/pkg"}, &.{"github.com/x/y"});
    for (graph.dependencies()) |dep| if (std.mem.eql(u8, dep.name, "github.com/z/w")) try std.testing.expectEqualStrings("indirect", dep.group);
}

test "Zig, Nim and Java imports join their manifests" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "z/build.zig.zon", .text = ".{ .name = .p, .version = \"0.0.0\", .dependencies = .{ .visor = .{ .path = \"v\" }, .chronicle = .{ .path = \"c\" } }, .paths = .{\"\"} }" },
        .{ .path = "z/src/main.zig", .text = "const s = @import(\"std\"); const v = @import(\"visor\"); const l = @import(\"lookout\"); const u = @import(\"missing.zig\"); const b = @import(\"builtin\");" },
        .{ .path = "n/p.nimble", .text = "requires \"nim >= 2.0\", \"foo\", \"bar\"\n" },
        .{ .path = "n/a.nim", .text = "import strutils, std/os, pkg/foo, baz/sub\n" },
        .{ .path = "j/pom.xml", .text = "<project><dependencies><dependency><groupId>com.google.guava</groupId><artifactId>guava</artifactId><version>1</version></dependency><dependency><groupId>org.apache.commons</groupId><artifactId>commons-lang3</artifactId><version>3</version></dependency><dependency><groupId>junit</groupId><artifactId>junit</artifactId><version>4</version><scope>test</scope></dependency></dependencies></project>" },
        .{ .path = "j/src/A.java", .text = "package a;\nimport com.google.common.collect.ImmutableList;\nimport org.apache.commons.lang3.StringUtils;\nimport java.util.Map;\nimport javax.swing.JFrame;\nimport javax.inject.Inject;\n" },
    } }).scan(a, .{});
    defer graph.deinit();
    try expectFindings(&graph, .{ .name = "deps", .from = "z/**" }, &.{"lookout"}, &.{"chronicle"});
    try expectFindings(&graph, .{ .name = "deps", .from = "n/**" }, &.{"baz"}, &.{"bar"});
    try expectFindings(&graph, .{ .name = "deps", .from = "j/**" }, &.{ "com.google.common.collect", "javax.inject" }, &.{"com.google.guava:guava"});
    try expectFindings(&graph, .{ .name = "deps", .from = "j/**", .names = &.{.{ .import = "com.google.common", .package = "guava" }}, .ignore = &.{"javax.*"} }, &.{}, &.{});
}

test "a package a Zig manifest develops with is declared, and unused only where its scope is asked for" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "build.zig.zon", .text = ".{ .name = .p, .dependencies = .{ .visor = .{ .path = \"v\" } }, .dev_dependencies = .{ .doubles = .{ .path = \"d\" }, .idle = .{ .path = \"i\" } }, .tools = .{ .gate = .{ .path = \"g\" }, .run = .{ .path = \"r\" } } }" },
        .{ .path = "build.zig", .text = "const gate = @import(\"gate\"); const other = @import(\"other\"); pub fn build() void { gate.add(); other.add(); }" },
        .{ .path = "src/a.zig", .text = "const visor = @import(\"visor\"); pub const x = visor.x; test { _ = @import(\"doubles\"); }" },
    } }).scan(a, .{});
    defer graph.deinit();
    try eq(5, graph.dependencies().len);
    try expectFindings(&graph, .{ .name = "deps" }, &.{"other"}, &.{});
    try expectFindings(&graph, .{ .name = "deps", .unused = &.{ .runtime, .development } }, &.{"other"}, &.{ "idle", "run" });
}

test "an override declares no dependency: an import of its package is undeclared, and it is never unused" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "build.zig.zon", .text = ".{ .name = .p, .dependencies = .{ .visor = .{ .path = \"v\" } }, .overrides = .{ .visor = .{ .path = \"fork\" }, .deep = .{ .path = \"deep\" }, .idle = .{ .path = \"idle\" } } }" },
        .{ .path = "a.zig", .text = "const visor = @import(\"visor\"); const deep = @import(\"deep\"); pub const x = .{ visor.x, deep.x };" },
    } }).scan(a, .{});
    defer graph.deinit();
    try eq(4, graph.dependencies().len);
    try expectFindings(&graph, .{ .name = "deps", .unused = &.{ .runtime, .development, .override } }, &.{"deep"}, &.{});
    // Nor by the name a rule gives the import.
    try expectFindings(&graph, .{ .name = "deps", .names = &.{.{ .import = "deep", .package = "idle" }} }, &.{"deep"}, &.{});
}

test "what a Cargo workspace's members may inherit is no dependency of the package at its root" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "Cargo.toml", .text = "[package]\nname = \"app\"\n[workspace]\nmembers = [\"crates/x\"]\n[workspace.dependencies]\nserde = \"1\"\n[workspace.dependencies.rand]\nversion = \"1\"\n[dependencies]\nlog.workspace = true\n" },
        .{ .path = "src/main.rs", .text = "fn main() { rand::random(); }" },
        .{ .path = "crates/x/Cargo.toml", .text = "[package]\nname = \"x\"\n[dependencies]\nserde.workspace = true\n" },
        .{ .path = "crates/x/src/lib.rs", .text = "use serde::Serialize;" },
    } }).scan(a, .{});
    defer graph.deinit();
    try eq(4, graph.dependencies().len);
    try expectFindings(&graph, .{ .name = "deps", .unused = &.{ .runtime, .workspace } }, &.{"rand"}, &.{"log"});
}

test "a manifest's own package is never undeclared, by the name its ecosystem imports it" {
    var graph = try (f.Fixture{
        .items = &.{
            .{ .path = "c/Cargo.toml", .text = "[package]\nname = \"my-tool\"\n[dependencies]\nserde = \"1\"\n" },
            .{ .path = "c/src/lib.rs", .text = "pub fn run() {}" },
            .{ .path = "c/src/main.rs", .text = "use my_tool::run; use serde::Serialize; fn main() { run(); my_tool::run(); }" },
            .{ .path = "c/tests/it.rs", .text = "use my_tool::run; use other::thing;" },
            // The library's name is what is imported, before or after the package's.
            .{ .path = "l/Cargo.toml", .text = "[lib]\nname = \"engine\"\n[package]\nname = \"engine-rs\"\n[[bin]]\nname = \"tool\"\n" },
            .{ .path = "l/tests/it.rs", .text = "use engine::run; use engine_rs::run; use tool::run;" },
            .{ .path = "w/package.json", .text = "{\"name\":\"@me/ui\",\"exports\":{\"./button\":\"./button.js\"}}" },
            .{ .path = "w/test/a.ts", .text = "import a from '@me/ui/button'; import b from '@me/other';" },
            // Node lets a package import itself only through `exports`.
            .{ .path = "x/package.json", .text = "{\"name\":\"app\"}" },
            .{ .path = "x/a.ts", .text = "import a from 'app';" },
            .{ .path = "q/package.json", .text = "{\"name\":\"app\",\"exports\":null}" },
            .{ .path = "q/a.ts", .text = "import a from 'app';" },
            .{ .path = "y/pyproject.toml", .text = "[project]\nname = 'My-Pkg'\n[tool.poetry]\nname = 'numpy'\n" },
            .{ .path = "y/tests/t.py", .text = "import my_pkg.core\nimport numpy\n" },
            .{ .path = "o/pyproject.toml", .text = "[tool.poetry]\nname = 'poem'\n" },
            .{ .path = "o/tests/t.py", .text = "import poem\nimport numpy\n" },
            .{ .path = "g/go.mod", .text = "module example.org/app\n" },
            .{ .path = "g/main.go", .text = "package main\nimport (\n\"example.org/app/gen\"\n\"example.org/application\"\n\"example.org/app/nested/x\"\n)\n" },
            // A module inside another is one the outer must require.
            .{ .path = "g/nested/go.mod", .text = "module example.org/app/nested\n" },
            .{ .path = "z/build.zig.zon", .text = ".{ .name = .visor, .version = \"0.0.0\", .paths = .{\"\"} }" },
            .{ .path = "z/examples/a.zig", .text = "const v = @import(\"visor\"); const l = @import(\"lookout\");" },
            .{ .path = "n/tool.nimble", .text = "version = \"1.0\"\n" },
            .{ .path = "n/tests/t.nim", .text = "import tool, pkg/tool/sub, baz\n" },
            // A Maven group is its organisation's, whose other packages are declared.
            .{ .path = "j/pom.xml", .text = "<project><groupId>org.me</groupId><artifactId>app</artifactId></project>" },
            .{ .path = "j/src/A.java", .text = "package org.me.app;\nimport org.me.lib.B;\n" },
        },
    }).scan(a, .{});
    defer graph.deinit();
    for ([_]struct { []const u8, []const []const u8 }{
        .{ "c/**", &.{"other"} },
        .{ "l/**", &.{ "engine_rs", "tool" } },
        .{ "w/**", &.{"@me/other"} },
        .{ "x/**", &.{"app"} },
        .{ "q/**", &.{"app"} },
        .{ "y/**", &.{"numpy"} },
        .{ "o/**", &.{"numpy"} },
        // One import group is one place: its names are in byte order.
        .{ "g/**", &.{ "example.org/app/nested/x", "example.org/application" } },
        .{ "z/**", &.{"lookout"} },
        .{ "n/**", &.{"baz"} },
        .{ "j/**", &.{"org.me.lib"} },
    }) |case| try expectFindings(&graph, .{ .name = "deps", .from = case[0] }, case[1], &.{});
    // A `names` entry can lead to the package too.
    try expectFindings(&graph, .{ .name = "deps", .from = "l/**", .names = &.{.{ .import = "tool", .package = "engine" }} }, &.{"engine_rs"}, &.{});
}

test "a dependency rule needs the manifests a scan read" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "package.json", .text = "{\"dependencies\":{\"lodash\":\"1\"}}" },
        .{ .path = "a.ts", .text = "import x from 'lodash';" },
    } }).scan(a, .{ .manifests = false });
    defer graph.deinit();
    try std.testing.expectError(error.UnscannedManifests, graph.check(a, .{ .dependencies = &.{.{ .name = "deps" }} }));
    // What a manifest that could not be read or does not parse declares is
    // unknown, and the one above it does not answer for the files it governs.
    for ([_]?[]const u8{ null, "{" }) |text| {
        var unknown = try (f.Fixture{ .items = &.{
            .{ .path = "package.json", .text = "{\"dependencies\":{\"lodash\":\"1\"}}" },
            .{ .path = "a.ts", .text = "import y from 'left-pad';" },
            .{ .path = "in/package.json", .text = text },
            .{ .path = "in/a.ts", .text = "import x from 'lodash'; import y from 'react';" },
        } }).scan(a, .{});
        defer unknown.deinit();
        try eq(1, unknown.unread().len + unknown.invalid().len);
        try expectFindings(&unknown, .{ .name = "deps" }, &.{"left-pad"}, &.{"lodash"});
    }
}

test "an import that resolves to a selected file still uses its declaration" {
    // A Go `replace` to a local module.
    var replaced = try (f.Fixture{ .items = &.{
        .{ .path = "app/go.mod", .text = "module example.com/app\nrequire (\n\texample.com/lib v0.0.0\n\texample.com/gone v1.0.0\n)\nreplace example.com/lib => ../lib\n" },
        .{ .path = "app/main.go", .text = "package main\nimport \"example.com/lib\"\n" },
        .{ .path = "lib/go.mod", .text = "module example.com/lib\n" },
        .{ .path = "lib/lib.go", .text = "package lib\n" },
    } }).scan(a, .{});
    defer replaced.deinit();
    try f.edge(&replaced, "app/main.go", "lib/lib.go", .import, 1);
    try expectFindings(&replaced, .{ .name = "deps" }, &.{}, &.{"example.com/gone"});
    // A Go workspace member.
    var workspace = try (f.Fixture{ .items = &.{
        .{ .path = "go.work", .text = "go 1.22\nuse (\n\t./app\n\t./lib\n)\n" },
        .{ .path = "app/go.mod", .text = "module example.com/app\nrequire example.com/lib v0.0.0\n" },
        .{ .path = "app/main.go", .text = "package main\nimport \"example.com/lib\"\n" },
        .{ .path = "lib/go.mod", .text = "module example.com/lib\n" },
        .{ .path = "lib/lib.go", .text = "package lib\n" },
    } }).scan(a, .{});
    defer workspace.deinit();
    try f.edge(&workspace, "app/main.go", "lib/lib.go", .import, 1);
    try expectFindings(&workspace, .{ .name = "deps" }, &.{}, &.{});
    // A Zig path dependency mapped through a named module.
    var zig = try (f.Fixture{ .items = &.{
        .{ .path = "build.zig.zon", .text = ".{ .name = .app, .dependencies = .{ .foo = .{ .path = \"deps/foo\" }, .bar = .{ .path = \"deps/bar\" } } }" },
        .{ .path = "src/main.zig", .text = "const foo = @import(\"foo\");" },
        .{ .path = "deps/foo/src/foo.zig", .text = "" },
    } }).scan(a, .{ .named_modules = &.{.{ .name = "foo", .path = "deps/foo/src/foo.zig" }} });
    defer zig.deinit();
    try f.edge(&zig, "src/main.zig", "deps/foo/src/foo.zig", .import, 1);
    try expectFindings(&zig, .{ .name = "deps", .from = "src/**" }, &.{}, &.{"bar"});
}
