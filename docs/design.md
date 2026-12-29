# Design

## Invariants

- Graph, imports and analysis handles each hold the one pointer to their
  allocation, by which nothing can be written. It has one owner; deinit
  releases it and poisons the handle.
- Graph paths are normalized, sorted and unique. Pending edge positions refer to
  those paths. Coalesced edges have positive counts and endpoints in the graph.
- Adjacency offsets start at zero, are monotonic, and end at the target count.
  Every target is a node position; optional labels have one element per target.
  Traversal mark and distance arrays have one element per node.
- Lexer token offsets and ends stay within the source and are ordered. Byte
  classification tables cover every u8 value. Template/control stacks retain
  unmatched openings until their matching closing token.
- The names recovery builds from a file are held to a multiple of its length
  (`src/lang/room.zig`), since a list spells its prefix once and names it with
  every member. A source or Markdown file past it is `SourceTooLarge`, a Maven
  dependency unsupported; a table's name is stored once for its declarations.
- No reader's call stack grows with a file's nesting. Lexers and recovery keep
  explicit stacks; `build.zig.zon` goes to std's recursive parser only after a
  token pass holds its nesting to 128 deep. It is read from the syntax tree, as
  Zig reads it: no number is lowered, and a field gantry does not read is parsed
  and no more.
- A scan's recovery slots correspond one to one with graph paths. Cached data
  belongs to graph storage; temporary read and resolution buffers do not escape.
- Progress changes clear the previous byte offset. Diagnostic failure data is
  copied before temporary storage is freed and records the first failure only.
- JSON/report escaping validates UTF-8 before emitting text. Report node
  positions refer to the graph's sorted paths; findings borrow live graph data.

## Readers

Each language has one reader in `src/lang/`, which yields a file's `Recovery`
(references with kind and liveness, and the constructs it cannot read) and, when
token rules ask, the units of its tokens to an `Observer`. The vocabulary
(`src/frontend.zig`, the namespace `gantry.frontend`) is below everything else
and imports only std. Resolution of a reference to files stays in the core,
which knows the selected paths. A frontend listed in `Options.frontends` reads
its language in the core reader's place, through the same vocabulary, in every
pass. A pass that needs what the vocabulary has no word for (Go's constraints
and package name, Rust's `#![cfg(test)]`, Python's `__all__`) takes that alone
from the core's own tokens.

Zig is read from std's own tokenizer, with no parse tree: gantry needs the
imports, which of them only tests reach, and the units of a token rule, and
std's parser and lowering cost several times as much for the same answer. What
a call resolves to is a linter's question. A token rule's observer gets words (a
name, keyword or number), strings and punctuation, with an `@"name"` as one word
and an operator whole, and the unit before each, which is all one reads.

## Rules and findings

A rule is data the caller hands in, and a finding is one `Violation` whichever
rule made it. It names the rule, the reason, the severity and the `because` its
rule carries, and points at its evidence: an edge, a reference, a token, a
declaration, a path, an allowance, a count. Where a finding lies
(`Violation.location`) and what it says are read off that evidence in one place,
so text, Markdown, JSON and SARIF cannot tell different stories about it.

Severity is SARIF's scale: `error`, `warning`, `note`. `check` reports every
finding and stops nothing by severity; what fails a build is the caller's word
(`Findings.count`), and the program's is that an `error` does.

**The import's line.** A scan turns each reference's offset into a line and a
byte column while it still holds the file, from a table of the lines up to the
last reference, and nothing is built for a file with none. An edge keeps the
place of its first occurrence, the one with the lowest offset, so merging gives
the same edge in any order. A caller's own edge has a place only where the
caller gave one, and an aggregate's has none: it stands for many files.

**Allowances shrink.** An allowance is matched by path patterns, takes a reason,
and is reported (`stale`) when it exempts nothing: when no edge it matches would
have been a finding of a rule it names or, for a rule that follows chains, lies
on a chain the rule would have followed. Without that a fixed import leaves its
exemption behind, and the next one like it passes unseen. There is no separate
file of known violations. A project taking gantry up writes the edges it has not
fixed as allowances on exact paths, or holds a rule at `warning` until it is
met; a generated list would be a second kind of exemption with nobody's reason
on it, and it would hide a cycle as easily as an import.

**Cycles are a rule like any other.** A cycle rule names the files a cycle must
pass through and the kinds it follows, and takes allowances. Each strongly
connected component of what is left gives one finding, its shortest cycle: among
those of that length the one with the lowest start, then the lowest path at each
step. That needs one walk a file, each bounded by the best length so far; a file
is taken out once it was tried, and what that leaves on no cycle goes with it,
so a long ring costs one walk. `Analysis.cycles` shows its witnesses by the same
search.

**Groups by one pattern.** Features that may not import each other are one
pattern, `src/features/*`: a file's group is the shortest leading part of its
path the pattern matches, less the extension when that part is the file itself,
so `cart.zig` and `cart/` are one. Written as pairs of forbidden edges the rule
would grow with the square of the features, and miss the one added last.

