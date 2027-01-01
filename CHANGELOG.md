# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.9.0] - 2027-01-01

### Breaking

- gantry is on strand 0.21: a program that uses strand beside it moves to it.

### Changed

- Pins strand 0.21.0; developed on preflight 0.28.1.

## [0.8.0] - 2026-12-31

### Breaking

- gantry is on strand 0.20 and ensign 0.7: a program that uses either beside it moves to it.

### Changed

- Pins strand 0.20.0 and ensign 0.7.0; development on preflight 0.27.3.

## [0.7.0] - 2026-12-30

### Breaking

- `rules.Rules.no_cycles` is gone, and `rules.Rules.cycles` is a list of `rules.CycleRule`: write `.cycles = &.{.{ .name = "no cycles" }}` for `.no_cycles = "no cycles"`. A finding is made for each set of files that reach each other, as before.
- An allowance that exempts nothing is a finding, so a check that passed can now report one: remove the allowance. An allowance for a rule that takes none, or for a name no rule has, is one too.
- `rules.Violation.Reason` has a new value, `rules.Violation.Reason.stale`, for such an allowance: a switch over every reason needs its prong.
- `rules.Violation.Reason` has a new value, `rules.Violation.Reason.sibling`, for an import from one group to another.
- `rules.Violation.Reason` has a new value, `rules.Violation.Reason.unlayered`, for a file without a layer it must have.
- `rules.Violation.Reason` has three new values for those: `rules.Violation.Reason.unmet`, `rules.Violation.Reason.dependents` and `rules.Violation.Reason.dependencies`.
- `Graph`, `Analysis`, `Imports` and `Paths` are structs that hold one pointer, by which nothing can be written, where each was an enum of an address. They are made, moved and released as before. Code that converts one to or from an integer, or writes one by hand as a zero value, has to go: `Graph.init` and `Graph.fromEdges`, `Analysis.init`, `imports` and `walk` make them.

### Added

- `because` and `severity` on every rule type of `gantry.rules`, and `because` on `rules.Allow`: why the rule is there, and whether its findings are an `error` (as before), a `warning` or a `note` (`rules.Severity`). A `rules.Violation` carries both, `report.json` writes them, and `report.sarif` gives the severity as the level and the reason as the rule's description.
- `rules.Findings.count`: how many findings weigh a severity or more.
- `Edge.at`, a `gantry.Position` (byte offset, line and byte column): the first reference that made the edge. `Reference.line`, `Reference.column`, `Spec.line` and `Spec.column` give each import its line too, by `scan` and by `imports` alike, whichever frontend read it.
- `rules.Violation.location`: the file a finding is about and the place in it, a `rules.Location`. `report.sarif` gives every finding that has one its line, with or without a reader, and `report.json` writes an edge's place as `at` and a reference's `line` and `column`.
- `rules.CycleRule`: no cycle of its kind may pass through its files, less the edges allowed for it by `rules.Allow`. The finding's `chain` is the shortest such cycle, closed, from the lowest of the rule's files on it, and its `path` that file.
- `rules.Violation.allowance`, the allowance a `stale` finding is about, and `rules.Allow.at`, where it is written, for a caller that read it from a file. `report.json` writes the allowance; `report.sarif` gives a finding about no file no location.
- `rules.Independent` in `Rules.independent`: files grouped by one pattern, such as `src/features/*`, may not import another group's, directly or, with `transitive`, through files of no group.
- `rules.OrderedLayers.covers`: the files that must have a layer. Each it matches that no layer names is a finding.
- `rules.MustImport` in `Rules.must_import`: files that must import a file of `to` or name one of `targets`, directly or by a chain.
- `rules.Limit` in `Rules.limits`: the least and most files that may import a file, and the most it may import. `rules.Violation.measure`, a `rules.Measure`, has the count and the limit it is outside of.
- `report.text` and `report.markdown`: findings as lines and as a Markdown table, each with its place, severity, rule and reason. `report.sarif` says the same words.
- `Graph.neighbours`: the files a pattern matches and those within some steps of them, either way, as a graph of its own, for a drawing of one part. `Graph.NeighboursError` is what it fails with.
- `rules.refused`: the first pattern of some rules a check would refuse, a `rules.Refusal` with its rule, for a caller that reads rules from a file and has to say which line is wrong.
- The `gantry` program: `zig build` in gantry installs it. It reads `gantry.toml`, selects the files under it that no `.gitignore` leaves out, and reports what breaks the rules as text, Markdown, JSON or SARIF, or draws the graph for Graphviz or Mermaid. It exits with 0, 1 for a finding at `error`, or 2 when the check could not be made. A mistake in the file is named with its line and what may stand there.
- `program` in `build.zig`: the program for a build that runs it. Its own dependencies, ensign and strand, are lazy: a project that uses the library fetches neither.
- `rules.allowing`: the lists of `rules.Rules` whose rules an allowance can name.

### Changed

- `Analysis.cycles` gives each component its shortest cycle, the lowest files among several, where it gave the first one a search met.
- Pins aegis 0.7.0, sweep 0.6.1, xenoglyph 0.8.0, ensign 0.6.0 and strand 0.19.0.

## [0.6.0] - 2026-12-25

### Breaking

