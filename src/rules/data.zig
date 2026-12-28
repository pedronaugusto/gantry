//! Rules and findings as data: what a caller hands to a check and what the
//! check hands back.
const std = @import("std");
const sweep = @import("sweep");
const t = @import("../types.zig");
const patterns_module = @import("patterns.zig");

/// How much a finding weighs, on SARIF's scale. `check` reports every finding
/// alike; what fails a build is the caller's word (`Findings.count`).
pub const Severity = enum { note, warning, @"error" };
pub const Layer = struct { name: []const u8, patterns: []const []const u8 };
pub const OrderedLayers = struct {
    name: []const u8,
    layers: []const Layer,
    /// The layer of a path no pattern names; unused when `transitive`.
    default_layer: usize = 0,
    /// Follow chains of any length, as import-linter's layers contract
    /// does: a path no pattern names has no layer and chains pass through
    /// it, and each layered file reports, for each higher layer one of its
    /// chains reaches through unlayered files alone, the shortest such
    /// chain. A chain through another layered file is that file's.
    transitive: bool = false,
    /// The files that must have a layer, as a path pattern: each it matches that
    /// no layer names is a finding of its own. Null asks it of none.
    covers: ?[]const u8 = null,
    /// Why the rule is there, for whoever meets its finding.
    because: []const u8 = "",
    severity: Severity = .@"error",
};
pub const EdgeRule = struct {
    name: []const u8,
    from: []const u8 = "**",
    to: []const u8 = "**",
    /// The edges this rule restricts, or a transitive rule follows.
    kind: ?t.Kind = null,
    /// In `forbidden`, restrict chains of any length: each file matching
    /// `from` from which edges lead, through any files, to one matching
    /// `to` reports the shortest such chain. An allowance for the rule
    /// takes its edges out of the chains. `nothing_imports` is already
    /// transitive: every chain into a file ends in an edge into it.
    transitive: bool = false,
    /// Why the rule is there, for whoever meets its finding.
    because: []const u8 = "",
    severity: Severity = .@"error",
};
/// Files that must be reachable: every file matching `files` that no
/// chain from an entry reaches, and that is no entry itself, reports.
/// An orphan, with no edges at all, is unreachable unless it is an entry.
pub const Reachable = struct {
    name: []const u8,
    /// Path patterns of the files the chains start from.
    entries: []const []const u8,
    files: []const u8 = "**",
    /// The edges chains follow; null follows every kind.
    kind: ?t.Kind = null,
    /// Why the rule is there, for whoever meets its finding.
    because: []const u8 = "",
    severity: Severity = .@"error",
};
/// Every file `from` matches must import a file `to` matches or name one of
/// `targets`: every command its registry, every test the test support. A file
/// `to` matches is asked nothing.
pub const MustImport = struct {
    name: []const u8,
    from: []const u8 = "**",
    /// Path patterns of the files that will do.
    to: []const []const u8 = &.{},
    /// Raw import names that will do, as `ReferenceRule.target`: a package or
    /// module the graph holds no file of.
    targets: []const []const u8 = &.{},
    /// The edges and imports that count; null counts every kind.
    kind: ?t.Kind = null,
    /// Let a chain of any length do, to a file `to` matches or one that names
    /// a target.
    transitive: bool = false,
    /// Path patterns of files left out of the rule.
    except_from: []const []const u8 = &.{},
    /// Why the rule is there, for whoever meets its finding.
    because: []const u8 = "",
    severity: Severity = .@"error",
};
/// How many distinct files each file `files` matches may import, or be imported
/// by, counting the `others` alone and never the file itself.
pub const Limit = struct {
    name: []const u8,
    files: []const u8 = "**",
    others: []const u8 = "**",
    /// The edges counted; null counts every kind.
    kind: ?t.Kind = null,
    /// The least files that import it: 2 for what is only there to be shared.
    min_dependents: usize = 0,
    /// The most files that import it, and the most it imports; null for no limit.
    max_dependents: ?usize = null,
    max_dependencies: ?usize = null,
    /// Why the rule is there, for whoever meets its finding.
    because: []const u8 = "",
    severity: Severity = .@"error",
};
/// Files of one group may not import files of another. A file's group is the
/// shortest leading part of its path a pattern of `groups` matches; where that is
/// the file itself its extension is left out, so with `src/features/*` the file
/// `src/features/cart.zig` and those under `src/features/cart/` are one group. A
/// file no pattern reaches is in no group, and may import any and be imported by
/// all.
pub const Independent = struct {
    name: []const u8,
    /// Path patterns, each naming many groups at once.
    groups: []const []const u8,
    /// The edges restricted; null restricts every kind.
    kind: ?t.Kind = null,
    /// Restrict every chain from one group to another through files of none,
    /// not just the edges between them: one finding for each file and group it
    /// reaches, with the shortest chain as `Violation.chain`.
    transitive: bool = false,
    /// Why the rule is there, for whoever meets its finding.
    because: []const u8 = "",
    severity: Severity = .@"error",
};
/// No cycle of the rule's edges may pass through its files. Files that all
/// reach each other make one finding, whose chain is their shortest such cycle
/// from the lowest of the rule's files on it, back to that file: once it is
/// broken the next one shows.
pub const CycleRule = struct {
    name: []const u8,
    /// The files a cycle must pass through one of to be reported.
    files: []const u8 = "**",
    /// The edges a cycle is made of; null follows every kind. An allowance
    /// for the rule takes its edges out.
    kind: ?t.Kind = null,
    /// Why the rule is there, for whoever meets its finding.
    because: []const u8 = "",
    severity: Severity = .@"error",
};
/// An allowance exempts an edge from just the named rule: one of `ordered`,
/// `forbidden`, `nothing_imports`, `independent` or `cycles`. Every other rule is about a file
/// or a name, and says itself what it leaves out. A layer name here means
/// OrderedLayers.name.
///
/// One that exempts nothing is a finding of its own (`stale`), so a list of them
/// only shrinks: no edge it matches would have been a finding of the rule or, for
/// a rule that follows chains, been on one the rule looks for.
pub const Allow = struct {
    rule: []const u8,
    from: []const u8 = "**",
    to: []const u8 = "**",
    kind: ?t.Kind = null,
    /// Why the edge may stay.
    because: []const u8 = "",
    /// Where the allowance is written, for a caller that knows, such as one
    /// that read it from a file: a finding about it lies there.
    at: ?Location = null,
};
/// The lists of `Rules` whose rules an allowance can name.
pub const allowing = [_][]const u8{ "ordered", "forbidden", "nothing_imports", "independent", "cycles" };
pub const ReferenceRule = struct {
    name: []const u8,
    from: []const u8 = "**",
    target: []const u8 = "**",
    member: ?[]const u8 = null,
    /// Filter raw spellings, then optionally match the normalized path relative
    /// to the importer. This can restrict even an import of a missing file.
    suffix: ?[]const u8 = null,
    relative: bool = false,
    /// false covers every import, true just those not resolved to files.
    unresolved_only: bool = false,
    kind: ?t.Kind = null,
    except_targets: []const []const u8 = &.{},
    except_from: []const []const u8 = &.{},
    /// Why the rule is there, for whoever meets its finding.
    because: []const u8 = "",
    severity: Severity = .@"error",
};
pub const Required = struct {
    name: []const u8,
    paths: []const []const u8,
    /// Why the rule is there, for whoever meets its finding.
    because: []const u8 = "",
    severity: Severity = .@"error",
};
/// Tokens only their owners may spell: identifiers, or the values of
/// string literals after their escapes. Comments and character literals
/// never match. Each of `tokens` is exact, or a pattern where `*` matches
/// any run of bytes and `?` one byte. A scan records occurrences only for
/// the rules passed in `Options.tokens`.
pub const TokenRule = struct {
    name: []const u8,
    kind: t.Token.Kind = .identifier,
    tokens: []const []const u8 = &.{},
    /// Adjacent code tokens, ignoring whitespace and comments. Each element
    /// is one token pattern (`*`, `?`); strings never stand for code.
    sequences: []const []const []const u8 = &.{},
    /// Path patterns, as layers use them, of the files that may spell them.
    owners: []const []const u8 = &.{},
    /// Why the rule is there, for whoever meets its finding.
    because: []const u8 = "",
    severity: Severity = .@"error",

    /// Whether one of `tokens` matches `text`.
    pub fn names(r: TokenRule, text: []const u8) sweep.PatternError!bool {
        for (r.tokens) |token| if (try patterns_module.matchesToken(token, text)) return true;
        return false;
    }
};
/// Imports joined to the manifests that govern them: for a source file,
/// the manifests of its ecosystem in the nearest directory at or above it
/// that has one (npm `package.json`, `pyproject.toml`, `Cargo.toml`,
/// `go.mod`, `build.zig.zon`, a `.nimble`, `pom.xml` or `build.gradle`).
pub const DependencyRule = struct {
    name: []const u8,
    /// The source files whose imports count, by path pattern.
    from: []const u8 = "**",
    /// Report an import of a package its manifests do not declare.
    undeclared: bool = true,
    /// Report a declaration of these scopes that no file its manifest
    /// governs imports.
    unused: []const t.Dependency.Scope = &.{.runtime},
    /// Package names never reported, as token patterns (`*`, `?`):
    /// tools run by name, plugins, a builtin a newer release added.
    ignore: []const []const u8 = &.{},
    /// Imports whose package has another name: `.{ .import = "yaml",
    /// .package = "PyYAML" }`, `.{ .import = "com.google.common", .package
    /// = "com.google.guava:guava" }`.
    names: []const Name = &.{},
    /// Why the rule is there, for whoever meets its finding.
    because: []const u8 = "",
    severity: Severity = .@"error",

    pub const Name = struct { import: []const u8, package: []const u8 };
};
pub const Rules = struct {
    ordered: []const OrderedLayers = &.{},
    forbidden: []const EdgeRule = &.{},
    allowed: []const Allow = &.{},
    /// Like forbidden with an implicit from = **.
    nothing_imports: []const EdgeRule = &.{},
    /// Files kept apart by group: features that may not import each other.
    independent: []const Independent = &.{},
    references: []const ReferenceRule = &.{},
    required: []const Required = &.{},
    reachable: []const Reachable = &.{},
    /// Files that must import something.
    must_import: []const MustImport = &.{},
    /// How many files a file may import, or be imported by.
    limits: []const Limit = &.{},
    /// Undeclared and unused dependencies; the graph must have been
    /// scanned with manifests.
    dependencies: []const DependencyRule = &.{},
    /// Tokens outside their owners' files; the graph must have been scanned
    /// with the same rules in `Options.tokens`.
    tokens: []const TokenRule = &.{},
    /// Cycles, which are permitted unless a rule here says otherwise:
    /// `&.{.{ .name = "no cycles" }}` permits none.
    cycles: []const CycleRule = &.{},
};
/// A file and, where gantry knows one, a place in it.
pub const Location = struct {
    /// The file from the graph's root, empty for a finding about none.
    path: []const u8,
    at: ?t.Position = null,
};
/// A count and the limit it is under or over.
pub const Measure = struct { count: usize, limit: usize };
/// A finding. Its evidence points into the graph's own records, so a
/// finding stays small whichever rule made it; field access reads the
/// same through the pointers.
pub const Violation = struct {
    rule: []const u8,
    reason: Reason,
    /// Its rule's severity, and its rule's reason for being, empty for none.
    severity: Severity = .@"error",
    because: []const u8 = "",
    /// The edge a direct rule restricts, or a chain's first edge.
    edge: ?*const t.Edge = null,
    /// A restricted reference, or an undeclared import.
    reference: ?*const t.Reference = null,
    /// A token outside its owners' files.
    token: ?*const t.Token = null,
    /// The file a rule about files reports, a missing required path, the file a chain
    /// ends in, or the manifest an undeclared import was looked up in.
    path: ?[]const u8 = null,
    /// An unused declaration.
    dependency: ?*const t.Dependency = null,
    /// The files counted, and the limit they are outside of.
    measure: ?Measure = null,
    /// An allowance that exempts nothing. It points into the caller's rules.
    allowance: ?*const Allow = null,
    /// The package an undeclared import names, as a slice of its spelling.
    package: ?[]const u8 = null,
    /// The witness of a transitive or cycle rule, its first file to its last;
    /// empty for every other finding. It lives as long as its `Findings`.
    chain: []const []const u8 = &.{},

    /// Where the finding lies, for every report alike: the file it is about,
    /// and the import, name or token in it. A chain lies where it starts.
    pub fn location(v: Violation) Location {
        if (v.reference) |r| return .{ .path = r.from, .at = if (r.line > 0) .{ .offset = r.offset, .line = r.line, .column = r.column } else null };
        if (v.token) |k| return .{ .path = k.path, .at = .{ .offset = k.offset, .line = k.line, .column = k.column } };
        if (v.dependency) |d| return .{ .path = d.manifest };
        if (v.edge) |e| return .{ .path = e.from, .at = e.at };
        if (v.allowance) |allow| return allow.at orelse .{ .path = "" };
        return .{ .path = v.path orelse "" };
    }

    pub const Reason = enum {
        /// An edge or chain from a layer to a higher one.
        upward,
        /// An edge or chain a forbidden rule names.
        forbidden,
        /// An edge into a file `nothing_imports` names.
        entry,
        /// A file `OrderedLayers.covers` matches and no layer names.
        unlayered,
        /// An edge or chain from one group to another.
        sibling,
        /// A reference a reference rule restricts.
        reference,
        /// A required path the graph lacks.
        missing,
        /// A cycle, with its closed path as the chain and its first edge.
        cycle,
        /// A token outside its owners' files.
        token,
        /// A file no chain from an entry reaches.
        unreached,
        /// A file that imports nothing a `MustImport` rule asks for.
        unmet,
        /// A file imported by fewer or more files than its limits.
        dependents,
        /// A file that imports more files than its limit.
        dependencies,
        /// An import of a package its manifests do not declare.
        undeclared,
        /// A declaration no import uses.
        unused,
        /// An allowance that exempts nothing. Its finding has the name of the
        /// rule it is for, its own `because`, and that rule's severity: `error`
        /// when no rule has the name.
        stale,
    };
};
/// A check's findings and the chains of those that have one, owned until
/// `deinit`. Move this owner; do not copy it and deinitialize it twice.
pub const Findings = struct {
    gpa: std.mem.Allocator,
    list: []const Violation,
    /// Every chain, one block in finding order.
    chains: []const []const u8,

    /// In rule order, each rule's in graph order, then the stale allowances in
    /// theirs.
    pub fn items(f: *const Findings) []const Violation {
        return f.list;
    }
    /// How many weigh `severity` or more: `count(.@"error") > 0` is what
    /// fails a build that lets warnings pass.
    pub fn count(f: *const Findings, severity: Severity) usize {
        var n: usize = 0;
        for (f.list) |v| n += @intFromBool(@backingInt(v.severity) >= @backingInt(severity));
        return n;
    }
    pub fn deinit(f: *Findings) void {
        f.gpa.free(f.chains);
        f.gpa.free(f.list);
        f.* = undefined;
    }
};
/// A pattern a check refuses.
pub const Refusal = struct {
    /// The rule it is of, or the rule an allowance names.
    rule: []const u8,
    /// The pattern, the very slice the rules hold; the first part of a code
    /// sequence; or empty for a sequence of no parts and a token rule whose kind
    /// is `sequence`, which no rule can have.
    pattern: []const u8,
    cause: error{ InvalidPattern, PatternTooLong },
};
/// What `check` fails with: a token rule the graph was not scanned for, a
/// dependency rule on a graph scanned without manifests, a pattern sweep
/// refuses (`InvalidPattern`, `PatternTooLong`), or memory.
pub const CheckError = error{ UnscannedToken, UnscannedManifests, InvalidPattern, PatternTooLong, OutOfMemory };
/// Findings, appended in place to `items`, and their chains gathered
/// into one block that `Findings` owns.
pub const Collector = struct {
    gpa: std.mem.Allocator,
    items: std.ArrayList(Violation) = .empty,
    chains: std.ArrayList([]const u8) = .empty,
    /// Where each chain lies in `chains`, by finding.
    spans: std.ArrayList(struct { finding: usize, start: usize, len: usize }) = .empty,
    /// A finding of `rule`, any rule type of `Rules`, on `evidence`: the
    /// fields of a `Violation` that point at what it found.
    pub fn append(f: *Collector, rule: anytype, reason: Violation.Reason, evidence: anytype) error{OutOfMemory}!void {
        var v: Violation = .{ .rule = rule.name, .reason = reason, .severity = rule.severity, .because = rule.because };
        inline for (@typeInfo(@TypeOf(evidence)).@"struct".field_names) |name| @field(v, name) = @field(evidence, name);
        try f.items.append(f.gpa, v);
    }
    /// `append`, with the paths at `nodes` as the finding's chain.
    pub fn appendChain(f: *Collector, rule: anytype, reason: Violation.Reason, evidence: anytype, paths: []const []const u8, nodes: []const u32) error{OutOfMemory}!void {
        try f.spans.append(f.gpa, .{ .finding = f.items.items.len, .start = f.chains.items.len, .len = nodes.len });
        for (nodes) |node| try f.chains.append(f.gpa, paths[node]);
        try f.append(rule, reason, evidence);
    }
    pub fn finish(f: *Collector) error{OutOfMemory}!Findings {
        const block = try f.chains.toOwnedSlice(f.gpa);
        errdefer f.gpa.free(block);
        const items = try f.items.toOwnedSlice(f.gpa);
        for (f.spans.items) |span| items[span.finding].chain = block[span.start..][0..span.len];
        f.spans.deinit(f.gpa);
        return .{ .gpa = f.gpa, .list = items, .chains = block };
    }
    pub fn deinit(f: *Collector) void {
        f.items.deinit(f.gpa);
        f.chains.deinit(f.gpa);
        f.spans.deinit(f.gpa);
        f.* = undefined;
    }
};
