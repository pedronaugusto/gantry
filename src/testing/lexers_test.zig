const lexer_module = @import("../lexer.zig");
const std = @import("std");
const g = @import("../gantry.zig");
const f = @import("support.zig");
const expect = std.testing.expect;
const eq = std.testing.expectEqualStrings;
fn check(language: g.Language, source: []const u8, want: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var parsed = try f.imports(std.testing.allocator, language, source);
    defer parsed.deinit();
    const specs = parsed.items();
    try std.testing.expectEqual(want.len, specs.len);
    for (specs, want) |spec, name| try eq(name, spec.name);
}
test "Zig comments strings characters multiline strings and whitespace" {
    try check(.zig,
        \\// @import("fake.zig")
        \\const text = "@import(\"fake.zig\")";
        \\const character = '"';
        \\const multi =
        \\    \\@import("fake.zig")
        \\;
        \\const real = @import /* invalid Zig comment: no such syntax */ ("bad.zig");
        \\const a = @import (
        \\    "a.zig"
        \\);
        \\const b = @import("b\x2ezig");
    , &.{ "a.zig", "b.zig" });
}
test "Zig member references direct bound typed and multiline with no comments or strings" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var parsed = try f.imports(std.testing.allocator, .zig,
        \\const p: type = @import("proto");
        \\const m = p
        \\    .mirror;
        \\const x = @import("proto").mirror;
        \\// p.mirror
        \\const s = "p.mirror";
        \\const y = other.p.mirror;
    );
    defer parsed.deinit();
    const specs = parsed.items();
    var members: usize = 0;
    for (specs) |s| if (s.member) |m| {
        try eq("mirror", m);
        members += 1;
    };
    try std.testing.expectEqual(2, members);
}
test "C include directives angle headers comments strings raw strings" {
    try check(.c,
        \\/* #include "bad.h" */
        \\const char *s = "#include \"bad.h\"";
        \\auto raw = R"end(
        \\#include "bad.h"
        \\)end";
        \\// #include "bad.h"
        \\ # include "local.h"
        \\#include <lib/other.h>
        \\#import "Model.h"
        \\#import <Foundation/Foundation.h>
        \\#important "bad.h"
        \\#include MACRO
        \\a #include "bad.h"
    , &.{ "local.h", "lib/other.h", "Model.h", "Foundation/Foundation.h" });
}
test "JS and TS imports reexports require dynamic import and comments" {
    try check(.javascript,
        \\// import 'bad';
        \\/* require('bad') */
        \\const s = "import 'bad'";
        \\const t = `require('bad')`;
        \\const r = /import['"]bad['"]/;
        \\import './side';
        \\import type { Thing } from "./types";
        \\export { x } from './x';
        \\export * from './all';
        \\const a = require (
        \\ './cjs'
        \\);
        \\const b = import('./dyn', { with: { type: 'json' } });
        \\import(variable);
        \\object.require('./bad');
        \\const c = require('./es\x63');
    , &.{ "./side", "./types", "./x", "./all", "./cjs", "./dyn", "./esc" });
}
test "imports after a spread, a ternary, a range or an ellipsis are no members" {
    try check(.javascript,
        \\module.exports = prod ? require('./prod') : require('./dev');
        \\const lazy = prod ? import('./a') : import('./b');
        \\const all = { ...require('./base'), x: y ?? require('./x') };
        \\o.require('./bad'); o?.require('./bad'); o . require('./bad');
    , &.{ "./prod", "./dev", "./a", "./b", "./base", "./x" });
    try check(.python,
        \\def stub(): ...
        \\importlib.import_module("a")
        \\(other.
        \\    __import__("bad"))
    , &.{"a"});
    try check(.rust,
        \\let c = Config { id: 1, ..iced::Settings::default() };
        \\for i in 0..limits::MAX { i.bad::<u8>(); }
    , &.{ "iced", "limits" });
}
test "Python absolute relative aliased and parenthesized imports ignore docstrings" {
    try check(.python,
        \\# import bad
        \\s = "import bad"
        \\doc = '''
        \\from bad import broken
        \\'''
        \\import a.b as ab, c
        \\from . import helper
        \\from ..pkg import (
        \\    x as other,
        \\    y,
        \\)
        \\from root import *
    , &.{ "a.b", "c", ".", ".helper", "..pkg", "..pkg.x", "..pkg.y", "root" });
}
test "Python semicolons conditional imports escaped and raw triple docstrings" {
    try check(.python,
        \\r''' import fake '''
        \\if True: import a; import b as other
        \\from pkg import a, \
        \\ b
    , &.{ "a", "b", "pkg", "pkg.a", "pkg.b" });
}
test "Nim imports groups prefixes strings and pragmas ignore comments strings and characters" {
    try check(.nim,
        \\# import bad
        \\#[ import bad
        \\   #[ nested ]# import bad
        \\]#
        \\##[ import bad ]##
        \\let s = "import bad"
        \\let r = r"C:\import\" & "x"
        \\let t = """
        \\import bad"""
        \\let q = '"'
        \\let n = 1'i8
        \\import std/[os,
        \\  strutils], ../lib/a as b, c {.all.}
        \\import std / times
        \\from pkg/d {.all.} as dd import nil
        \\import n.o as p, .. / q / [r as s, t]
        \\import "."/[l,
        \\  m,
        \\]
        \\include "e/f", ./g
        \\import h except i, j
        \\when defined(x): import k
        \\proc p() {.importc: "import".}
        \\obj.import
    , &.{ "std/os", "std/strutils", "../lib/a", "c", "std/times", "pkg/d", "n/o", "../q/r", "../q/t", "./l", "./m", "e/f", "./g", "h", "k" });
}
test "Java package and imports ignore comments strings text blocks characters and members" {
    var parsed = try f.imports(std.testing.allocator, .java,
        \\// import bad.One;
        \\/* import bad.Two; */
        \\package com.acme
        \\  .app;
        \\import java.util.List;
        \\import static java.util.Map.entry;
        \\import com.acme.model.*;
        \\import static com.acme.Util.*;
        \\class A {
        \\  String s = "import bad.Three;";
        \\  String t = """
        \\    import bad.Four;
        \\    \"""; import bad.Five;
        \\    """;
        \\  char q = '"';
        \\  void m() { obj.import(); }
        \\}
        \\import after.Body;
    );
    defer parsed.deinit();
    const specs = parsed.items();
    try std.testing.expectEqual(5, specs.len);
    for (specs, [_][]const u8{ "java.util.List", "java.util.Map.entry", "com.acme.model.*", "com.acme.Util.*", "after.Body" }) |spec, name| try eq(name, spec.name);
    try expect(specs[1].form == .java_static and !specs[1].star);
    try expect(specs[2].form == .literal and specs[2].star);
    try expect(specs[3].form == .java_static and specs[3].star);
}
test "Groovy and Kotlin interpolation keeps nested braces and strings inside one template" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const groovy = try lexer_module.lex(.groovy, arena.allocator(), "x \"${ f { a } + \"y\" }\" 'z' \"$w\" \"plain\"");
    try std.testing.expectEqual(5, groovy.len);
    try expect(groovy[1].kind == .template and groovy[3].kind == .template);
    try expect(groovy[2].kind == .string and groovy[4].kind == .string);
    const kotlin = try lexer_module.lex(.kotlin, arena.allocator(), "/* a /* b */ c */ `if` 'q' \"${'$'}{v}\" \"\"\"raw $x\"\"\" \"plain\"");
    try std.testing.expectEqual(3, kotlin.len);
    try expect(kotlin[0].kind == .word and kotlin[1].kind == .template and kotlin[2].kind == .string);
}
test "compaction drops newlines in place without copying the stream" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const tokens = try lexer_module.lex(.go, arena.allocator(), "package a\n\nimport \"b\"\n");
    try std.testing.expectEqual(7, tokens.len);
    const compact = lexer_module.compact(tokens);
    try std.testing.expectEqual(tokens.ptr, compact.ptr);
    try std.testing.expectEqual(4, compact.len);
    for (compact, [_][]const u8{ "package", "a", "import", "b" }) |token, text| try eq(text, token.text);
}
test "Go aliased dot blank block raw imports ignore comments and raw text" {
    try check(.go,
        \\package main
        \\// import "bad"
        \\/* import "bad" */
        \\var text = `import "bad"`
        \\import alias "example.com/x/a"
        \\import (
        \\ . "example.com/x/b"
        \\ _ `example.com/x/c`
        \\ "fmt"
        \\)
    , &.{ "example.com/x/a", "example.com/x/b", "example.com/x/c", "fmt" });
}
test "Rust mod use trees nested comments raw strings and lifetimes" {
    try check(.rust,
        \\/* mod bad; /* use crate::bad; */ */
        \\let s = r###"mod bad; use crate::bad;"###;
        \\let c = 'x';
        \\fn f<'a>(x: &'a str) {}
        \\pub(crate) mod net;
        \\use crate::util::Thing;
        \\use super::shared;
        \\use self::local;
        \\use crate::{alpha, beta::{one, two}, gamma};
        \\mod inline { }
        \\use external::Thing;
    , &.{ "net", "crate::util::Thing", "super::shared", "self::local", "crate::alpha", "crate::beta::one", "crate::beta::two", "crate::gamma", "external::Thing" });
}
test "a script's first line for the system hides nothing after it" {
    try check(.rust, "#!/usr/bin/env rust-script\nmod util;\nfn main() { let a = [1]; }", &.{"util"});
    try check(.rust, "#![allow(dead_code)]\nmod util;", &.{"util"});
    try check(.rust, "macro_rules! m { () => { # ! } }\nmod util;\nfn main() { let a = [1]; }", &.{"util"});
    try check(.javascript, "#!/usr/bin/env -S node '\nimport a from './a.js';", &.{"./a.js"});
    try check(.javascript, "#!node\r\nimport a from './a.js';", &.{"./a.js"});
}
test "a Rust raw identifier is the name after its r#, never a keyword" {
    try check(.rust,
        \\mod r#type;
        \\use r#type::T;
        \\use r#async::r#fn;
        \\fn f() { let r#mod = 1; let r#use = r#mod; r#use; r#mod; }
    , &.{ "type", "type::T", "async::fn" });
}
test "unterminated strings and comments do not invent imports" {
    for ([_]g.Language{ .zig, .c, .javascript, .python, .go, .rust }) |language| {
        try check(language, "\" unterminated @import(\"bad\")", &.{});
    }
    try check(.rust, "/* mod bad;", &.{});
}
test "ordinary escapes decode unicode and reject malformed paths" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const decode = lexer_module.decode;
    try eq("xé", try decode(arena.allocator(), "x\\u00e9"));
    try std.testing.expectError(error.InvalidEscape, decode(arena.allocator(), "\\uD800"));
    try std.testing.expectError(error.InvalidEscape, decode(arena.allocator(), "\\x"));
}