- The module `gantry.zig` is gone: its `build` is `gantry.zig_build`, and its `frontend` has nothing in its place, as a scan needs none for Zig (`zig.build`, `zig.frontend`).
- `gantry.zig_frontend` is gone: drop it from `Options.frontends`, and write `.{ .language = .zig }` for `gantry.imports`.
- `error.FrontendMissing` is gone from `ImportsError` and `ScanError`, which no scan or read returned: drop its prong from a switch over the errors of `imports` or `scan`.
- A `build.zig.zon` declares the packages of its `.dev_dependencies`, `.tools` and `.overrides` too, the lists bay reads, after those of `.dependencies`: `manifests.parse` and `manifests.read` give each with its list as `group`, as `graph.dependencies()` does. The first two are `development` by `scope()`. A caller that wants what a consumer fetches keeps those whose `group` is `dependencies`.
- `Dependency.Scope` has two new values. `Dependency.Scope.override` is an entry of `.overrides`: the root's word on which copy of a package is built, and no dependency. A switch over every scope needs its prong, and a reader of what a package depends on passes it over, as a dependency rule does.
- `ImportExpression`, which is `frontend.ImportExpression`, has a new value, `ImportExpression.zon_dependencies`, for a `.dev_dependencies`, `.tools` or `.overrides` that is no list of packages: a switch over every value needs its prong, and `strict_imports` refuses it.
- A path pattern without `/` names a file of the graph's root. It matched the last component of a path at any depth: write `**/main.zig` for that. This is so wherever gantry reads a path pattern: every rule, `Options.test_paths`, a named module's `from`, a report's layers, `rules.matches` and `rules.Globs`.
- `Dependency.Scope.workspace`, the second new scope, is an entry of a `Cargo.toml`'s `[workspace.dependencies]`, which was `runtime`: what the workspace's members may inherit, and no dependency of the package at its root. A switch over every scope needs its prong.
- `gantry.zig_build.notification` fails with the new `gantry.zig_build.NotificationError`, which has no `EndOfStream` (output cut short is `TruncatedProtocolFrame`), and `gantry.zig_build.modules`, `gantry.zig_build.packagePath` and `gantry.zig_build.named` with `std.mem.Allocator.Error` alone. A switch over their errors drops the prongs for others.
- `gantry.zig_build.load`, which is `gantry.zig_build.configuration.load`, takes a third argument, `gantry.zig_build.LoadOptions`: write `.{}` for what it did. A configuration that is only large is no error any more: one over 64 MiB, of more than 1,000,000 generated files or with a string over 32 KiB was `error.MalformedConfiguration`.

### Added

- `gantry.zig_build.Limits`: how much `load` may read, in `words`. By default it follows the configuration's size, 8 words read for each it holds, where it was 1,000,000 words whatever the build: a build Zig wrote loads however large it is, and one whose lists are laid over each other is refused.
- `gantry.zig_build.LoadDiagnostics`: why `load` failed with `error.ConfigurationBudget`: the limit, the words read, the words and steps the build holds, and the three kinds of step that took the most words. `{f}` prints it.
- `manifests.zon_lists`: the fields of a `build.zig.zon` that list packages, Zig's own first.
- `Reference.form`: how the source spells a reference, a `gantry.frontend.Form`, such as a Rust `mod`, a `use` path or a crate's name.
- `Dependency.Scope.depends`: whether the package depends on what is declared so, false for `override` and `workspace`.
- `Token.parts`: a recorded code sequence's tokens, each a slice of its `text`.
- `gantry.zig_build.NotificationError`: what `zig_build.notification` fails with, whose errors were not named before.

### Changed

- Pins aegis 0.6.0, sweep 0.5.0 and xenoglyph 0.7.0.
- A `build.zig.zon` is read as Zig reads one, from its syntax tree. A field gantry does not read is held to its syntax
  alone: a call, a sum, an undefined escape or a name given twice there is accepted, where it made the manifest invalid.

### Fixed

