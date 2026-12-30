# gantry

gantry recovers file dependencies from caller-selected source files, Markdown links and
asset paths in Zig. It returns a graph with directory aggregation, layers, cycle
witnesses and checks against caller-defined boundaries.

## Install

Requires Zig 0.17.1. Fetch with
`zig fetch --save "git+https://github.com/pedronaugusto/gantry#v0.7.0"`, then obtain the
`gantry` module through `b.dependency` and add it to your executable's imports. Forward
your target and optimize settings.

gantry reads every language itself, and takes no build option that changes what a consumer
compiles. `gantry.imports` reads one buffer as its `Syntax` says: `.{ .language = l }`, or
`.{ .frontend = f }` by a reader of your own.

### The program

`gantry` checks a project in any language it reads. `zig build -Doptimize=ReleaseFast --prefix ~/.local`
in a clone installs it as `~/.local/bin/gantry`. Write the rules in `gantry.toml` at the
project's root and run `gantry` there:

```toml
[files]
exclude = ["vendor"]

[[ordered]]
name = "layers"
because = "core ships alone"
layers = [
  { name = "core", patterns = ["src/core/**"] },
  { name = "app", patterns = ["src/app/**", "src/main.py"] },
]

[[independent]]
name = "features"
groups = ["src/features/*"]

[[cycles]]
name = "no cycles"
severity = "warning"

[[allowed]]
rule = "features"
from = "src/features/cart/price.py"
because = "until prices have a module of their own"
```

```text
src/core/log.py:3:1: error: src/core/log.py -> src/app/main.py goes up a layer [layers]
    core ships alone
```

Each list of `gantry.rules.Rules` is a table array of its name, with the same fields, and
`[scan]` holds the fields of `gantry.Options` a file can give. `[files]` has `include`,
`exclude` and `max_bytes`. The files are those under `gantry.toml`'s directory that no
`.gitignore` there leaves out. A mistake is reported with its line and what may stand there:

```text
gantry.toml:18:12: cycles[0].severity: no such value; here stands one of note, warning, error
```

It exits with 0 when no `error` was found, 1 when one was, and 2 when the check could not be
made. `--format` writes `text`, `markdown`, `json`, `sarif`, `dot` or `mermaid`; `--around`,
`--steps`, `--depth` and `--cluster` choose what a drawing shows, and `gantry --help` lists
them all. A build runs it with `@import("gantry").program(dependency)`.

## Stability

gantry is 0.x and tracks Zig 0.17.x. A breaking change comes only in a minor release
(0.3 to 0.4), with a CHANGELOG entry saying what changed and what to write instead; a
patch release never breaks.

## Usage

[examples/usage.zig](examples/usage.zig) supplies `Files.read` from an in-memory file store.
Its reader callback is `read(context, scratch, io, path) E!?[]const u8`; `gantry.DirReader`
reads from an open directory.

<!-- BEGIN GENERATED zig build docs -- usage -->
```zig
const gantry = @import("gantry");

const paths = &.{ "src/main.zig", "src/store.zig", "src/model.zig" };
var graph = try gantry.scan(gpa, io, paths, Files{}, Files.read, .{});
defer graph.deinit();

for (graph.edges()) |edge| {
    std.log.info("{s} -> {s} ({d})", .{ edge.from, edge.to, edge.count.raw() });
}
var analysis = try graph.analyze(gpa);
defer analysis.deinit();
for (analysis.layers()) |layer| {
    std.log.info("{s}: depth {d}", .{ layer.path, layer.depth });
}

// A file the scan could not read as its format is a record, not an error.
for (graph.invalid()) |file| {
    std.log.info("{s}: {s}", .{ file.path, @errorName(file.cause) });
}

var findings = try graph.check(gpa, .{
    .nothing_imports = &.{.{ .name = "entry files", .to = "**/main.zig" }},
    .cycles = &.{.{ .name = "no cycles" }},
});
defer findings.deinit();
for (findings.items()) |finding| std.log.info("{s}: {s}", .{ finding.rule, @tagName(finding.reason) });
```
<!-- END GENERATED -->

A failed scan says where it failed through `Options.diagnostics`:

