//! Properties that hold for any bytes, checked by shakedown's `check` for every
//! lexer and every manifest and config reader. `zig build test` runs each over
//! its examples and then seeded cases; `zig build test --fuzz` searches. Dependency rules
//! run over every manifest graph, and import spellings give package names.
//!
//! For each input: nothing panics or leaks, a scan fails only with an error a
//! reader documents, output is bounded by the input, and the same bytes give
//! the same result twice.
const dependency_check_module = @import("../rules/dependency_check.zig");
const std = @import("std");
const testing = std.testing;
const g = @import("../gantry.zig");
const f = @import("support.zig");
const lexer = @import("../lexer.zig");
const tokens = @import("../tokens.zig");
const manifests = @import("../manifests.zig");
const jsonc = @import("../jsonc.zig");

/// The longest input a property reads.
const most = 4096;

const shakedown = @import("shakedown");

/// Bytes of any kind, up to `most`.
fn bytesOf(c: *shakedown.Case) error{OutOfMemory}![]u8 {
    return shakedown.gen.string(c.source, c.gpa, .{ .kind = .bytes, .max_len = most, .average = 256 });
}

/// `run` as a property over any bytes (`body`, which each test hands `shakedown.check` in its own
/// body, where a fuzzing build's first pass finds it), and over examples, each an input worth
/// keeping as one.
fn Bytes(comptime run: fn ([]const u8) anyerror!void) type {
    return struct {
        fn body(_: void, c: *shakedown.Case) anyerror!void {
            try run(try bytesOf(c));
        }

        fn examples(list: []const []const u8) !void {
            for (list) |text| try run(text);
        }
    };
}

/// One file read from memory.
const One = struct {
    path: []const u8,
    text: []const u8,
    fn read(one: One, a: std.mem.Allocator, _: std.Io, path: []const u8) !?[]const u8 {
        if (std.mem.eql(u8, path, one.path)) {
            const value = try a.dupe(u8, one.text);
            return value;
        }
        return "";
    }
};

/// Errors a single-file reader returns for bytes it cannot read: a
/// `FileError`, which a scan records instead.
fn documented(err: anyerror) bool {
    inline for (@typeInfo(g.FileError).error_set.error_names.?) |name| {
        if (err == @field(anyerror, name)) return true;
    }
    return false;
}

const everything: []const g.rules.TokenRule = &.{
    .{ .name = "names", .tokens = &.{"*"} },
    .{ .name = "values", .kind = .string, .tokens = &.{"*"} },
};

/// A scan fails only for its reader; bytes it cannot read are records.
fn scanOnce(paths: []const []const u8, one: One, options: g.Options) !g.Graph {
    return g.scan(testing.allocator, std.testing.io, paths, one, One.read, options) catch |err| {
        std.debug.print("scan of {s} failed: {s}\n", .{ one.path, @errorName(err) });
        return err;
    };
}

/// Scan `paths`, the first holding `text`, twice, and compare what came out.
fn scanTwice(paths: []const []const u8, text: []const u8, options: g.Options) !void {
    const one: One = .{ .path = paths[0], .text = text };
    var first = try scanOnce(paths, one, options);
    defer first.deinit();
    var second = try scanOnce(paths, one, options);
    defer second.deinit();
    // Only the file holding the bytes can be invalid, the same way twice.
    try testing.expectEqual(first.invalid().len, second.invalid().len);
    for (first.invalid(), second.invalid()) |x, y| {
        try testing.expectEqualStrings(paths[0], x.path);
        try testing.expectEqualStrings(x.path, y.path);
        try testing.expectEqual(x.cause, y.cause);
        try testing.expectEqual(x.offset, y.offset);
    }
    try sameGraph(&first, &second);
    try testing.expect(first.references().len <= text.len);
    try testing.expect(first.dependencies().len <= text.len);
    try testing.expect(first.tokens().len <= text.len);
    try checkTokens(&first, text);
    if (options.manifests) try checkDependencies(&first);
}

/// A dependency rule over any graph reports at most once per reference and
/// declaration, each finding with its evidence.
fn checkDependencies(graph: *const g.Graph) !void {
    var findings_owned = try graph.check(testing.allocator, .{ .dependencies = &.{.{ .name = "deps", .unused = &.{ .runtime, .development, .optional, .build } }} });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try testing.expect(findings.len <= graph.references().len + graph.dependencies().len);
    for (findings) |finding| switch (finding.reason) {
        .undeclared => try testing.expect(finding.reference != null and finding.package != null and finding.path != null),
        .unused => try testing.expect(finding.dependency != null),
        else => return error.TestUnexpectedResult,
    };
}