**Rules about a file.** That every file has a layer belongs to the layers
(`OrderedLayers.covers`), since only they know what a layer is. What a file must
import, and how many files may import it, are rules of their own: their findings
are a file with nothing to point at, or with a count.

**Neighbours are a graph.** `Graph.neighbours` gives the files within some steps
of those a pattern names, as an independent graph, as `aggregate` does for
directories. Every report then draws it with no option of its own.

## The program

`gantry` reads `gantry.toml`, walks the files under it and checks them. It is an
executable of its own over the public module, in `src/program.zig` and
`src/program/`; ensign reads its command line and strand its configuration.
Both are lazy dependencies, asked for only when gantry is the package being
built or when a build asks for the program by name (`program` in `build.zig`), so
a project that uses the library fetches neither.

The configuration's tables are the fields of `rules.Rules` and `Options` by the
same names, so there is one vocabulary to learn. Most lists decode into the
library's own types. Where one of those has a field a file cannot mean, such as
`Allow.at`, or that the rule would ignore, such as `from` in `nothing_imports`,
the file has a type without it, so writing the key is a mistake and not a
silence. The build holds the two together: a field the library gains and a file
cannot say does not compile. TOML, because the file is written by hand in projects of any language,
and wants comments. A mistake is named with the file, the line, and what may
stand there: the keys and values are listed from the types themselves. An
allowance for a rule that does not exist is a mistake in the file, not a finding.

The files are what the `.gitignore` files under the root leave, less what
`files.exclude` names; a user's own ignore file and those above the root do not
count, so the same tree gives the same files on every machine. A file
gantry cannot read as its language ends the run with 2 after the report: a check
that skipped a file has not held it to anything.

## Semantic domains and public modules

`Edge.count` is an aegis `ReferenceCount`; checked addition maps overflow to
`CountOverflow`. Pending scan endpoints and the path index use one `NodeId`
domain. Importing a node ID does not prove membership in a particular graph:
construction validates sorted paths and coalescing checks endpoint bounds.
Diagnostic progress and output use `ByteOffset`, distinct from occurrence
counts. Recovery offsets remain source-local until explicitly imported into
progress. IDs and counts retain the original scalar layout. Named domain markers keep
compiler diagnostics stable; compile-fail checks match semantic type errors
without host paths or generated anonymous-struct numbers.

`gantry` is one module. Its concerns (`rules`, `manifests`, `path`, `report`,
`zig_build` and `frontend`) are namespaces of it, beside the graph, analysis, scan and import
declarations the root names directly: no concern has a dependency a user should
not fetch, and Zig compiles only what a program uses, so separate modules would
buy nothing but a second path to the same declaration. The source layers inside
it are what `ci/layers.zig` enforces, with aegis, sweep and xenoglyph below.

The reports write their JSON strings themselves. A report names files, and a
path may hold bytes that are not UTF-8. A JSON encoder has to refuse those; a
report has to be written, so each such byte becomes U+FFFD.

## Raw-site decisions

- Pending coalescing adds occurrences with the count's checked `add`; overflow
  is impossible within the bound `pending.len` puts on the total, and the
  paired scan workload covers the loop.
- Adjacency and SCC/directory traversal keep raw array indexes in measured
  loops. Construction checks node/target representation limits; offsets,
  targets, labels, marks and distances follow the invariants above.
  These are validated adjacency kernels, not public IDs.
- Lexer/parser offsets and cursor arithmetic address one bounded source
  slice. No unit conversion or independently supplied ID meets them there.
  Parsers validate their format and retain the existing fuzz targets.
- Graph, Analysis, Imports and immutable slice-result handles hold a pointer
  to storage that is gantry's own: one allocation owns their storage. They are not
  copyable IDs. Explicit deinit and borrow lifetimes stay with the existing
  owners; published aegis scalar types do not add lifetime proof.
- Progress has one synchronous scan owner. It borrows a path only until
  failure capture copies it; Diagnostics owns that copy across cleanup.
- The contracts in the code are checked in every build
  (`aegis.assert.invariant`), those of the hot loops among them: past a broken
  one gantry would go on to an answer, and a wrong graph looks like a right one. A site becomes a debug
  assertion only where a measurement shows what the check costs.
- Raw extraction for formatting and constant/bounds comparisons is a scalar
  observation; no different domain participates. The std Io directory limit
  and reader API remain the OS boundary vocabulary.

## Adoption gate

`ci/preflight.json` lists all Zig source roots through `glint_paths`, including
benchmarks, examples and CI programs, and sets the package's amendments in its
`glint` object: P003, A001, A004 and Z026 gate. A004 holds the adopted ID, count and
checked-integer domains; there are no test or benchmark exclusions. A site
glint cannot resolve is not a pass, so a raw extraction a gating rule cannot
see through is written as the domain's own operation (`compare`, `add`,
`!= .fromRaw(0)`) rather than suppressed. Every other rule keeps preflight's
family weight.