<!-- BEGIN GENERATED zig build docs -- diagnostic -->
```zig
const gantry = @import("gantry");

var diagnostic = gantry.Diagnostics.init(gpa);
defer diagnostic.deinit();
return gantry.scan(gpa, io, paths, Files{}, Files.read, .{ .diagnostics = &diagnostic }) catch |cause| {
    if (diagnostic.failure) |failure| {
        std.log.info("{s}: {s}: {s}", .{
            failure.path orelse "<scan>",
            @tagName(failure.phase),
            @errorName(failure.cause),
        });
    }
    return cause;
};
```
<!-- END GENERATED -->

## Design

See [design invariants](docs/design.md) for storage and indexing contracts.

The library uses `std` and three runtime dependencies: sweep for glob matching, aegis for
its domain types and file reads, and xenoglyph for the case folding of Markdown labels.
The program adds ensign for its command line and strand for `gantry.toml`: lazy
dependencies, which a project that uses the library does not fetch.
Every public function returns a named error set. A call
that can block takes an `std.Io`: `scan` passes its `io` to the reader, and `walk` lists
a directory with it; nothing gantry returns keeps one. Scan scratch storage is released
between files; reader bytes need to survive processing until the next read. Graph,
analysis, import and path
results retain their allocator and own their storage. Move these handles and call
`deinit` once; their slices last until release. Analysis and aggregation results are
independent of the original graph. `check` returns an owned `Findings` whose `items()`
point into the graph's edges, references, tokens and declarations and borrow rule names,
required-path strings and allowances; keep those alive until `deinit`, which also frees the chains
of transitive findings.

Preprocessing copies names directly into returned references; recovery records stay in the scan workspace, and file scratch is released after each file.

Paths are relative to one logical root and use `/` on every host. Normalization resolves
`.` and `..` within that root, merges duplicate paths and refuses absolute paths, a
drive (a letter and `:` starting the path), backslashes, NUL and traversal above the root;
a colon elsewhere is an ordinary byte. `walk` skips a name normalization refuses. Comparisons are byte and case
exact. The reader receives normalized paths; it should return stable contents throughout
a scan because resolution can read a file more than once.

A null reader result records the path in `graph.unread()`. A selected file whose bytes
are not valid for the format it is read as (a manifest or config that does not parse, a
literal with an undefined escape, a Go `//go:build` line that is not a constraint), or
that passes a limit (a source or Markdown file whose lists name far more than it holds, a
`build.zig.zon` nested more than 128 deep), is a record in `graph.invalid()`, with its
path, phase and `FileError` cause, and gives the
scan nothing from that phase: a Go file with a bad constraint is in no package, a broken
config is as if absent, and the scan goes on. A caller that wants such a scan to fail
checks that list. A scan fails, with no partial graph, only with a `ScanError` (a selected
path normalization refuses, `strict_imports` and an unsupported construct, a count
overflow, memory) or one of the reader's own errors. `Options.diagnostics` additionally
retains the failed path, phase, optional byte offset and original cause in a
caller-owned `Diagnostics`. Reporting preserves the cause even if copying the path
fails. A leading UTF-8 byte order mark is no part of a file.

## API

### Recovery

Import recovery uses byte lexers for C/C++, JavaScript/TypeScript, Python, Go, Rust, Nim
and Java, and std's own tokenizer for Zig. A frontend (`gantry.frontend`) listed in
`Options.frontends` reads its language in gantry's place: it yields a file's references, test
contexts and liveness; resolution stays in the core and within selected files. Zig named modules and C include roots are
caller inputs; JS/TS aliases come from selected local configs; Python initializer and
literal star-reexport handling are selectable; Go uses selected module/workspace routing
and optional target constraints. Rust resolves file modules and crate-relative use paths
without macro expansion; a `crate::` or `super::` path to an item leads to the file of the
module that holds it, the crate's `lib.rs` or `main.rs` or the parent's. A package's
`build.rs` and the files of its `tests`, `benches`, `examples` and `src/bin` are crates of
their own, as Cargo finds them, whose modules lie beside the file. A `use` path rooted at a
file module the current module declares (`mod util; use util::Thing;`) resolves to it, as
rustc's 2018 paths do; beside an `extern crate` of that name it gives no edge, since rustc rejects both. A path rooted at a
crate's name is an unresolved reference: each `use serde::X` and `extern crate libc`, and in
code or an attribute (`serde_json::to_string`) the first of each crate and kind in the file,
unless a `use`, module or alias of the file brought the name in or it is a primitive type's.
A `use` path rooted at a name another `use` of its module binds (`use std::io; use
io::Read;`) is that one's, and no reference of its own.