fn sameGraph(x: *const g.Graph, y: *const g.Graph) !void {
    try testing.expectEqual(x.edges().len, y.edges().len);
    for (x.edges(), y.edges()) |a, b| {
        try testing.expectEqualStrings(a.from, b.from);
        try testing.expectEqualStrings(a.to, b.to);
        try testing.expectEqual(a.count, b.count);
    }
    try testing.expectEqual(x.references().len, y.references().len);
    for (x.references(), y.references()) |a, b| {
        try testing.expectEqualStrings(a.name, b.name);
        try testing.expectEqual(a.offset, b.offset);
    }
    try testing.expectEqual(x.dependencies().len, y.dependencies().len);
    for (x.dependencies(), y.dependencies()) |a, b| {
        try testing.expectEqualStrings(a.name, b.name);
        try testing.expectEqualStrings(a.requirement, b.requirement);
        try testing.expectEqualStrings(a.source, b.source);
    }
    try testing.expectEqual(x.unsupported().len, y.unsupported().len);
    try testing.expectEqual(x.tokens().len, y.tokens().len);
    for (x.tokens(), y.tokens()) |a, b| {
        try testing.expectEqualStrings(a.text, b.text);
        try testing.expectEqual(a.offset, b.offset);
    }
}

/// Recorded tokens are in order, lie inside the file, say where they are,
/// and a name is the bytes at its offset.
fn checkTokens(graph: *const g.Graph, text: []const u8) !void {
    var last: usize = 0;
    for (graph.tokens()) |token| {
        try testing.expect(token.offset >= last and token.offset < text.len);
        last = token.offset;
        var line: usize = 1;
        var start: usize = 0;
        for (text[0..token.offset], 0..) |c, i| if (c == '\n') {
            line += 1;
            start = i + 1;
        };
        try testing.expectEqual(line, token.line);
        try testing.expectEqual(token.offset - start + 1, token.column);
        try testing.expect(token.text.len <= text.len - token.offset);
        // A Zig `@"name"` starts at its `@` and is spelled otherwise than it reads;
        // Rust's `r#name` reads as the name after its `#`.
        const spelled = text[token.offset..];
        const raw = std.mem.endsWith(u8, token.path, ".rs") and std.mem.startsWith(u8, spelled, "r#") and std.mem.startsWith(u8, spelled[2..], token.text);
        if (token.kind == .identifier and spelled[0] != '@' and !raw) try testing.expectStringStartsWith(spelled, token.text);
    }
}

/// The lexer emits ordered tokens inside the text, no more than one per
/// byte, the same way twice, and fails only for memory. A string's value is
/// never longer than its spelling. Without newlines it emits the rest alike.
fn checkLexer(comptime syntax: lexer.Syntax, language: ?g.Language, text: []const u8) !void {
    const a = testing.allocator;
    const first = lexer.lex(syntax, a, text) catch |err| switch (err) {
        error.OutOfMemory => return err,
    };
    defer a.free(first);
    const second = try lexer.lex(syntax, a, text);
    defer a.free(second);
    try testing.expect(first.len <= text.len);
    try testing.expectEqual(first.len, second.len);
    var last: usize = 0;
    for (first, second) |x, y| {
        try testing.expectEqual(x.kind, y.kind);
        try testing.expectEqual(x.offset, y.offset);
        try testing.expectEqual(x.end, y.end);
        try testing.expect(x.offset >= last and x.offset <= x.end and x.end <= text.len);
        last = x.offset;
        const at = @intFromPtr(x.text.ptr) -% @intFromPtr(text.ptr);
        try testing.expect(x.text.len == 0 or (at >= x.offset and at + x.text.len <= x.end));
        if (language) |lang| if (x.kind == .string) {
            var arena: std.heap.ArenaAllocator = .init(a);
            defer arena.deinit();
            for ([_]bool{ false, true }) |keep| {
                const value = try tokens.value(arena.allocator(), lang, x.text, keep);
                try testing.expect(value.len <= x.text.len);
                try testing.expectEqualStrings(value, try tokens.value(arena.allocator(), lang, x.text, keep));
            }
        };
    }
    // The compact lexer emits the same stream without its newlines.
    const compacted = try lexer.lexCompact(syntax, a, text, null);
    defer a.free(compacted);
    const kept = lexer.compact(second);
    try testing.expectEqual(kept.len, compacted.len);
    for (kept, compacted) |x, y| {
        try testing.expectEqual(x.kind, y.kind);
        try testing.expectEqual(x.offset, y.offset);
        try testing.expectEqual(x.end, y.end);
        try testing.expectEqualStrings(x.text, y.text);
    }
}

