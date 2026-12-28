//! Public rule data and checking over an owned graph.
const data = @import("rules/data.zig");
const check = @import("rules/check.zig");
const patterns = @import("rules/patterns.zig");
/// How much a rule's findings weigh: `note`, `warning` or `error`.
pub const Severity = data.Severity;
/// A named set of path patterns in an ordered layer rule.
pub const Layer = data.Layer;
/// Layers lowest first: a file may import its own layer or lower ones.
pub const OrderedLayers = data.OrderedLayers;
/// A restriction on edges from one pattern to another, direct or transitive.
pub const EdgeRule = data.EdgeRule;
/// An exception to a named restriction.
pub const Allow = data.Allow;
/// The lists of `Rules` whose rules an allowance can name.
pub const allowing = data.allowing;
/// A restriction on raw references, resolved or not.
pub const ReferenceRule = data.ReferenceRule;
/// Paths that must be in the graph.
pub const Required = data.Required;
/// Files every one of which some chain from an entry must reach.
pub const Reachable = data.Reachable;
/// Files that must import something.
pub const MustImport = data.MustImport;
/// How many files a file may import, or be imported by.
pub const Limit = data.Limit;
/// A count and the limit it is outside of.
pub const Measure = data.Measure;
/// Groups of files that may not import each other.
pub const Independent = data.Independent;
/// Files no cycle may pass through.
pub const CycleRule = data.CycleRule;
/// Imports checked against the manifests that govern their files.
pub const DependencyRule = data.DependencyRule;
/// Identifiers, string values or code token sequences only owners may spell.
pub const TokenRule = data.TokenRule;
/// Every restriction `Graph.check` applies, in rule order.
pub const Rules = data.Rules;
/// One finding: its rule, reason and what it is about.
pub const Violation = data.Violation;
/// Where a finding lies: its file, and the place in it.
pub const Location = data.Location;
/// The owned findings of one check.
pub const Findings = data.Findings;
/// What `Graph.check` fails with.
pub const CheckError = data.CheckError;
/// The first pattern of some rules `Graph.check` would refuse, with its rule: what
/// a caller that reads rules from a file says is wrong with them.
pub const refused = check.refused;
/// A pattern a check refuses.
pub const Refusal = data.Refusal;
/// Whether a path pattern matches a path.
pub const matches = patterns.matches;
/// Whether a token pattern matches a token's text.
pub const matchesToken = patterns.matchesToken;
/// The dialects a rule's patterns are read in: `path`, `name` and `token`.
pub const Dialect = patterns.Dialect;
/// Patterns compiled once in gantry's dialects, owned by the supplied arena.
pub const Globs = patterns.Globs;
/// A compiled pattern returned by `Globs.get`.
pub const Pattern = @import("sweep").Pattern;
/// Errors when compiling patterns in gantry's dialects.
pub const CompileError = @import("sweep").CompileError;
/// Whether any compiled pattern matches the text.
pub const anyOf = patterns.anyOf;
/// Whether a path pattern names one literal path.
pub const literal = patterns.literal;