Rust test classification propagates through file modules; owned recovered operands let it share each available source read with import resolution.

Go workspace routing keeps local module edges, and recorded build constraints let caller targets select files; constraint parsing and imports share a source read and token stream.

Python literal `__all__` reexports retain selected implementation edges; owned recovered operands let export indexing and imports share a source read and token stream.

C includes and Objective-C's `#import` resolve beside the importing file, then on the
caller's include roots in order. A macro operand and `#include_next`, which depends on the
root that found the importing file, are unsupported.

Nim `import`, `include` and `from` modules resolve as the compiler finds them: beside the
importing file, then on the literal `--path` entries of selected `nim.cfg`, `config.nims`
and project configs above it, nearest and latest first. `std/` names stay with the standard
library and `pkg/` names use only search paths. Every `when` branch counts, and a path with
a `$` substitution is not read.

Java imports resolve through the `package` each selected file declares, wherever the file
sits: `a.b.C` is `C.java` in package `a.b`, a nested or static member falls back to its
enclosing type's file, and `a.b.*` is an edge to every file of the package. That
over-approximates: the importer uses only some of those types, and only symbol-level
dependencies could narrow it. A type that several selected files declare resolves to each
of them. Types of the importer's own package and
fully qualified names need no import, so they give no edge. Sources are read once for
their package and imports. `Class.forName` and `loadClass` calls are unsupported.

`graph.references()` keeps import spellings, offsets, kinds and resolution status, and
marks `dead` a Zig import in code no build analyses (see below).
Detectable unsupported constructs appear in `graph.unsupported()` without guessed edges.
`strict_imports` refuses the first such construct with `UnsupportedImport`, even when
import edges are disabled. An unresolved supported literal is a reference, not an
unsupported construct. Loader aliases, generated imports and other runtime semantics can
remain undetected.

Import, type-only, dynamic and test edges are enabled by default; links and assets
require explicit kind selection. A TypeScript `import type`, `export type`, braces whose
every name is marked `type`, and `typeof import("x")` or `import("x").T` in a type give
`type_only` edges; any other `import("x")` call gives a `dynamic` edge. A Python import
under `if TYPE_CHECKING:` (or `if name.TYPE_CHECKING:`), nested blocks included, is
`type_only`; the `else` branch runs and stays `import`.
`importlib.import_module` and `__import__` with literal names give `dynamic` edges, a
relative name resolving against `import_module`'s literal package; other arguments are
unsupported. A test file's import is a `test` edge whatever its form. A test file is one
by its language's convention (Go `_test.go`; Python `test_*.py` and `*_test.py`; JS/TS
`*.test.*`, `*.spec.*` and `__tests__/`; Nim's `tests/` layout; Java test source sets;
Rust modules under `cfg(test)`) or one `Options.test_paths` names, in the pattern dialect
of layer rules. Zig has no convention, so its callers name theirs (`src/testing/**`). A
test path, named module `from` or token sweep refuses fails the scan with
`error.InvalidPattern`.

In Zig an import is also `test` inside a `test` declaration, in the taken branch of
`if (builtin.is_test)`, and in a container-level declaration only tests reach. Zig
analyses lazily from `pub`, `export` and `comptime` declarations, fields and `main`, and
forbids a local that shadows a container-level name, so a name in code is that
declaration; `x.name(`, `Self.name` (with `Self = @This()`), decl and enum literals
(`return .default;`, `x = .empty`, but not a field initialiser `.{ .name = v }`) and
`@field(Self, "name")` count too, so a doubtful case is live. `is_test` counts on
`@import("builtin")` or a container-level `const` bound to it, never on another value. An
import nothing reaches stays `import` and is `dead` on its reference: no build compiles it.