/// Lexing, import recovery and a scan recording every name and string, as a property over bytes
/// (`Bytes`).
fn Source(comptime language: g.Language, comptime path: []const u8) type {
    const Property = struct {
        fn one(text: []const u8) anyerror!void {
            // Zig's tokens are std's; what is read from them is checked below as every language's.
            if (comptime language != .zig) try checkLexer(@field(lexer.Syntax, @tagName(language)), language, text);
            if (f.imports(testing.allocator, language, text)) |recovered| {
                var imports = recovered;
                defer imports.deinit();
                try testing.expect(imports.items().len <= text.len);
                try testing.expect(imports.unsupported().len <= text.len);
            } else |err| if (!documented(err)) return err;
            try scanTwice(&.{path}, text, .{ .manifests = false, .tokens = everything });
        }
    };
    return Bytes(Property.one);
}

/// A manifest or config read through a scan, beside a source that can use it, as a property over
/// bytes (`Bytes`).
fn Manifest(comptime paths: []const []const u8, comptime syntax: ?lexer.Syntax) type {
    const Property = struct {
        fn one(text: []const u8) anyerror!void {
            if (syntax) |s| try checkLexer(s, null, text);
            if (manifests.supported(paths[0])) {
                var arena: std.heap.ArenaAllocator = .init(testing.allocator);
                defer arena.deinit();
                if (manifests.read(arena.allocator(), paths[0], text)) |declared| {
                    try testing.expect(declared.dependencies.len <= text.len);
                    try testing.expect(declared.unsupported.len <= text.len);
                } else |err| if (err != error.UnsupportedManifest and !documented(err)) return err;
            }
            try scanTwice(paths, text, .{});
        }
    };
    return Bytes(Property.one);
}

// Seeds follow the bench corpus: an import, a long comment and a string
// that only looks like an import, plus each language's awkward literals.

test "fuzz: Zig source" {
    try Source(.zig, "src/a.zig").examples(&.{
        "const dep = @import(\"f0.zig\");\n// comment comment\nconst text = \"@import(\\\"fake.zig\\\")\";\n",
        "const s = \\\\multi \"line\"\n;\nconst c = '\\x1b'; const q = @\"name\"; const e = \"\\u{1b}[0m\";",
        "const std = @import(\"std\"); const x = std.mem.eql; test { _ = @import(\"t.zig\").T; }",
    });
    try shakedown.check(testing.allocator, {}, Source(.zig, "src/a.zig").body, .{});
}
test "fuzz: C source" {
    try Source(.c, "src/a.h").examples(&.{
        "#include \"f0.h\"\n/* comment */\nconst char *s = \"#include fake\";\n",
        "#include <sys/types.h>\n#define X \\\n  1\nconst char *r = R\"x(a\"b)x\"; char c = '\\033'; const char *e = \"\\e[\\x1b]\";",
        "#if 0\n#include \"g.h\"\n#endif\n// line\n#include",
        "#if 0\nthis won't build\n#endif\n#include \"c.h\"\n",
    });
    try shakedown.check(testing.allocator, {}, Source(.c, "src/a.h").body, .{});
}
test "fuzz: JavaScript and TypeScript source" {
    try Source(.javascript, "src/a.ts").examples(&.{
        "import './f0';\nconst dep = import('./f0');\n// comment\nconst text = `import './fake'`;\n",
        "const r = /a\\/b[/]/g; const t = `x ${ `y ${\"z\"}` } w`; require('./x'); export * from \"./y\";",
        "import type { A } from './a'; const s = '\\u{1b}[' + \"\\x1b]\"; label: { break label; }",
        "const A = () => <p>Don't</p>;\nconst B = lazy(() => import('./B.jsx'));\n",
    });
    try shakedown.check(testing.allocator, {}, Source(.javascript, "src/a.ts").body, .{});
}
test "fuzz: Python source" {
    try Source(.python, "py/a.py").examples(&.{
        "import g0.f0\n# comment\ntext = \"import fake\"\n",
        "from . import x, y\nfrom ..a.b import (c,\n d)\n__all__ = ['x', \"y\"]\ns = r'\\x1b[' + b'\\033[' + '''triple'''\n",
        "import importlib\nm = importlib.import_module('x')\n__import__('y')\nif a: \\\n  import z\n",
    });
    try shakedown.check(testing.allocator, {}, Source(.python, "py/a.py").body, .{});
}
test "fuzz: Go source" {
    try Source(.go, "go/a.go").examples(&.{
        "package g0\nimport \"example.com/bench/g0\"\n// comment\nvar text = `import \"fake\"`\n",
        "//go:build linux && !cgo\n\npackage a\n\nimport (\n\tf \"fmt\"\n\t_ \"embed\"\n)\nvar r = '\\x1b'\nvar s = \"\\033[\\u001b]\"\n",
        "// +build ignore\npackage a_test\nimport . \"example.com/x\"\n",
    });
    try shakedown.check(testing.allocator, {}, Source(.go, "go/a.go").body, .{});
}
test "fuzz: Rust source" {
    try Source(.rust, "rust/src/a.rs").examples(&.{
        "use super::f0::Thing;\n// comment\nlet text = r#\"use crate::fake;\"#;\n",
        "#[cfg(test)] mod tests { use super::*; }\nmod a; pub mod b;\nfn f<'a>(x: &'a str) -> char { 'x' }\n/* a /* nested */ b */ include!(\"x.rs\");",
        "use crate::{a::{b, c}, d as e}; let s = \"\\x1b[\\u{1b}]\"; let b = b'\\n';",
        "use ::serde::de; extern crate libc as c; #[tokio::main] fn f() { serde_json::to_string(&1); Vec::<u8>::new(); x.y::<T>(); $crate::z; }",
    });
    try shakedown.check(testing.allocator, {}, Source(.rust, "rust/src/a.rs").body, .{});
}
test "fuzz: Nim source" {
    try Source(.nim, "src/a.nim").examples(&.{
        "import std/os, ./b, ../c/d\ninclude e\nfrom f import g\n# comment\n",
        "#[ block #[ nested ]# ]#\nlet s = \"\\e[\\27]\"\nlet r = r\"raw\\\" & fmt\"{x}\" & \"\"\"triple\"\"\"\nlet c = '\\n'\nlet n = 1'i8\n",
        "when defined(windows):\n  import winlean\nelse:\n  import posix\nimport a/[b, c] except d\n",
    });
    try shakedown.check(testing.allocator, {}, Source(.nim, "src/a.nim").body, .{});
}
test "fuzz: Java source" {
    try Source(.java, "src/main/java/a/B.java").examples(&.{
        "package a;\nimport java.util.List;\nimport static a.C.d;\nimport a.b.*;\n// comment\nclass B { String s = \"import fake\"; }\n",
        "package a; class B { String t = \"\"\"\n  text block \\\"\"\" \n  \"\"\"; char c = '\\''; Object o = Class.forName(\"x\"); }",
        "/** doc */ module m { requires java.base; }",
    });
    try shakedown.check(testing.allocator, {}, Source(.java, "src/main/java/a/B.java").body, .{});
}