test "JS regex after control flow and nested template expressions" {
    try check(.javascript,
        \\if (ok) /require('bad')/.test(s);
        \\while (ok) /import('bad')/.test(s);
        \\const t = `import('bad') ${import('./yes')} ${`raw ${require('./nested')}`}`;
    , &.{ "./yes", "./nested" });
}

test "a JS regex starts wherever an operand does, and nowhere a division can" {
    try check(.javascript,
        \\const escapes = [/`/g, /"/];
        \\const quoted = s => /`/.test(s);
        \\const spelled = '^' + /`/.source;
        \\require('./after');
    , &.{"./after"});
    try check(.javascript,
        \\let n = 4; n++ / 2; require('./a'); n-- / 2; require('./b');
        \\const m = `4` / 2; require('./c'); const k = list[0] / 2; require('./d');
        \\const view = <p>text</p>; require('./e');
        \\const tag = <A x={1} />; require('./f');
    , &.{ "./a", "./b", "./c", "./d", "./e", "./f" });
}

test "prefixed C++ and Rust byte raw strings keep embedded syntax inert" {
    try check(.c,
        \\auto s = u8R"tag("quote"
        \\#include "fake.h"
        \\)tag";
        \\auto w = LR"("more"
        \\#include "fake.h"
        \\)";
        \\#include "real.h"
    , &.{"real.h"});
    try check(.rust,
        \\let s = br##""quoted" mod fake; use crate::fake;"##;
        \\mod real;
    , &.{"real"});
}
test "C directives survive continued lines and multiline comments" {
    try check(.c,
        \\int a; /* comment
        \\*/ # include \
        \\ "real.h"
    , &.{"real.h"});
}
test "a backslash continues a line that ends in CR LF as one that ends in LF" {
    for ([_][]const u8{ "\n", "\r\n" }) |ending| {
        inline for (.{
            .{ .python, "from a.b \\|    import c|from d import e, \\|    f|s = 'x\\|import no'|", &[_][]const u8{ "a.b", "a.b.c", "d", "d.e", "d.f" } },
            .{ .c, "#include \\| \"real.h\"|const char *s = \"a\\|#include \\\"fake.h\\\"\";|#include \"last.h\"|", &[_][]const u8{ "real.h", "last.h" } },
            .{ .javascript, "import './a\\|b.js';|", &[_][]const u8{"./ab.js"} },
        }) |case| {
            const source = try std.mem.replaceOwned(u8, std.testing.allocator, case[1], "|", ending);
            defer std.testing.allocator.free(source);
            try check(case[0], source, case[2]);
        }
    }
}
test "owned raw imports outlive the source and clean up on allocation failure" {
    const source = try std.testing.allocator.dupe(u8, "const p = @import(\"proto\"); const m = p.mirror;");
    var parsed = try f.imports(std.testing.allocator, .zig, source);
    defer parsed.deinit();
    std.testing.allocator.free(source);
    try eq("proto", parsed.items()[0].name);
    const S = struct {
        fn run(a: std.mem.Allocator) !void {
            var result = try f.imports(a, .zig, "const p = @import(\"proto\"); const m = p.mirror;");
            defer result.deinit();
        }
    };
    try f.checkAllAllocationFailures(S.run, .{});
}

test "JS escapes retain Unicode characters and identity escapes in specifiers" {
    try check(.javascript,
        \\import './\xE9';
        \\import './\u{1f600}';
        \\import './\uD83D\uDE00';
        \\require('./\q');
    , &.{ "./é", "./😀", "./😀", "./q" });
}

test "lexing returns only its tokens to a caller's allocator" {
    // Found by the JavaScript fuzz property: the call and template stacks
    // were left for an arena to reclaim.
    const tokens = try lexer_module.lex(.javascript, std.testing.allocator, "if (f(`a${ g({}) }`)) /x/.test(y);");
    std.testing.allocator.free(tokens);
}
test "an unclosed quote ends at its line where literals cannot span lines" {
    try check(.javascript, "const A = () => <p>Don't</p>;\nconst B = lazy(() => import('./B.jsx'));\n", &.{"./B.jsx"});
    try check(.c, "#include \"b.h\"\n#if 0\nthis won't build\n#endif\n#include \"c.h\"\n", &.{ "b.h", "c.h" });
    try check(.c, "#include \"b.h\"\n#error \"it's broken\n#include \"c.h\"\n", &.{ "b.h", "c.h" });
    try check(.zig, "const c = 'x;\nconst d = @import(\"d.zig\");\n", &.{"d.zig"});
    try check(.python, "s = 'it\nimport os\n", &.{"os"});
    try check(.go, "package a\nvar r = 'x\nimport \"fmt\"\n", &.{"fmt"});
    // A Rust string and a backquoted Go string do span lines.
    try check(.rust, "let s = \"a\nmod fake;\n\";\nmod real;\n", &.{"real"});
    try check(.go, "package a\nvar s = `a\nimport \"fake\"\n`\n", &.{});
    // A backslash before the newline continues the literal.
    try check(.c, "const char *s = \"a\\\n#include \\\"fake.h\\\"\";\n#include \"real.h\"\n", &.{"real.h"});
}