An edge's kind follows its importer, so a production file that imports a test file gives
an `import` edge a rule can forbid. The target decides too only where an import names more
than the file: a Go or Java package import, whose test files a non-test build leaves out,
and a Rust `mod` of a `cfg(test)` file. `kindsOf(path)` says which kinds a scan reads from a file, by its name. Markdown recovery handles inline relative links, CommonMark's reference links (a
definition and the full, collapsed and shortcut references to it) and one-line wiki links
while excluding fenced code and comments. Asset recovery matches path tokens in supported text
files. Manifest declarations from `build.zig.zon`, `package.json`, `Cargo.toml`,
`go.mod`, `pyproject.toml`, `pom.xml`, `build.gradle`, `build.gradle.kts`
(`manifests.names`) and `.nimble` files (`manifests.extensions`) remain separate from file
edges. A Maven `${property}` resolves through the same file's literal properties and
project coordinates, and an `<optional>` dependency is optional unless its scope is `test`. Gradle declarations are read when literal. A declaration a reader
cannot read, such as a Gradle version catalog entry, an interpolated coordinate, a
`requires` with a computed argument or a Maven dependency whose properties expand far past
the file's length, declares nothing and appears in `graph.unsupported()`.
A declaration's `scope()` is runtime, development, optional, build, override or workspace, read from its
manifest's own groups; a `go.mod` requirement marked `// indirect` is in group
`indirect`. A `build.zig.zon` declares the packages of its `.dependencies` and of the
lists bay reads, `.dev_dependencies`, `.tools` and `.overrides` (`manifests.zon_lists`): a
declaration's `group` is its list. Those of the second and third are development; an
override is no dependency but the root's word on which copy of a package is built, its
scope `override`, and no dependency rule counts it. Nor does one count Cargo's
`[workspace.dependencies]`, scope `workspace`, which members inherit from. Zig passes over bay's lists, so one of
another shape is unsupported and the rest of the manifest is read; a field gantry does
not read is held to its syntax alone, as Zig holds it. A
declaration's `origin` is registry, local, remote or workspace, taken from
the key or form that named its `source` (a ZON `.path` is local however it is written),
and `revision()` is a pin the remote source spells in its own text. The TOML and Go
declaration readers do not validate their entire formats.


### Graphs and rules

Edges point from an importer to its dependency. `Edge.count` is a `ReferenceCount`: use `.fromRaw(n)` to construct it, `.raw()` to print it, and checked `.add` to combine counts. Diagnostic failure and invalid-file offsets use `ByteOffset`, distinct from occurrence counts.
Construction sorts and coalesces them; caller edges go through `Graph.fromEdges`.
Aggregation keeps self edges within directories. Analysis collapses strongly connected
components for layer calculation; depth is the longest path from a root, and each
component that holds a cycle gives its shortest one as a closed path. An isolated file has depth zero.

An analysis also answers queries over the graph it was made from: `direct(path,
direction)` lists what a file depends on or what depends on it, `reach(starts,
direction)` everything a chain of one edge or more leads to or from, `affected(changed)`
the changed files and everything that depends on one of them (a path the analysis does
not hold, such as a deleted file, is skipped), and `chain(from, to)` the shortest chain
between two files. Results are path-ordered slices the caller frees; their paths belong to
the analysis. A query holds one mark and one queue entry per node, whatever the closure.
To follow some edge kinds only, analyse a graph of those edges (`Analysis.init`).

`coupling()` gives each node's distinct dependents (`fan_in`, Ca) and dependencies
(`fan_out`, Ce), with `instability()` Ce / (Ca + Ce), 0 for a node with neither.
`directoryCoupling()` does the same for every directory above a node: a dependency
counts for each directory holding one end and not the other. Edges of several kinds between two files are one dependency.

Rules restrict ordered layers, source/target patterns, groups, cycles, raw references and
required paths. Each takes `because`, why it is there, and `severity`: `.@"error"` unless
it says `.warning` or `.note`. A finding carries both, and `location()` gives its file and,
for an import, a name or a token, the line and byte column.

An allowance (`Rules.allowed`) takes edges from the rule it names. One that takes none is
itself reported, as `stale`, so what a project exempts can only shrink:

<!-- BEGIN GENERATED zig build docs -- rules -->
```zig
var findings = try graph.check(gpa, .{
    .ordered = &.{.{ .name = "layers", .because = "core ships alone", .layers = &.{
        .{ .name = "core", .patterns = &.{"src/core/**"} },
        .{ .name = "app", .patterns = &.{"src/app/**"} },
    } }},
    .independent = &.{.{ .name = "features", .groups = &.{"src/features/*"} }},
    .cycles = &.{.{ .name = "no cycles", .kind = .import, .severity = .warning }},
    .allowed = &.{.{ .rule = "layers", .from = "src/core/log.zig", .to = "src/app/config.zig", .because = "until config moves" }},
});
defer findings.deinit();
```
<!-- END GENERATED -->