test "fuzz: build.zig.zon" {
    try Manifest(&.{"build.zig.zon"}, null).examples(&.{
        ".{ .name = .x, .version = \"0.1.0\", .dependencies = .{ .a = .{ .url = \"git+https://h/a#v1\", .hash = \"a-1\" }, .@\"b-c\" = .{ .path = \"../b\", .lazy = true } }, .paths = .{\"\"} }",
        ".{ .dev_dependencies = .{ .a = .{ .url = \"https://h/a\", .hash = \"a-1\" } }, .tools = .{ .b = 1 }, .overrides = .{ .c = .{ .path = \"c\" } }, .dependencies = .{} }",
        ".{ .name = .floats, .x = 0x.P0, .y = 0.0_05e94, .dependencies = .{} }",
    });
    // The nightly's `0x.P0`: std's parser takes it as a number and its float reader does not.
    try shakedown.check(testing.allocator, {}, Manifest(&.{"build.zig.zon"}, null).body, .{ .regressions = &.{"79f79:30:2aca6:78:124c2:2e:21ff3:50:b80c9:30:218"} });
}
test "fuzz: package.json" {
    try Manifest(&.{ "package.json", "a.ts" }, null).examples(&.{
        "{\"dependencies\":{\"external\":\"1\"}}\n",
        "{\"name\":\"x\",\"dependencies\":{\"k\":\"github:me/k#main\",\"l\":\"file:../l\",\"w\":\"workspace:*\"},\"devDependencies\":{\"t\":\"^1\"},\"optionalDependencies\":{}}",
    });
    try shakedown.check(testing.allocator, {}, Manifest(&.{ "package.json", "a.ts" }, null).body, .{});
}
test "fuzz: Cargo.toml" {
    try Manifest(&.{"Cargo.toml"}, .python).examples(&.{
        "[package]\nname = 'x'\n[dependencies]\nserde = \"1\"\nengine = { git = \"https://h/e\", branch = \"main\" }\n[dev-dependencies]\nlocal = { path = \"../l\" }\n[target.'cfg(unix)'.build-dependencies]\ncc = '1'\n",
        "[workspace.dependencies]\na = { workspace = true }\n[dependencies.b]\nversion = \"2\"\n",
        "[[bin]]\nname = 'tool'\n[dependencies]\nserde.version = \"1\"\nserde.features = [\"derive\"]\n\"q.x\".path = '../q'\n[[bench]]\nharness = false\n",
    });
    try shakedown.check(testing.allocator, {}, Manifest(&.{"Cargo.toml"}, .python).body, .{});
}
test "fuzz: pyproject.toml" {
    try Manifest(&.{"pyproject.toml"}, .python).examples(&.{
        "[project]\nname = 'tool'\ndependencies = [\n 'requests>=2',\n 'mylib @ git+https://h/m.git@v1',\n]\n[project.optional-dependencies]\nx = ['y']\n",
        "[tool.poetry.dependencies]\npython = \"^3.11\"\nz = { path = \"../z\" }\n[dependency-groups]\ndev = ['pytest']\n",
        "[project]\ndependencies = ['a']\n[[tool.mypy.overrides]]\nmodule = 'x.*'\n[[tool.poetry.source]]\nname = 'm'\n",
        "[project]\ndependencies = [}\n[project.optional-dependencies]\nx{ = []}\n",
    });
    try shakedown.check(testing.allocator, {}, Manifest(&.{"pyproject.toml"}, .python).body, .{});
}
test "fuzz: go.mod" {
    try Manifest(&.{ "go.mod", "a.go" }, .go).examples(&.{
        "module example.com/bench\nrequire example.com/external v1.0.0\n",
        "module example.com/me/cli\n\ngo 1.22\n\nrequire (\n\tgithub.com/me/core v1.2.0 // indirect\n)\nreplace github.com/me/core => ../core\n",
    });
    try shakedown.check(testing.allocator, {}, Manifest(&.{ "go.mod", "a.go" }, .go).body, .{});
}
test "fuzz: go.work" {
    try Manifest(&.{ "go.work", "a/go.mod" }, .go).examples(&.{
        "go 1.22\n\nuse (\n\t./a\n\t../b\n)\nreplace example.com/x v1.0.0 => ./x\n",
    });
    try shakedown.check(testing.allocator, {}, Manifest(&.{ "go.work", "a/go.mod" }, .go).body, .{});
}
test "fuzz: .nimble" {
    try Manifest(&.{"pkg.nimble"}, .nim).examples(&.{
        "version = \"0.1.0\"\nrequires \"nim >= 2.0\", \"https://h/x#head\"\ntaskRequires \"test\", \"unittest2\"\nfeature \"x\":\n  requires \"y\"\n",
        "requires(\"a\")\nrequires someVar\n",
    });
    try shakedown.check(testing.allocator, {}, Manifest(&.{"pkg.nimble"}, .nim).body, .{});
}
test "fuzz: pom.xml" {
    try Manifest(&.{"pom.xml"}, null).examples(&.{
        "<project><groupId>g</groupId><artifactId>a</artifactId><version>1</version><properties><v>2</v></properties><dependencies><dependency><groupId>x</groupId><artifactId>y</artifactId><version>${v}</version><scope>test</scope><optional>true</optional></dependency></dependencies></project>",
        "<?xml version=\"1.0\"?><!-- c --><project><dependencies><dependency><groupId>${missing}</groupId></dependency></dependencies></project>",
    });
    try shakedown.check(testing.allocator, {}, Manifest(&.{"pom.xml"}, null).body, .{});
}
test "fuzz: build.gradle" {
    try Manifest(&.{"build.gradle"}, .groovy).examples(&.{
        "dependencies {\n  implementation 'g:a:1'\n  testImplementation group: 'g', name: 'b', version: '2'\n  api project(':libs:x')\n  implementation \"g:c:$v\"\n}\n",
        "buildscript { dependencies { classpath 'g:p:1' } }\ndependencies { implementation libs.foo }\n",
    });
    try shakedown.check(testing.allocator, {}, Manifest(&.{"build.gradle"}, .groovy).body, .{});
}
test "fuzz: build.gradle.kts" {
    try Manifest(&.{"build.gradle.kts"}, .kotlin).examples(&.{
        "dependencies {\n    implementation(\"g:a:1\")\n    testImplementation(platform(\"g:bom:2\"))\n    `api`(project(\":x\"))\n}\n",
    });
    try shakedown.check(testing.allocator, {}, Manifest(&.{"build.gradle.kts"}, .kotlin).body, .{});
}
test "fuzz: tsconfig.json" {
    try Manifest(&.{ "tsconfig.json", "src/a.ts" }, null).examples(&.{
        "{\n  // comment\n  \"compilerOptions\": { \"baseUrl\": \".\", \"paths\": { \"@/*\": [\"src/*\"], }, },\n  /* block */ \"extends\": \"./base.json\",\n}\n",
        "{\"extends\": [\"./a.json\", \"./b.json\"], \"compilerOptions\": {\"paths\": {\"x\": [\"y\"]}}}",
    });
    try shakedown.check(testing.allocator, {}, Manifest(&.{ "tsconfig.json", "src/a.ts" }, null).body, .{});
}
test "fuzz: jsconfig.json" {
    try Manifest(&.{ "jsconfig.json", "src/a.js" }, null).examples(&.{
        "{\"compilerOptions\":{\"baseUrl\":\"src\"}}",
    });
    try shakedown.check(testing.allocator, {}, Manifest(&.{ "jsconfig.json", "src/a.js" }, null).body, .{});
}