- `gantry.zig_build.load` checks the values of a config header step and the directories an install step names: each is one the configuration holds, or `error.MalformedConfiguration`.
- A frontend listed in `Options.frontends` reads its language in gantry's place in every pass of a scan: one listed for Go, Java or Rust, or for Python with `python_star_reexports` on, was passed over, its token units with it.
- A `build.zig.zon` with a float std's reader does not take (`0x.p1`, `0.0_05e94`) no longer stops the program.
- A dependency rule takes a Zig import of a package its manifest pins in `.dev_dependencies` or `.tools` as declared. It was reported `undeclared`.
- A backtick in Markdown opens a code span only when it is closed in the same block, as CommonMark has it. One stray backtick paired with one in a later paragraph, and the links between them, or to the end of the file, were not read.
- An inline Markdown link whose destination never closes (`[a](x(y`, `[a](<b`) is no link, as CommonMark has it. It hid every link after it.
- `[[1]](notes.md)` in Markdown, a link whose text is in brackets, is a link to `notes.md`. It was read as a wiki link to `1`.
- A dependency rule reports nothing against a manifest that does not parse, which `graph.invalid()` names: every import it governs was `undeclared`. Neither it nor one the reader gave no bytes for (`graph.unread()`) hands its files to a manifest in a folder above, which declares nothing for them.
- A dependency rule takes no Rust `mod name;`, nor a `use` rooted at a module of its file, for the package `name`: one with no selected file was `undeclared`, and one named as a declared crate hid that the crate is unused.
- A Rust path from a primitive type (`u32::MAX`, `str::from_utf8`) names no crate. A dependency rule reported `u32` as `undeclared`.
- A Rust `use crate::Item` or `use super::Item` whose item stands in the crate's root or the parent module's file gives an edge to that file, `use super::*` too. It was unresolved, so a cycle or a layer rule across it passed.
- A Go import of a replaced module whose path lies inside the importing module's (`example.org/otel/trace` in `example.org/otel`, the layout of many repositories with several modules) resolves to the folder that replaces it. It was unresolved.
- A Python or C line continued with a backslash is read in a file with CR LF line endings as in one with LF: `from pkg import a, \` lost the names on the next line there, and `from pkg \` gave an import of whatever followed. A string continued so is whole too.
- A Python line that repeats `from` with no `import` takes time and memory in proportion to its length. Both grew with its square.
- A Python file with `__all__` and many `from` imports, or with many `if TYPE_CHECKING:` blocks, is read in time that grows with its length, not with its square.
- A member rule sees uses through a Zig import declared `pub`, `export` or `threadlocal`, or after a file's fields: `pub const p = @import("proto"); p.mirror` passed one that forbids `mirror`.
- A dependency rule no longer reports an entry of `[workspace.dependencies]` as `unused` by the package at the workspace's root, nor takes one as that package's own declaration.
- A `package.json` or a JS/TS config that gives a key twice is read by the last one, as npm and `tsc` read it. It was invalid as a whole, wherever the key stood.
- A literal Gradle declaration, or a Nimble `requires(` or `taskRequires(`, wrapped over lines, with or without a comma after its last argument, declares its dependencies. It was unsupported.
- A token rule's sequence that a scan matched on a quoted Zig name with a space in it (`@"my file".sync(`) is reported. The check split the recorded text at spaces again and passed it.
- A string token rule compares a JavaScript string by the value JavaScript gives it: `'<\/script>'` is `</script>`, a surrogate pair is one character, and a line continued with a backslash is joined, as it is in Python, C and Rust. Java's surrogate pairs and `\s`, and Nim's `\c` and `\l`, are read too.
- `path.normalize` refuses a path that starts with a drive once `.` and `..` are resolved (`./C:/x`, `a/../C:/x`). It returned `C:/x`, which it refuses itself.
- A Zig container with very many fields named as a declaration of the file is read in time that grows with its length, not with its square.
- A Rust `use` path rooted at a name another `use` of the module binds (`use std::io; use io::Read;`) is no reference to a crate `io`, which a dependency rule reported as `undeclared`.
- A Rust type's `use<'a, T>` brings no names into the file. Every word after it, up to the next `;`, was taken for one, so a crate named there was not recorded.
- A Rust raw identifier is the name it spells: `mod r#type;` leads to `type.rs`, `use r#type::T;` names no crate `r`, and a token rule reads `type`.
- A Rust script's `#!/usr/bin/env …` line hides nothing after it: the `mod` and `use` declarations up to the file's first `]` were passed over. A JavaScript one is skipped whole too.
- `go.mod` and `go.work` blocks open at their bracket without a space before it (`require(`), as Go reads them, and `require ()` closes the block it opens. The first lost every requirement in the block.
- A Java import of very many segments resolves in time that grows with its length, not with its square.
- With `python_initializers = .explicit` a Python file of very many `from … import` lines is scanned in time that grows with its length, not with its square.
- `walk` lists the files and enters the directories of a filesystem that names its entries without their kind (some NFS, XFS and FUSE mounts). It passed over them without an error.
- A crate a Rust file names only right after a `:`, as a field's, a parameter's or a binding's type does (`client: serde::Value`), is recorded. The colon was taken for the end of a `::`.
- What a Rust `#[cfg(test)]` marks ends where the marked thing does: the `;` of an array type in a signature no longer ends it before the body, and a marked field, variant, parameter or match arm no longer makes the ones after it `test`.
- A Rust attribute with brackets inside (`#[case([1], [2; 3])]`) is read to its own end. The rest of it was read as code, and could end what a `#[cfg(test)]` before it marks.
- Objective-C's `#import` is read as `#include` is: `.m` and `.mm` files gave no edges for it, and no record. `#include_next` is an unsupported construct, where nothing said it was passed over.

## [0.5.3] - 2026-12-23

### Added

- gantry reads Zig itself: `gantry.scan` and `gantry.imports` (`.{ .language = .zig }`) read `.zig` files with nothing listed in `Options.frontends`, where both were `error.FrontendMissing`, which neither returns any more. Migration: drop `gantry.zig`'s `frontend` from `Options.frontends`; a scan that lists it reads the same.
- `gantry.zig_build`: a configured Zig build's module table, which `gantry.zig` has as `build`, and `gantry.zig_frontend`, which it has as `frontend`. `gantry.zig` stays for callers that import it, and goes in a later minor release.

### Changed

- gantry no longer depends on glint: Zig is read from std's tokenizer, in the core.
- A frontend listed for Zig, C, JavaScript or Nim reads its files in place of gantry's own reader, as one listed for Python does where `python_star_reexports` is off. A scan reads Go, Java and Rust, and Python with its star re-exports, by gantry's own reader whatever is listed; `gantry.imports` reads by any frontend it is given.

### Fixed

- A Zig import is live where a name bound to it stands anywhere in an array length or a slice bound before a sentinel (`[16 + n:0]u8`, `x[0 .. x[0] + n :0]`), or where an enum literal naming its declaration follows the head of an `if`, `while` or `for` (`if (c) .small else .{}`). It was marked `dead`.

## [0.5.2] - 2026-12-22

### Added

- `manifests.Declarations.name`: what an import of the manifest's own package names it by (a crate's library, an npm package with `exports`, a Python project, a Go module, a ZON or Nimble package), null for Maven and Gradle. A name whose escape TOML does not define makes a `Cargo.toml` or `pyproject.toml` `error.InvalidEscape`, as one in a requirement does.

### Changed

- Development on shakedown 0.8.1.
- The names a scan builds from a file take memory in proportion to the file's length, whatever its import lists, module scopes, reference links, Zig member references or Maven properties repeat. A source or Markdown file whose names pass 64 times its length plus 16 KiB is a `SourceTooLarge` record in `Graph.invalid` (and the error `gantry.imports` returns), and a `pom.xml` dependency past it is unsupported.
- A `build.zig.zon` nested more than 128 deep is `error.InvalidManifest`, so reading one takes a bounded call stack whatever its bytes.
- Resolving a reference keeps no memory for the spellings it tried, and tries none longer than every selected path: a long Rust `use` path costs time and memory in proportion to its length.

### Fixed

- A Go import that is no path inside its module (`m//pkg`, `m/../x`, a backslash) is an unresolved reference. It failed the whole scan with `error.InvalidPath`, or resolved to a package outside the module.
- A `require` or `import()` after a ternary's `?`, a `??` or a spread's `...` is recovered, as is a Python loader call after `...` and a Rust crate path after `..`. Each was taken for a member of what stands before it and left out, with no unsupported record.
- A JavaScript regular expression after `[`, `=>` or a binary operator is read as one, and a `/` after a template literal or closing a JSX tag as none. A backtick or quote inside such an expression opened a literal that hid the imports after it.
- A JavaScript or TypeScript import of `.` or `..` names the importer's folder or its parent, by the index file there, as Node and TypeScript resolve it. It was unresolved, or resolved against a config's `baseUrl`.
- The modules of a Rust file in a package's `tests`, `benches`, `examples` or `src/bin`, and of its `build.rs`, resolve beside that file, and `crate::` there starts at that crate's folder, as Cargo and rustc read them. `mod common;` in `tests/it.rs` gave no edge, and `crate::x` in `src/bin/tool.rs` could give one to `src/x.rs`.
- Markdown recovery reads a line of code between backticks (```` ```npm install``` ````) as a code span, never as the start of a fence, and closes a fence only at a run with nothing after it, as CommonMark does; the links after either are read.
- A dependency rule never reports a package's import of itself as `undeclared`: `use mytool::run` in a crate's `tests/` or beside its library, a Go module's own path, a package's own name in the others.
- A `Cargo.toml` or `pyproject.toml` whose brackets do not match in kind (`dependencies = [}`), or whose key holds one, is `error.InvalidManifest`, whatever the brackets' count.
- `build.notification` reads a frame of any allowed length through a reader with any buffer, none included. A build that failed to configure is `error.BuildConfigurationFailed` before its errors are read, and an error releases a path already read.

## [0.5.1] - 2026-12-20

### Changed

- Pins sweep 0.4.4 and glint 0.9.3 and xenoglyph 0.6.3 and aegis 0.5.1.
- Development on preflight 0.23.1, the workflow generated for it; `site` in ci/preflight.json says what the package
  is in a release's `site.json`.
- Development on preflight 0.21.1, the workflow generated for it. ci/workflow.json gives the Linux release legs' measured seconds (`legs_seconds`, from the latest nightly) in place of `release_legs`, which preflight 0.21 refuses; each tier folds the legs into the fewest jobs they fit.

## [0.5.0] - 2026-12-18

### Breaking

- `gantry.imports` and `gantry.importsWith` are one `gantry.imports(gpa, source, syntax)`, its `gantry.Syntax` either `.language` (the byte lexers; a frontend language is still `error.FrontendMissing`) or `.frontend` (that frontend's reading). Write `imports(gpa, source, .{ .language = l })` for `imports(gpa, l, source)` and `imports(gpa, source, .{ .frontend = f })` for `importsWith(gpa, f, source)`.

### Added

- `gantry.zig`'s `build` reads a configured Zig build's module table, the job preflight's configured-build reader did, so one reader serves preflight and a language server. `build.notification` reads Zig's build protocol output (`zig build --listen=-`: a handshake, then the configuration's path), every frame bounded. `build.load` loads the serialized `std.Build.Configuration` under bounds (`build.LoadError`, `build.configuration`). `build.modules` lists each module a compile step reaches as a `build.Module`: its root file, what each import name leads to (`build.Module.Binding`), and a generated root's text where the configuration holds it, named under `build.ModulesOptions.generated`; `build.ModulesOptions.checked` names the package whose files are the repository's and `build.ModulesOptions.zig_lib` where Zig's library is. `build.packagePath` and `build.named` name a package's file as the module table does. Starting the build stays the caller's.

### Changed

- Pins aegis 0.5.0, xenoglyph 0.6.2, sweep 0.4.2 and glint 0.9.0.
- Development on preflight 26bfa62 and shakedown 0.8.0, and the workflow generated for its ci, release and nightly tiers.
- Requires Zig 0.17.1 (`minimum_zig_version`), the family's Zig.

## [0.4.0] - 2026-11-25

### Breaking

- The `zig` build option is gone: `gantry.zig` is always declared, over glint as a lazy dependency, and a project that never imports it compiles none of it. A library's build options are a defect once two dependents exist: two argument sets make two instances of gantry, and Zig refuses one file in two modules. Drop `.zig = true` from `b.dependency("gantry", ...)`; Zig refuses an argument gantry does not declare.
- `DirReader.dir` is an `aegis.own.Unowned(std.Io.Dir)`: the caller's directory, lent and never closed by the reader, named as aegis names a handle its owner keeps. Write `.{ .dir = .of(dir) }` where `.{ .dir = dir }` was written.
- `frontend.Observer` has no `frontend.Observer.context`: its `frontend.Observer.token` and `frontend.Observer.boundary` take the observer itself, which its owner embeds and reads itself back from with `@fieldParentPtr`, and a frontend's `recover` (`Frontend.recover`, `frontend.Frontend.recover`, and each language's `lex`) takes `?*Observer`. A context pointer was cast back on every call, with nothing to check the type it named. The zig frontend reads glint 0.8.0's `token.Observer` the same way.

### Added

- Markdown recovery reads CommonMark's reference links (0.31.2, §4.7 and §6.3): link reference definitions (`[label]: destination "title"`, a destination in angle brackets or with balanced parentheses, a title in quotes or parentheses, over lines but no blank one), and the full (`[text][label]`), collapsed (`[label][]`) and shortcut (`[label]`) references to them, images too; a reference is a link to its definition's destination, at the reference. Labels match as CommonMark matches them: fully case folded, whitespace collapsed; the first definition of a label wins. A definition is read where a paragraph could begin, never in a fence, an indented code block or a paragraph's continuation; definitions inside block quotes and list items are not read. A label, and the link text read as a reference, is at most 999 bytes, so the scan stays linear. A project whose documents link by reference had those edges missing from its graph. Depends on xenoglyph, for the folding.

### Changed

- Pins aegis 0.4.0, sweep 0.4.1 and xenoglyph 0.6.1, their releases: every graph through gantry holds one hash of each, and a plain consumer's build holds one aegis.
- gantry's own development holds it to the family's policy: `"policy": "family"` in ci/preflight.json, beside the hardened profile ci/workflow.json already declares; the hardened and hardened-tsan legs pass.
- The README states gantry's stability policy (0.x, tracking Zig 0.17.x; a breaking change only in a minor release, with its CHANGELOG entry; a patch release never breaks), where it said work was in progress.
- The contracts left on `std.debug.assert` outside the hot paths (once per graph, scan, manifest or adjacency, and the compile-time layout checks) are `aegis.assert.invariant`; those per edge, per token, per byte and in the node accessors stay debug assertions until they are measured.
- The manifest names no `.coexist`: gantry and its development preflight read Zig through one line of glint, and a coexisting glint would let a second line in unseen, in a workspace for every member.
- `ci/preflight.json` holds the findings gantry's aegis escapes cover, by reason and rule (`glint.escapes`: 4 A019 internal, the handles reading back the state they own), which preflight 0.18.6's lint holds it to. The five `no-danger` escapes went with the observers' context pointers.
- Pins glint 0.8.0.

### Fixed

- The linear-scan property counts the thread's cycles on Windows, where the thread's CPU time moves only at the scheduler's tick (about 15.6 ms), so a short scan read 0 and four Windows legs failed linear work; Linux and macOS keep the thread's CPU time.
- Loading configs no longer crashes in ReleaseFast on aarch64-macos when none of them could be read: Zig 0.17.0's LLVM 22 miscompiles the count of configs still to resolve (a loop that only subtracts, unrolled for an Apple CPU, joins its partial counts with subtractions), so 64 unread configs counted 64 - 128 and the cycle walk reached `unreachable`. The count is now taken upward and subtracted once.

## [0.3.4] - 2026-10-28

### Changed

- Pins glint 0.7.4.

## [0.3.3] - 2026-10-27

### Changed

- Pins glint 0.7.3.

### Fixed

- Two expressions Zig 0.18 refuses as ambiguous operator precedence are parenthesized as Zig 0.17 reads them: a percent escape's two hex digits, and a recovery taken from before or extracted (glint's Z034).
- Development: the property that scanning stays linear under unclosed openers measures this thread's CPU time over sixteen times the input, not the wall clock over four: a release gate on a loaded Mac failed it on linear work (9.3 times the time for four times the openers).

## [0.3.2] - 2026-10-27

### Changed

- Pins glint 0.7.2.

## [0.3.1] - 2026-10-27

### Changed

- Pins aegis 0.2.1, the 0.2 line: `SecretBytes` holds no allocator.
- Pins sweep 0.3.0 and glint 0.7.1.

## [0.3.0] - 2026-10-25

### Breaking

- `DirReader.ReadError` is aegis's `own.ReadFileError`: `DirReader.read` reads a file whole by aegis's `readFile`, which returns a cancel that lands on the file's length (std's `readFileAlloc` read on and lost it). `DirReader.limit` is still the caller's `Io.Limit`.

### Fixed

- gantry's source checks pass under the aegis pack of glint 0.7.0. A handle is made from its state only by the state's own `owner`, and the conversions inside the handle types say so; the callbacks that recover their own context say why it is theirs; a recorder and a scan own the slices they keep, where they kept a list's storage; the benchmarks read their inputs whole by aegis's `readFile`, to 64 MiB each. P001, which glint 0.7.0 retires, leaves the configuration.

## [0.2.12] - 2026-10-25

### Changed

- Pins aegis 0.1.18 and glint 0.7.0.

## [0.2.11] - 2026-10-24

### Changed

- Pins aegis 0.1.17, sweep 0.2.5 and glint 0.5.2.

## [0.2.10] - 2026-10-21

### Changed

- Pins glint 0.5.0, the line preflight's next release builds on (its token tier, which `gantry.zig` reads, is unchanged); `.coexist = .{.glint}` in the root, since development's preflight 0.11.0 reads Zig through glint's 0.4 line.

## [0.2.9] - 2026-10-21

### Fixed

- A `build.zig.zon` that is not UTF-8 crashed `manifests.read` (std's char literal parsing reads past a UTF-8 sequence cut short: `'\xc3'` panics in `std.zig.parseCharLiteral`, Zig 0.17.0), found by the manifests' fuzz target in the 2026-10-21 nightly. It is an invalid manifest, as Zig source must be UTF-8; and one that does not parse is refused before its literals are read.

### Changed

- Development: the suite runs under the release tier's hardened profile (`bay hardened`, `bay hardened-fuzz`, `bay hardened-tsan`).
- Development: the lint gates the aegis pack, glint's A001-A005.

## [0.2.8] - 2026-10-20

### Changed

- The manifest names no `.coexist`: development's preflight 0.11.0 (the family's durability door in its default policy) reads Zig through glint 0.4.1, the line gantry builds on. `ci/layers.zig` no longer carries its own token rules for sync calls, and `io.async` is a `glint.disallowed` entry.

## [0.2.7] - 2026-10-20

### Changed

- Pins glint 0.4.1, the line preflight 0.11.0 builds its policy on (P006, the entries' owners); `.coexist = .{.glint}` in the root, since development's preflight 0.10.2 reads Zig through glint's 0.2 line.

## [0.2.6] - 2026-10-18

### Changed

- Pins glint 0.2.15 and aegis 0.1.14 (development: preflight 0.10.1), the glint line preflight 0.11.0 can hold beside glint 0.4.0.

## [0.2.5] - 2026-10-14

### Changed

- Pins aegis 0.1.8, glint 0.2.8, sweep 0.2.3.

## [0.2.4] - 2026-10-14

### Changed

- Pins aegis 0.1.6, glint 0.2.5, sweep 0.2.2.

## [0.2.3] - 2026-10-13

### Changed

- The tests take shakedown as bay gives it, with no `.aegis = .consumer` or `useAegis` binding: bay gives a graph one aegis, so shakedown's is this package's.

## [0.2.2] - 2026-10-12

### Changed

- Pins aegis 0.1.1, sweep 0.2.1, glint 0.2.2, preflight 0.3.4 and shakedown 0.2.6.

## [0.2.1] - 2026-10-12

### Changed

- Pins glint 0.2.1, preflight 0.3.3 and shakedown 0.2.5.

## [0.2.0] - 2026-10-12

### Breaking

- gantry is developed with [bay](https://github.com/pedronaugusto/bay): preflight and shakedown are dev dependencies, and the tests, example, checks and benchmarks are the development build's (`bay test`, `bay bench`). What a project that depends on gantry builds is unchanged: the `gantry` module, its library, and `gantry.zig` with `-Dzig`.
- One module: the build modules `gantry.graph`, `gantry.analysis`, `gantry.scan`, `gantry.imports`, `gantry.rules`, `gantry.manifests`, `gantry.path`, `gantry.report` and `gantry.frontend` are gone. Code that imports `gantry` and uses `gantry.rules`, `gantry.manifests`, `gantry.path` or `gantry.report` is unchanged; those and `gantry.frontend` are namespaces of the root, and a graph, analysis, scan or import declaration is read from the root (`gantry.Graph`, `gantry.scan`, `gantry.imports`), as it always was. A caller that imported `gantry.graph`, `gantry.analysis`, `gantry.scan` or `gantry.imports` as a module names the root instead. Only `gantry.zig` stays a module, because it needs glint; it imports `gantry` for the frontend vocabulary.
- Zig is read by a frontend module, `gantry.zig`, on [glint](https://github.com/pedronaugusto/glint)'s token tier, in place of gantry's own Zig lexer. A project that never analyses Zig builds without it and fetches no glint; to scan Zig, depend on gantry with `.zig = true`, import `gantry.zig` and list `frontend` in `Options.frontends`. A scan of a `.zig` path without that frontend fails with `ScanError.FrontendMissing` before it reads anything, `gantry.imports` returns `error.FrontendMissing` for `.zig` and `gantry.importsWith(gpa, frontend, source)` reads a frontend's language. Edges, references, liveness and unsupported constructs on the family's Zig (19 repositories, 1,528 files) are identical. A source past 512 MiB is a record in `Graph.invalid()` (`FileError.SourceTooLarge`); text that is not Zig may be tokenized as std's tokenizer reads it, which differs from the old lexer only where the old one guessed.
- A Zig `@"name"` that a token rule records as an identifier starts at its `@`, not at its opening quote, as a sequence already did; `@"64"` stays an identifier.
- `Edge.count` is `ReferenceCount` (aegis's tagged occurrence count): construct with `ReferenceCount.fromRaw`, extract with `raw`, and add with checked `add`. `Diagnostics.Failure.offset` and `InvalidFile.offset` are optional `ByteOffset` IDs; construct and extract explicitly.

- `rules.matches`, `rules.matchesToken` and `TokenRule.names` return pattern errors instead of hiding them. Layer report patterns return errors too. `rules.patternOptions` is replaced by `rules.Globs`, `rules.Pattern`, `rules.CompileError`, `rules.anyOf` and `rules.literal`: callers compile and match in gantry's dialect without depending on sweep.
- `Token.Kind` includes `sequence`; its evidence contains code tokens joined with spaces. `TokenRule.sequences` matches adjacent code token patterns, ignoring whitespace and comments, with each wildcard confined to one token, quoted Zig names decoded as identifiers and Zig operators kept whole.

- Path rules are git's glob dialect, read by sweep, gantry's one dependency: `a/**` is what lies under `a` and no longer matches `a`, brackets (`[ch]`, `[!a-z]`) and `\` escapes are syntax, and `*` and `?` stay within a component as before. Token rules are unchanged: `*` and `?` are the only wildcards. `rules.matches` and `rules.matchesToken` keep their names.
- A rule, test path, named module `from` or token pattern sweep refuses (an unclosed `[`, a trailing `\`, or one past `sweep.Pattern.max_units`) fails: `check` returns `error.InvalidPattern` or `error.PatternTooLong`, both in `rules.CheckError`, whatever the graph holds, and `scan` returns them, both in `ScanError`. Such a pattern matched nothing before.
- `scan` takes an `io` after its allocator and hands it to the reader, which is `read(context, scratch, io, path)`: the value it is called on first, as every method takes it. `DirReader.read(self, scratch, io, path)` follows it, and a reader of another shape fails to compile in `scan` with the expected signature by name. `DirReader` holds no `Io` (`.{ .dir = dir }`); nothing gantry returns keeps one.
- `manifests` names each error set after the function that returns it: `parse` returns `ParseError`, `read` `ReadError` (which now has `UnsupportedManifest`) and `readSupported` `ReadSupportedError`. The module-wide `Error` is gone.
- `scanWithDiagnostic` is gone: set `Options.diagnostics = &diagnostics` and call `scan`. `ScanDiagnostic` is `Diagnostics`.
- `report.sarifWithSource` is gone: `report.sarif(gpa, io, w, findings, context, read, options)` reads the sources when given a reader, and `{}, null` gives none. `report.SourceError(read)` names the errors a reader adds.
- `rules.check` is gone; call `graph.check(gpa, rules)`.
- Every public function returns a named error set: `Graph.InitError`, `Graph.FromEdgesError`, `Graph.AggregateError`, `Analysis.InitError`, `Analysis.QueryError`, `ImportsError` and `WalkError`. `Graph.analyze` and `Analysis.affected` return `std.mem.Allocator.Error`; `affected` skips a path the analysis does not hold, so it never returns `UnknownPath`.
- Allocator parameters are named for what they are: `gpa`, or `arena` where everything allocated shares the caller's lifetime (`manifests.parse`, `read` and `readSupported`).
- Requires Zig 0.17.0.
- Zig imports a test build alone sees are `test` edges: inside a `test` declaration, in the taken branch of `if (builtin.is_test)`, and in a container-level declaration only tests reach. They were `import` edges, so layer and cycle rules over `import` edges no longer see them. An import nothing reaches stays `import`.
- An edge's kind follows its importer. A production file importing a test file gives an `import` edge in Zig, Python, JavaScript/TypeScript, Nim, C and through a Rust `use`; it was a `test` edge, which hid exactly what a rule against production code reaching tests has to catch. The target still makes the edge `test` where an import names more than the file: a Go or Java package import and a Rust `mod` of a `cfg(test)` file.
- `TokenRule.tokens` replaces `token`: one rule names several tokens under one name (`.{ .name = "clock", .tokens = &.{ "nanoTimestamp", "milliTimestamp" } }`). `TokenRule.names(text)` says whether one of them matches.
- A selected file whose bytes are not valid for its format no longer aborts the scan: it is a record in `Graph.invalid()` (`InvalidFile`: path, phase, offset, `FileError` cause) and gives the scan nothing from that phase. A Go file with a bad `//go:build` line is in no package, as `go/build` leaves it; a broken or cyclic JS/TS config is as if absent and its children keep their own options. `scan` fails only with `ScanError` (`InvalidPath`, `UnsupportedImport`, `CountOverflow`, `OutOfMemory`) or the reader's errors, and its return type says so.
- `check` returns an owned `rules.Findings` with `items()` and `deinit()`, which frees transitive findings' chains too. `rules.free` is gone, and `gpa.free` on findings no longer compiles.
- `go.mod` has one reader: module routing and declarations share it, a `require` without a version or an unclosed block is invalid. `manifests.modulePath` is gone.
- A finding's `edge`, `reference` and `token` point into the graph's records instead of copying them: a finding is 104 bytes, down from 240, and field access reads the same.
- Remove `Graph.coalesce`; use `Graph.fromEdges` to validate, sort and coalesce caller edges.
- Hide `Graph`, `Analysis`, `Imports` and `Paths` ownership and storage behind opaque value handles and read-only accessors; use `Graph.contains` for node membership.
- `Analysis.init` now validates and orders inputs through `Graph.fromEdges`, returning explicit path and count errors.

### Added

- CI gates glint's A004 (raw aegis scalar operations) and Z026 (a discarded error) through the `glint` object of `ci/preflight.json`, over tests, benchmarks, examples and CI programs.

- `match/path-compiled` benchmarks repeated matching in gantry's path dialect, with compilation outside the clock, alongside the one-shot path row.

- `zig build bench` builds the benchmarks in `bench/`: a directory's scan, analysis and aggregation, and every public operation in process. CI compiles them.
- Every declaration of the root module has a doc comment.
- `Reference.dead` and `Spec.dead`: a Zig import in a container-level declaration that nothing reaches, neither a root nor a test, which no build compiles. Every Zig file is read for it, with or without tests.
- `Options.test_paths`: path patterns, in the layer-rule dialect, of files whose every import is `test`, beside each language's own test-file conventions. Zig has none, so its callers name theirs.
- Named error sets: `ScanError`, `FileError`, `ReadError(read)`, `manifests.Error` and `manifests.ReadError`, `rules.CheckError`, `report.Error`, `path.Error`; `DirReader.read` returns `std.Io.Dir.ReadFileAllocError`; `imports` returns `ImportsError`. `manifests.readSupported` reads a path `supported` takes. `Violation.reason` is the named `Violation.Reason`.
- `report.dot`, `mermaid`, `json` and `sarif`: a graph as Graphviz or Mermaid text, clustered by directory or layer, with findings in red; a graph and its findings as JSON of a documented shape; findings as SARIF 2.1.0 for GitHub code scanning, with lines and columns read from the sources.
- `importlib.import_module` and `__import__` with literal names are `dynamic` edges, a relative name resolved against its literal package; other arguments stay unsupported.
- Python imports under `if TYPE_CHECKING:` are `type_only` edges, nested blocks included and `else` branches not.
- Dependency rules: unresolved imports joined to the governing npm, Python, Cargo, Go, Zig, Nim, Maven and Gradle manifests report undeclared packages and unused declarations, with the import or the declaration as evidence.
- Rust paths rooted at a crate's name (`use serde::X`, `extern crate`, `serde_json::f()`) are unresolved references; `go.mod` requirements marked `// indirect` are in group `indirect`.
- Reachable rules: files that no chain from the caller's entry files reaches, orphans included.
- Transitive forbidden rules and ordered layers: a file that reaches a forbidden one through any chain reports the shortest chain as its witness; `rules.free` frees findings with their chains.
- `Analysis.coupling` and `directoryCoupling`: fan-in, fan-out and instability (Ce / (Ca + Ce)) for each file and for every directory above one.
- `Analysis.direct`, `reach`, `affected` and `chain`: what a file depends on or what depends on it, directly or through any chain, the files a change affects, and the shortest chain between two files, in memory linear in the graph.
- Edge kinds `type_only` (TypeScript `import type`, `export type`, all-`type` braces, `import("x")` in a type) and `dynamic` (`import("x")` calls), recorded by default, so a rule can allow type-only edges.
- Fuzz properties for every lexer and every manifest and config reader; `zig build test` runs their seeds.
- Token rules: an identifier or string value only its owners' files may spell, recorded from the token streams the scan lexes anyway and checked with path, line and column.
- `Dependency.shortName`: the package's own name without its namespace (Maven and Gradle artifact, Go module path element before a major version, npm scope).
- Recover Java imports and package declarations, resolved through the packages selected files declare; `Class.forName` and `loadClass` calls are unsupported.
- Read `pom.xml` dependencies with their scope through the file's own properties (`<optional>` is optional scope outside `test`), and literal `build.gradle` and `build.gradle.kts` declarations; computed declarations are unsupported.
- Recover Nim `import`, `include` and `from` modules, resolved beside the importer and on the literal search paths of selected Nim configs.
- Read `.nimble` requirements, named in `manifests.extensions`. `manifests.read` also returns the declarations a manifest spells in a form it cannot read, and scans record them as unsupported.
- `Dependency.origin` records whether a declaration comes from a registry, a local folder, a remote or the workspace, from the key or form that named it; `Dependency.revision` is the pin a remote source spells.
- `Dependency.scope` says whether a declaration is for running, development, an optional extra or building, from its manifest's groups.
- `kindsOf` says which reference kinds a scan reads from a path, and the scan selects files by it.
- `manifests.names` lists the manifest file names `manifests.parse` reads.
- Record detectable unsupported imports in `Imports` and `Graph`, and reject them with `Options.strict_imports` and a diagnostic byte offset.
- Caller-owned `Diagnostics` output, through `Options.diagnostics`, with the failed file, phase and original cause while keeping graph results atomic.
- Caller-selected files and readers, with directory reading and walking helpers.
- Import lexers and resolution for Zig, C/C++, JS/TS, Python, Go and Rust.
- Markdown link and asset path recovery, and direct manifest declarations.
- Owned graphs, directory aggregation, SCCs, cycle witnesses and longest depths.
- Layer, edge, entry-file, named-import, member-access, presence and cycle rules.
- Repository JS/TS config inheritance, path aliases and declaration substitution.
- Local Go workspace and replacement routing, with recorded build constraints
  and explicit caller targets.
- Test edge kinds and kind-based rule allowances.
- Selectable Python initializer policies and literal export-list reexports.

### Changed

- The report goldens are checked as documents of their format by the tests, in Zig: DOT and Mermaid by a syntax check of what gantry writes, JSON by its documented shape, and SARIF against the draft-04 keywords the vendored SARIF 2.1.0 schema uses, except `pattern`, which fails the check if a document reaches it. The CI job that installed Graphviz, Node and Python for this is gone.
- The Smith fuzz tests are shakedown `check` properties.
- Zig declaration-reference scanning checks alias dots directly, keeping complete test/dead classification.

- Zig scans collect test/import structure as tokens are emitted, keep bracket pairs in token padding and spill bounded scratch lists without limiting recovery.

- Zig recovery keeps file-local name lookup and short-file reachability in caller-owned scratch. Short Zig files reserve at most 32 tokens before recovery. The 5,000-file `scan/memory` benchmark runs 26.8% faster; test-only and dead-import classification are unchanged.

- CI pins the new preflight and adopts its shared durability, shakedown and no-async rule sets. File naming uses ziglint Z009; the empty preflight naming ledger is removed.

- A check compiles each pattern once, finds each path's layer once, and a scan matches test paths once per file: `rules/forbidden` and `rules/nothing-imports` run 7.5 times faster, `rules/allowed` 6 times, transitive rules 2.5 times, ordered layers 1.8 times. `rules.matches` and `rules.matchesToken` match one pattern once, `rules.matches` in half the time it took and `rules.matchesToken` in no more; a caller matching one many times compiles it with `rules.Globs`.
- Zig: `if (x.is_test)` is a test branch only when `x` is `@import("builtin")` or a container-level `const` bound to it, so `if (options.is_test)` keeps its imports `import`. Decl and enum literals (`return .default;`, `x = .empty`) and `@field(@This(), "name")` reach the declaration they name, where before such a declaration could be read as test-only or unreached. The label in `break :blk` is no reference.
- Paths refuse only a drive spelling (`C:` at the start), not every colon; `walk` skips names a scan would refuse. `path.valid` says whether `normalize` takes a path.
- Take a Zig import path as written when it has no escape, and look for alias members only in files that declare an alias.
- Find Python loader calls across line breaks without copying the token stream.
- Look up the JavaScript keywords that decide regular expressions in one table, and only when lexing JavaScript.
- Grow token streams by the density of the text already read, so a long file's stream moves a few times instead of at every half again.
- Lex Go, Zig, JavaScript, Rust and Java without the newline tokens their recovery drops.
- Drop newline tokens in place rather than copying each token stream.
- Keep at most 1 MiB of scan scratch between files: a large file's tokens are released before the next file is read.
- Hold scan edges as path positions until they are coalesced, so graph storage keeps no outgrown edge lists.
- Store recovered reference names once and index scan recovery by selected file.
- Reuse Python recovery for literal reexports and imports without retaining source buffers.
- Read and lex Go sources once for build constraints and import recovery.
- Reuse Rust recovery for test classification and imports, reading each source once.
- Reject undeclared dependencies, duplicate layer membership and imports of source executables.
- Scanning stays linear in hostile input: Markdown wiki links stay on their line and code spans find their closer from an index of backtick runs; XML entity names and C++ raw-string delimiters are searched within their bounds; Go import blocks and Rust use trees are read once.
- Document that rule findings borrow required-path strings as well as graph storage and rule names.
- Pins aegis 0.1.0, sweep 0.2.0 and glint 0.2.0.

### Fixed

- Reading Rust recovered a word before an empty string by indexing the string's missing first byte, and panicked; it no longer does.
- A token pattern's `*` no longer matches a literal `*` in the text as one byte and stops there: `*a` matches `*ba`.
- TOML array-of-tables headers (`[[bin]]`, `[[tool.mypy.overrides]]`) and dotted keys under a Cargo dependency table (`serde.features = [...]`, `local.path = "../x"`) are read instead of failing the manifest.
- A dependency whose imports resolve to selected files (a Go `replace` or workspace member, a Zig path dependency under a named module) is used, not reported unused.
- A single- or double-quoted literal that cannot span lines ends at its newline when unclosed, so an apostrophe in JSX text or `#if 0` prose no longer hides the imports after it.
- A leading UTF-8 byte order mark is skipped by the lexers, the JSON readers and Go constraints.
- Markdown link destinations are percent-decoded (`my%20file.md`). Zig `@import("x.zon")` resolves beside the importer.
- Rust `use util::X` resolves to `util.rs` when the current module declares `mod util;`, as rustc's 2018 paths do, and gives no edge beside an `extern crate util`.
- Report an empty or truncated `tsconfig.json` or `jsconfig.json` as `SyntaxError`, like other invalid JSONC, rather than the JSON reader's own error.
- Free the lexer's own call and template stacks, so a caller's allocator gets back everything but the tokens.
- Preserve JS template boundaries so interpolation strings cannot become literal import operands.
- Omit guessed default Rust module edges when a path attribute controls the source file.
- Return `InvalidConfig` for malformed JS/TS config roots and resolution field types instead of silently ignoring them.
- Keep absolute reference and config paths unresolved through one repository-relative resolution join instead of interpreting them beside the source or config.
- Parse JSONC configs with JSON-specific comment and comma handling, rejecting source syntax and unterminated comments instead of dropping them.
- Validate whole ZON documents before reading root dependencies, decode quoted fields and multiline strings, and return `InvalidManifest` for malformed input.
- Record every null read once in `graph.unread()`, including resolution passes and assets with manifest declarations disabled.
- Reset reader scratch after every config and preprocessing read, including null results, instead of retaining source buffers across files.
- Release resolution configs and indexes when a scan returns, keeping construction workspaces out of the graph's owned storage.

[Unreleased]: https://github.com/pedronaugusto/gantry/commits/main