Path patterns are git's, read by
[sweep](https://github.com/pedronaugusto/sweep): `*`, `?` and brackets stay within a
component, `**` standing as a whole component spans zero or more of them, so `a/**` is
what lies under `a` and not `a` itself, `**` inside a component (`a**`) is `*`, and `\`
escapes. A pattern matches the whole path from the graph's root: `build.zig` is that file
of the root alone, and `**/build.zig` one at any depth. `rules.matches(pattern, path)` says
whether one pattern matches, returning `error.InvalidPattern` or `error.PatternTooLong`
for malformed patterns. For repeated matches, use `rules.Globs` with an arena: `try globs.get(.path, pattern)`
returns a compiled `rules.Pattern`; `try globs.list(.path, patterns)` and `rules.anyOf` match a set.
Gantry owns the dialect, so callers need no direct sweep dependency. A check compiles each pattern once, and one sweep refuses
(an unclosed `[`, a trailing `\`) fails it with `error.InvalidPattern`, whatever the
graph holds. Every matching restriction reports in rule order. These rules operate on
the recovered graph.

With `covers = "src/**"` an ordered rule also reports each file there that no layer names
(`unlayered`), so a new directory cannot slip past the layers.

An independent rule keeps groups of files apart: with `src/features/*` in `groups`, what is
under `src/features/cart/` and the file `src/features/cart.zig` are one group, and may not
import those of `src/features/orders`. A file in no group is free either way. `transitive`
restricts chains through such files too.

A cycle rule reports, for each set of files that reach each other over edges of its `kind`,
the shortest cycle through one of its `files`, closed, in `chain`.

A `transitive` forbidden rule restricts chains of any length: each file matching
`from` from which edges lead, through any files, to a file matching `to` reports the
shortest such chain in `chain`, from that file to the first target it meets, choosing
the first path at each position among chains of that length. An allowance for the rule
takes its edges out of the chains, so `.{ .rule = "ui to db", .kind = .type_only }` lets
type-only chains through. In transitive ordered layers a file no layer names has no layer, chains pass through it, and each layered
file reports the shortest chain through unlayered files to each higher layer it reaches.

A dependency rule joins each import to the manifests that govern its file:
those of its ecosystem in the nearest directory at or above it (`package.json`,
`pyproject.toml`, `Cargo.toml`, `go.mod`, `build.zig.zon`, a `.nimble`, `pom.xml`,
`build.gradle`). An import names its package by the ecosystem's own rule: an npm name or
`@scope/name`, a Python top-level module (case and `-_.` runs aside, as PEP 503 compares),
a Rust crate (`-` as `_`), the longest Go module path that holds it, a Zig module, a Nim
package (after `pkg/`), and for Java the declarations whose group holds the import's
package. The language's own modules are no packages: Node builtins and `node:` names,
Python's standard library, Rust's `std`, `core`, `alloc`, `proc_macro` and `test`, Go
paths with no dot in their first element, Zig's `std`, `builtin` and `root`, Nim's
standard modules and `std/`, and the JDK's packages. Findings are `undeclared` imports,
with the reference, the package and the manifest, once per file and package (an import
that resolves to a selected file is never undeclared, but it does use its declaration, as a
Go `replace` or a Zig path module does; nor is an import of the manifest's own package,
as a crate's integration tests import its library), and
`unused` declarations of the rule's scopes (runtime by default), with the declaration,
for manifests that govern a source file the rule covers. A Go `indirect` requirement,
Nimble's `nim` and a Gradle or Maven workspace project are never unused. An import whose
package goes by another name, such as Python's `yaml` from `PyYAML` or Java's
`com.google.common` from Guava, needs a `names` entry; `ignore` takes package names.
A manifest in `graph.unread()` or `graph.invalid()` still governs its files, and what it
declares is unknown: the rule reports none of their imports.
The graph must be scanned with manifests (`error.UnscannedManifests` otherwise).

A reachable rule names entry files by pattern and reports every file matching `files`
that no chain from an entry reaches (`unreached`); a file with no edges
at all is unreached unless it is an entry. `kind` restricts the edges chains follow.

A must-import rule reports each file of `from` that imports no file `to` matches and names
none of the raw `targets`; `transitive` lets a chain do. A limit rule counts the distinct
files that import a file and those it imports:

<!-- BEGIN GENERATED zig build docs -- counts -->
```zig
.must_import = &.{.{ .name = "commands log", .from = "src/commands/*.zig", .to = &.{"src/log.zig"} }},
.limits = &.{.{ .name = "shared is shared", .files = "src/shared/**", .min_dependents = 2 }},
```
<!-- END GENERATED -->

A token rule names identifiers, or string literals' values after their escapes, that
only its owners' files may spell: `.{ .name = "console", .tokens = &.{ "CreateFileW",
"WriteConsoleW" }, .owners = &.{"src/os/**"} }`. `*` in a token matches any bytes and `?`
one byte; every other byte, brackets and `\` included, matches itself
(`rules.matchesToken`, returning pattern errors). A rule may also name `sequences`, each
an array of adjacent code token patterns: `.sequences = &.{ &.{ ".", "sync", "(" },
&.{ "io", ".", "async", "(" } }`. Whitespace and comments between tokens are ignored;
strings cannot become code, quoted Zig identifiers are decoded as names, and each wildcard
matches just one token. Zig operators remain whole: `=` never matches part of `==`. Sequence evidence
is joined with spaces and points to the first token. Pass the same rules
in `Options.tokens` and `Rules.tokens`: the scan records their occurrences from the token
streams it lexes for imports (`graph.tokens()`, with path, line and byte column), and
`check` reports those outside the owners, or `error.UnscannedToken` for a rule the scan
did not record. A Go backquoted string and a Python `r''` one are compared as written, with
their backslashes. Comments, character literals, numbers, JavaScript templates, the raw
strings of C++, Rust and Nim, Zig's `\\` lines and triple-quoted strings never match. A Zig
`@"name"` is one identifier, at the offset of its `@`, and a Rust `r#name` is the identifier
`name`, at the offset of its `r`.


### Reports

`gantry.report` writes text for the tools that lay out, draw and annotate, to a
`*std.Io.Writer`. Output is the same for the same graph, options and findings.

| Call | Writes |
|---|---|
| `report.dot(gpa, w, graph, options)` | A Graphviz digraph |
| `report.mermaid(gpa, w, graph, options)` | A Mermaid flowchart with the same nodes, edges and clusters |
| `report.json(w, graph, findings)` | Nodes, edges and findings as one JSON object |
| `report.sarif(gpa, io, w, findings, context, read, options)` | A SARIF 2.1.0 log for GitHub code scanning and other SARIF readers |
| `report.text(w, findings)` | A line for each finding, as compilers write errors, with the rule's reason under it |
| `report.markdown(w, findings)` | A Markdown table of the findings, for a pull request or a job's summary |

Drawings list nodes in path order, then edges in the graph's order. `cluster` is
`.none`, `.directory` (nested boxes, nodes labelled with their last component) or
`.layer` (one box per `rules.Layer` in `layers`, a node in the first that matches it).
Edge kinds are styles: `import` solid, `type_only` dashed, `dynamic` dotted, `test` with a
hollow head, `link` and `asset` broken with their own heads; Mermaid labels every kind but
`import`. The findings in `options.findings` are drawn red: the nodes they name, their
edges and every edge along a chain. For directories as nodes, draw `graph.aggregate(depth)`,
and for one part of a graph `graph.neighbours(gpa, &.{"src/store.zig"}, 1)`: the files a
pattern matches with those within some edges of them, either way.
Mermaid refuses more than 500 edges by default.

Text and Markdown say the same of a finding:

```text
src/core/log.zig:3:16: error: src/core/log.zig -> src/app/config.zig goes up a layer [layers]
    core ships alone
```

A control character, a direction mark or a byte that is not UTF-8 in a path or name is
written as an escape there, and Markdown puts each in a code span.

JSON is `{"format": "gantry", "version": 1, "nodes", "edges", "findings"}`: each node
`{"path"}`, each edge `{"from", "to", "kind", "count"}` with `at` where its first import
is known, and each finding its `rule`, `reason` and `severity` with only the fields that
finding has (`because`, `edge`, `reference`, `token`, `path`, `dependency`, `package`,
`chain`, `measure`, `allowance`). Offsets and columns are bytes. `version` changes only when a
field changes meaning or goes away.

SARIF lists each rule name once as a rule id, with its reason as the description, and each
finding as a result of its severity at the file and line it is about, under `uri_prefix`.
SARIF counts columns in code points, so they are written only given a reader (`read` is
`scan`'s; pass `{}, null` for none), which reads each file with a finding in it once.

DOT quotes escape `"` and `\`, write a newline as `\n` and other control bytes and bytes
that are not UTF-8 as `\xNN`, so distinct paths stay distinct IDs. Mermaid nodes are numbered and labels use entity
codes. JSON writes a byte that is not UTF-8 as U+FFFD; SARIF URIs percent-encode
every byte outside the unreserved set and `/`.

`gantry` is one build module. `gantry.rules`, `gantry.manifests`, `gantry.path`,
`gantry.report`, `gantry.frontend` and `gantry.zig_build` are namespaces of it, and graphs,
analysis, scans and import recovery are named on the root.
The runtime dependencies are pinned by commit. The test and CI ones are in lists of
`build.zig.zon` that Zig passes over, so a project that depends on gantry fetches none.

## Scope

- The library does not discover a repository, apply gitignore rules or select files for the
  caller. The program reads the files under its configuration, less what `.gitignore` leaves out.
- It does not invoke a compiler, preprocess source or evaluate build scripts, macros, Nim
  `when` conditions or config substitutions.
- It does not construct symbol, call or runtime dependency graphs.
- It does not install packages, follow Maven parents or Gradle catalogs, or solve
  transitive external versions.
- It does not implement complete language, CommonMark, TOML or asset-format grammars.
- It does not lay out or render a graph.

<!-- performance: quiet pass -->

## Built with

[bay](https://github.com/pedronaugusto/bay) runs gantry's development; [preflight](https://github.com/pedronaugusto/preflight), one local and one hosted gate for
Zig packages, and [shakedown](https://github.com/pedronaugusto/shakedown), the test doubles, are dev dependencies through bay that a project depending on gantry never sees. The workspace is **tycho**, every coding agent in one folder (in development).

## Testing

`bay test` runs the suite and usage example in Debug by default. Fixtures cover
lexical exclusions, resolvers, manifests, diagnostics, strict imports and rules.
Generated graphs are checked against independent reachability, depth, closure,
shortest-chain, coupling and nearest-target calculations; allocation-failure tests check
cleanup, and a 50,000-file graph bounds a query's memory. Every lexer, every manifest and
config reader, and the package names dependency rules read from import spellings have a
shakedown `check` property (no panic or leak, only documented errors, output bounded
by the input, the same result twice): `bay test` runs their examples and then seeded
cases, and `bay test --fuzz` searches. `bay examples` runs the example
separately; `bay check` compiles the tests only. CI also runs `bay lint`.
Reports are compared with golden files in `src/testing/golden`, and each golden is
also checked as a document of its format by the tests themselves: DOT and Mermaid
against the syntax gantry writes, JSON against the documented shape, and SARIF
against the draft-04 keywords the 2.1.0 schema in `ci/sarif-schema-2.1.0.json` uses,
except `pattern`, which fails the check if a document reaches it. No tool outside Zig
is installed.

[CI](.github/workflows/ci.yml) runs the source checks, and the tests and example in Debug
on Ubuntu, macOS and Windows, for every change of code before it reaches main. `bay check-consumer`
builds a project that depends on gantry with nothing fetched.

Before a release the tests also run in ReleaseSafe on the three hosts, in ReleaseFast on
Ubuntu, and there as `bay hardened`: safety on and `std.testing.allocator` on shakedown's
quarantine. Everything is compiled for `x86_64-linux-gnu`, `aarch64-linux-gnu`,
`x86_64-linux-musl`, `x86_64-windows-gnu`, `x86_64-windows-msvc`, `aarch64-windows-gnu`,
`x86_64-macos`, `aarch64-macos`, `x86_64-freebsd` and `x86_64-netbsd`, and linked for the
Windows and macOS ones.

Each night the release's tests run again, and the suite runs on ARM Linux and Windows,
against musl and MSVC, on riscv64 Linux under QEMU, on FreeBSD, and under ThreadSanitizer
(`bay hardened-tsan`); `bay hardened-fuzz` and a longer job run the properties under Zig's
fuzzer.

`bay bench` builds the benchmarks from `bench/` in ReleaseFast under
`zig-out/bench` and runs them one after another: `scan` writes a six-language tree and
times its walk, scans from disk and from memory, analysis and aggregation, and `ops`
times every public operation in process. Run from `zig-out/bench`, `scan <dir>` times a
tree of your own, `ops <workload> <arg>` one operation (`ops --list` names them), and
`fixtures synthetic|operations <dir>` writes the inputs. `bay test` runs each
once at its smallest size with `--smoke`; CI times none of them.

## Licence

MIT. See [LICENSE](LICENSE).