test "fuzz: package names in import spellings" {
    const dependencies = dependency_check_module;
    const Property = struct {
        fn one(text: []const u8) anyerror!void {
            for (std.enums.values(dependencies.Ecosystem)) |e| {
                // A package is a slice of the spelling, never more.
                const package = dependencies.packageOf(e, text) orelse continue;
                try testing.expect(package.len > 0 and @intFromPtr(package.ptr) >= @intFromPtr(text.ptr) and @intFromPtr(package.ptr) + package.len <= @intFromPtr(text.ptr) + text.len);
                try testing.expect(dependencies.declares(e, .{ .manifest = "m", .name = package }, package) or e == .java);
            }
        }
    };
    try Bytes(Property.one).examples(&.{ "@scope/pkg/sub", "node:fs", "requests.adapters.X", "::serde::de", "github.com/x/y/v2/pkg", "pkg/foo/bar", "com.google.common.collect.List", "" });
    try shakedown.check(testing.allocator, {}, Bytes(Property.one).body, .{});
}

test "fuzz: Zig test context changes kinds only" {
    const Property = struct {
        fn one(text: []const u8) anyerror!void {
            const one_file: One = .{ .path = "src/a.zig", .text = text };
            const paths: []const []const u8 = &.{ "src/a.zig", "src/b.zig", "src/c.zig" };
            var classified = try scanOnce(paths, one_file, .{ .manifests = false });
            defer classified.deinit();
            // Every import a test import: the pairs recovery gives unclassified.
            var plain = try scanOnce(paths, one_file, .{ .manifests = false, .test_paths = &.{"**"} });
            defer plain.deinit();
            try testing.expectEqual(plain.references().len, classified.references().len);
            for (plain.references(), classified.references()) |x, y| {
                try testing.expectEqualStrings(x.name, y.name);
                try testing.expectEqual(x.offset, y.offset);
                try testing.expectEqualStrings(x.member orelse "", y.member orelse "");
                try testing.expectEqual(x.resolved, y.resolved);
                try testing.expect(x.kind == .@"test" and (y.kind == .import or y.kind == .@"test"));
            }
            // Coalesced by kind, so one plain edge is up to two classified ones.
            var total: g.ReferenceCount = .fromRaw(0);
            for (classified.edges()) |e| {
                total = try total.add(e.count);
                var found = false;
                for (plain.edges()) |p| found = found or (std.mem.eql(u8, p.from, e.from) and std.mem.eql(u8, p.to, e.to));
                try testing.expect(found);
            }
            for (plain.edges()) |p| {
                try testing.expectEqual(g.Kind.@"test", p.kind);
                total = try total.sub(p.count);
            }
            try testing.expect(total.eql(.fromRaw(0)));
        }
    };
    try Bytes(Property.one).examples(&.{
        "const b = @import(\"b.zig\");\npub fn run() void { b.go(); }\ntest { _ = @import(\"c.zig\"); }\n",
        "const builtin = @import(\"builtin\");\nconst c = @import(\"c.zig\");\nfn helper() void { _ = c; }\npub const T = if (builtin.is_test) @import(\"b.zig\") else struct {};\ntest { helper(); }\n",
        "const Self = @This();\nconst b = @import(\"b.zig\");\nx: u8,\npub fn f(s: Self) void { s.g(); }\nfn g(_: Self) void { _ = b; }\ntest \"g\" { _ = @import(\"b.zig\").T; }\n",
    });
    try shakedown.check(testing.allocator, {}, Bytes(Property.one).body, .{});
}

