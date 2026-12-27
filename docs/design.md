# Design

## Invariants

- Graph, imports and analysis handles identify live, aligned allocations. Each
  allocation has one owner; deinit poisons it before releasing its storage.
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
- Opaque Graph, Analysis, Imports and immutable slice-result handles are
  safe-type internals: one allocation owns their storage. They are not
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
