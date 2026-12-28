//! An owned graph. Results are read only and live until deinit.
const build_module = @import("lang/go/build.zig");
const analysis_module = @import("analysis.zig");
const analyze_module = @import("analysis/analyze.zig");
const check_module = @import("rules/check.zig");
const data_module = @import("rules/data.zig");
const diagnostic_module = @import("scan/diagnostic.zig");
const dependency_check_module = @import("rules/dependency_check.zig");
const std = @import("std");
const t = @import("types.zig");
const store = @import("graph/Storage.zig");
const analysis_store = @import("analysis/State.zig");

/// Move this owner; do not copy it and deinitialize it twice.
pub const Graph = enum(usize) {
    _,

    /// What `init` fails with: a path `path.normalize` refuses, or memory.
    pub const InitError = store.InitError;
    /// What `fromEdges` fails with: `InitError`, an endpoint not among the
    /// paths (`UnknownPath`), a zero count (`InvalidCount`), or counts that
    /// merge past `usize` (`CountOverflow`).
    pub const FromEdgesError = store.FromEdgesError;
    /// What `aggregate` fails with.
    pub const AggregateError = store.AggregateError;
    /// What `neighbours` fails with: a pattern sweep refuses, or memory.
    pub const NeighboursError = store.NeighboursError;

    pub fn init(gpa: std.mem.Allocator, node_paths: []const []const u8) InitError!Graph {
        return store.owner(Graph, try store.init(gpa, node_paths));
    }
    /// Copies, validates, sorts and coalesces caller edges. Endpoints must be among paths.
    pub fn fromEdges(gpa: std.mem.Allocator, node_paths: []const []const u8, input_edges: []const t.Edge) FromEdgesError!Graph {
        return store.owner(Graph, try store.fromEdges(gpa, node_paths, input_edges));
    }
    pub fn deinit(g: *Graph) void {
        store.get(g.*).deinit();
        g.* = undefined;
    }
    pub fn paths(g: *const Graph) []const []const u8 {
        return store.get(g.*).paths;
    }
    pub fn edges(g: *const Graph) []const t.Edge {
        return store.get(g.*).edges;
    }
    pub fn dependencies(g: *const Graph) []const t.Dependency {
        return store.get(g.*).dependencies;
    }
    pub fn references(g: *const Graph) []const t.Reference {
        return store.get(g.*).references;
    }
    /// Identifiers and string literals that `Options.tokens` named, ordered
    /// by path and byte offset, each listed once.
    pub fn tokens(g: *const Graph) []const t.Token {
        return store.get(g.*).tokens;
    }
    /// Detectable import and manifest declaration constructs omitted by
    /// lexical recovery, ordered by path and byte offset. These slices
    /// belong to this graph.
    pub fn unsupported(g: *const Graph) []const t.UnsupportedReference {
        return store.get(g.*).unsupported;
    }
    /// Selected files for which the caller returned null, each listed once.
    pub fn unread(g: *const Graph) []const []const u8 {
        return store.get(g.*).unread;
    }
    /// Selected files read but not usable as their format, ordered by path
    /// and offset: each gave the scan nothing from the phase that found it
    /// (a Go file with a bad constraint is in no package, a broken config
    /// is as if absent). A caller that wants such a scan to fail checks
    /// this is empty.
    pub fn invalid(g: *const Graph) []const diagnostic_module.InvalidFile {
        return store.get(g.*).invalid;
    }
    /// Go files with their package, constraint and whether `Options.go_target` selects them.
    pub fn goFiles(g: *const Graph) []const build_module.File {
        return store.get(g.*).go_files;
    }
    /// Membership by exact normalized spelling, including directory nodes in aggregates.
    pub fn contains(g: *const Graph, path: []const u8) bool {
        return store.get(g.*).files.contains(path);
    }
    /// Directory nodes at depth (0 is the root, 1 the first component).
    /// The result is independent of this graph, with no manifest references.
    /// Unsupported imports retain their original source paths and byte offsets.
    /// Directory self edges are retained as coupling within a directory.
    pub fn aggregate(g: *const Graph, gpa: std.mem.Allocator, depth: usize) AggregateError!Graph {
        return store.owner(Graph, try store.get(g.*).aggregate(gpa, depth));
    }
    /// The files one of `patterns` matches and those within `steps` edges of one,
    /// what they depend on and what depends on them, with the edges on the way: what
    /// to draw of a graph too large to look at whole. No steps are those files
    /// alone, and patterns that match none give an empty graph. The result is
    /// independent of this graph, as `aggregate`'s is, and has no references.
    pub fn neighbours(g: *const Graph, gpa: std.mem.Allocator, patterns: []const []const u8, steps: usize) NeighboursError!Graph {
        return store.owner(Graph, try store.get(g.*).neighbours(gpa, patterns, steps));
    }
    /// Analysis owns its results independently of the graph.
    pub fn analyze(g: *const Graph, gpa: std.mem.Allocator) std.mem.Allocator.Error!analysis_module.Analysis {
        return analysis_store.owner(analysis_module.Analysis, try analyze_module.analyze(store.get(g.*), gpa));
    }
    /// Findings borrow graph storage, rule names, required-path strings and
    /// allowances. Keep the graph and those of the caller's rules alive until `Findings.deinit`,
    /// which releases the findings and every transitive finding's chain. A
    /// token rule the graph was not scanned for is `error.UnscannedToken`,
    /// never a silent pass, and a dependency rule on a graph scanned without
    /// manifests is `error.UnscannedManifests`.
    pub fn check(g: *const Graph, gpa: std.mem.Allocator, rules: data_module.Rules) data_module.CheckError!data_module.Findings {
        for (rules.tokens) |rule| if (!store.get(g.*).scannedFor(rule)) return error.UnscannedToken;
        if (rules.dependencies.len > 0 and !store.get(g.*).manifests) return error.UnscannedManifests;
        return check_module.check(dependency_check_module, gpa, g, rules);
    }
};