// A word followed by an empty string and one more token read the string's
// first byte, which is not there: a failing input the properties found.
/// Words written hard against pieces a lexer skips (comments, text blocks, Nim's nested block
/// comments) come out as word tokens, in order, each at its offset: a skipped piece ends exactly
/// where it closes, never a byte later or sooner. Unlike the properties above, the answer is
/// known before the lexer runs: the input is made from the words and pieces. Each test hands
/// `body` to `shakedown.check` in its own body.
fn Skipped(comptime syntax: lexer.Syntax, comptime pieces: []const []const u8) type {
    return struct {
        fn body(_: void, c: *shakedown.Case) anyerror!void {
            const a = c.gpa;
            var text: std.ArrayList(u8) = .empty;
            defer text.deinit(a);
            var words: std.ArrayList(struct { offset: usize, len: usize }) = .empty;
            defer words.deinit(a);
            const count = shakedown.gen.intRange(c.source, usize, 1, 24);
            for (0..count) |n| {
                // A word, then a piece with nothing between, then sometimes a space.
                const at = text.items.len;
                try text.print(a, "w{d}", .{n});
                try words.append(a, .{ .offset = at, .len = text.items.len - at });
                try text.appendSlice(a, pieces[shakedown.gen.intRange(c.source, usize, 0, pieces.len - 1)]);
                if (shakedown.gen.boolean(c.source)) try text.append(a, ' ');
            }
            const lexed = try lexer.lex(syntax, a, text.items);
            defer a.free(lexed);
            errdefer std.debug.print("{t}: {s}\n", .{ syntax, text.items });
            var found: usize = 0;
            for (lexed) |token| {
                if (token.kind != .word) continue;
                if (found == words.items.len) return error.TestUnexpectedResult;
                const want = words.items[found];
                try testing.expectEqual(want.offset, token.offset);
                try testing.expectEqualStrings(text.items[want.offset..][0..want.len], token.text);
                found += 1;
            }
            try testing.expectEqual(words.items.len, found);
        }
    };
}

// Cargo dependencies written in each form Cargo takes (a version string, an inline table with a
// version and a path or a git source, dotted keys, a `[dependencies.name]` table) read back as
// written: each once, in order, with its requirement, its source and where it comes from. As
// with `checkSkipped`, the answer is known before the reader runs.
test "fuzz: Cargo dependencies read back as written, in every form" {
    const Any = struct {
        fn body(_: void, c: *shakedown.Case) anyerror!void {
            var arena: std.heap.ArenaAllocator = .init(c.gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const Want = struct { name: []const u8, requirement: []const u8, source: []const u8 = "", origin: []const u8 = "registry" };
            var head: std.ArrayList(u8) = .empty;
            var tables: std.ArrayList(u8) = .empty;
            var listed: std.ArrayList(Want) = .empty;
            var tabled: std.ArrayList(Want) = .empty;
            try head.appendSlice(a, "[package]\nname = 'x'\n[dependencies]\n");
            const suffixes = [_][]const u8{ "", "-core", "_sys", "2" };
            for (0..shakedown.gen.intRange(c.source, usize, 0, 12)) |n| {
                const name = try a.print("d{d}{s}", .{ n, suffixes[shakedown.gen.intRange(c.source, usize, 0, suffixes.len - 1)] });
                const version = try a.print("{d}.{d}", .{ shakedown.gen.intRange(c.source, u8, 0, 99), shakedown.gen.intRange(c.source, u8, 0, 99) });
                const local = try a.print("../{s}", .{name});
                const remote = try a.print("https://h/{s}", .{name});
                switch (shakedown.gen.intRange(c.source, u8, 0, 4)) {
                    0 => {
                        try head.print(a, "{s} = \"{s}\"\n", .{ name, version });
                        try listed.append(a, .{ .name = name, .requirement = version });
                    },
                    1 => {
                        try head.print(a, "{s} = {{ version = \"{s}\", path = \"{s}\" }}\n", .{ name, version, local });
                        try listed.append(a, .{ .name = name, .requirement = version, .source = local, .origin = "local" });
                    },
                    2 => {
                        try head.print(a, "{s} = {{ git = \"{s}\", version = \"{s}\" }}\n", .{ name, remote, version });
                        try listed.append(a, .{ .name = name, .requirement = version, .source = remote, .origin = "remote" });
                    },
                    3 => {
                        try head.print(a, "{s}.version = \"{s}\"\n{s}.path = \"{s}\"\n", .{ name, version, name, local });
                        try listed.append(a, .{ .name = name, .requirement = version, .source = local, .origin = "local" });
                    },
                    else => {
                        try tables.print(a, "[dependencies.{s}]\nversion = \"{s}\"\ngit = \"{s}\"\n", .{ name, version, remote });
                        try tabled.append(a, .{ .name = name, .requirement = version, .source = remote, .origin = "remote" });
                    },
                }
            }
            const text = try std.mem.concat(a, u8, &.{ head.items, tables.items });
            errdefer std.debug.print("Cargo.toml:\n{s}\n", .{text});
            const read = try manifests.read(a, "Cargo.toml", text);
            const wants = try std.mem.concat(a, Want, &.{ listed.items, tabled.items });
            try testing.expectEqual(wants.len, read.dependencies.len);
            for (wants, read.dependencies) |want, got| {
                try testing.expectEqualStrings(want.name, got.name);
                try testing.expectEqualStrings(want.requirement, got.requirement);
                try testing.expectEqualStrings(want.source, got.source);
                try testing.expectEqualStrings(want.origin, @tagName(got.origin));
            }
        }
    };
    try shakedown.check(testing.allocator, {}, Any.body, .{});
}

// A JSON-with-comments object whose string values hold what a comment or a trailing comma looks
// like (`//`, `/*`, `*/`, `,` before `}`) and escaped quotes and backslashes, with comments and
// a trailing comma between its members, reads back each value as written.
test "fuzz: JSONC reads every string as written, between comments and trailing commas" {
    const Any = struct {
        fn body(_: void, c: *shakedown.Case) anyerror!void {
            var arena: std.heap.ArenaAllocator = .init(c.gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const pieces = [_][]const u8{ "a", " ", "//", "/*", "*/", "\"", "\\", ",", "}", "]", "\\\"" };
            const between = [_][]const u8{ "", " ", "\n", "// c \"q\n", "/* c, } */", "/**/" };
            var out: std.Io.Writer.Allocating = .init(a);
            const w = &out.writer;
            var values: std.ArrayList([]const u8) = .empty;
            try w.writeByte('{');
            const count = shakedown.gen.intRange(c.source, usize, 0, 8);
            for (0..count) |n| {
                var value: std.ArrayList(u8) = .empty;
                for (0..shakedown.gen.intRange(c.source, usize, 0, 6)) |_| try value.appendSlice(a, pieces[shakedown.gen.intRange(c.source, usize, 0, pieces.len - 1)]);
                try values.append(a, value.items);
                try w.writeAll(between[shakedown.gen.intRange(c.source, usize, 0, between.len - 1)]);
                try w.print("\"k{d}\": ", .{n});
                try std.json.Stringify.encodeJsonString(value.items, .{}, w);
                if (n + 1 < count or shakedown.gen.boolean(c.source)) try w.writeByte(',');
                try w.writeAll(between[shakedown.gen.intRange(c.source, usize, 0, between.len - 1)]);
            }
            try w.writeByte('}');
            const text = out.written();
            errdefer std.debug.print("jsonc: {s}\n", .{text});
            const parsed = try jsonc.parse(a, a, text);
            try testing.expectEqual(count, parsed.object.count());
            for (values.items, 0..) |want, n| {
                const got = parsed.object.get(try a.print("k{d}", .{n})) orelse return error.TestUnexpectedResult;
                try testing.expectEqualStrings(want, got.string);
            }
        }
    };
    try shakedown.check(testing.allocator, {}, Any.body, .{});
}

test "fuzz: each lexer ends a piece it skips where the piece closes" {
    try shakedown.check(testing.allocator, {}, Skipped(.c, &.{ "/* a b */", "/**/", "// line\n" }).body, .{});
    try shakedown.check(testing.allocator, {}, Skipped(.rust, &.{ "/* a */", "/* outer /* inner */ still */", "// line\n" }).body, .{});
    try shakedown.check(testing.allocator, {}, Skipped(.java, &.{ "/* a */", "// line\n", "\"\"\"\nblock \"q\" \\\"\"\"\n text\n\"\"\"" }).body, .{});
    try shakedown.check(testing.allocator, {}, Skipped(.kotlin, &.{ "/* outer /* inner */ */", "\"\"\"\nraw\n\"\"\"" }).body, .{});
    try shakedown.check(testing.allocator, {}, Skipped(.nim, &.{ "#[ a ]#", "#[ outer #[ inner ]# still ]#", "##[ doc ]##", "# line\n" }).body, .{});
    try shakedown.check(testing.allocator, {}, Skipped(.python, &.{ "# line\n", "#\n" }).body, .{});
}

test "Rust recovery reads a word before an empty string" {
    var found = try f.imports(testing.allocator, .rust, "a \"\" b");
    defer found.deinit();
    try testing.expectEqual(0, found.items().len);
}
