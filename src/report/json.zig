//! JSON for a graph and its findings, SARIF 2.1.0 for findings, and the
//! byte escapes every report shares.
//!
//! The strings are written here and not by a JSON package: a report names
//! files, and a path may hold bytes that are not UTF-8. A JSON encoder has to
//! refuse those; a report has to be written, so each such byte is U+FFFD.
const graph_module = @import("../graph.zig");
const data_module = @import("../rules/data.zig");
const std = @import("std");
const t = @import("../types.zig");
const Graph = graph_module.Graph;
const Violation = data_module.Violation;
const Writer = std.Io.Writer;
const diagnostic_module = @import("../scan/diagnostic.zig");
/// What writing a report fails with: the writer's error (`Writer.Error`),
/// or memory.
pub const Error = error{ WriteFailed, OutOfMemory };

/// The length of the UTF-8 sequence that starts at `s[i]`, or null for a
/// byte that starts no valid one (overlong forms and surrogates included).
pub fn sequence(s: []const u8, i: usize) ?usize {
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return null;
    if (i + n > s.len) return null;
    if (!std.unicode.utf8ValidateSlice(s[i..][0..n])) return null;
    return n;
}

/// A JSON string. A byte that is not UTF-8 is written as U+FFFD.
pub fn string(w: *Writer, s: []const u8) Writer.Error!void {
    try w.writeByte('"');
    try body(w, s);
    try w.writeByte('"');
}

fn body(w: *Writer, s: []const u8) Writer.Error!void {
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            0...0x08, 0x0b, 0x0c, 0x0e...0x1f => try w.print("\\u{x:0>4}", .{c}),
            0x20...0x21, 0x23...0x5b, 0x5d...0x7f => try w.writeByte(c),
            else => if (sequence(s, i)) |n| {
                try w.writeAll(s[i..][0..n]);
                i += n;
                continue;
            } else try w.writeAll("\\ufffd"),
        }
        i += 1;
    }
}

/// The graph's nodes and edges with the findings, in one JSON object:
///
///     {"format": "gantry", "version": 1,
///      "nodes": [{"path"}],
///      "edges": [{"from", "to", "kind", "count", "at"?}],
///      "findings": [{"rule", "reason", "severity", "because"?, "edge"?,
///                    "reference"?, "token"?, "path"?, "dependency"?,
///                    "package"?, "chain"?, "measure"?,
///                    "allowance"?}]}
///
/// Nodes and edges are in the graph's order (by path, then target and
/// kind), findings in the order given. A finding carries only the fields
/// its rule set: `edge` as an edge, `reference` as {"from", "name",
/// "offset", "line"?, "column"?, "member"?, "resolved", "kind"}, `token` as {"path", "kind",
/// "text", "offset", "line", "column"} (a byte column), `dependency` as
/// {"manifest", "name", "requirement", "source", "group", "origin",
/// "scope"}, `chain` as paths,
/// `measure` as {"count", "limit"}, and `allowance` as {"from", "to", "kind"?,
/// "path"?, "at"?}, its patterns and where it is written. An edge's `at` is the first reference
/// that made it, {"offset", "line", "column"}. Offsets and columns are bytes. `version` changes
/// only when a field changes meaning or goes away.
pub fn json(w: *Writer, graph: *const Graph, findings: []const Violation) Writer.Error!void {
    try w.writeAll("{\n  \"format\": \"gantry\",\n  \"version\": 1,\n  \"nodes\": [");
    for (graph.paths(), 0..) |p, i| {
        try w.writeAll(if (i == 0) "\n    {\"path\": " else ",\n    {\"path\": ");
        try string(w, p);
        try w.writeByte('}');
    }
    try w.writeAll(if (graph.paths().len == 0) "],\n  \"edges\": [" else "\n  ],\n  \"edges\": [");
    for (graph.edges(), 0..) |e, i| {
        try w.writeAll(if (i == 0) "\n    " else ",\n    ");
        try edge(w, e);
    }
    try w.writeAll(if (graph.edges().len == 0) "],\n  \"findings\": [" else "\n  ],\n  \"findings\": [");
    for (findings, 0..) |f, i| {
        try w.writeAll(if (i == 0) "\n    {\"rule\": " else ",\n    {\"rule\": ");
        try string(w, f.rule);
        try w.print(", \"reason\": \"{s}\", \"severity\": \"{s}\"", .{ @tagName(f.reason), @tagName(f.severity) });
        if (f.because.len > 0) {
            try w.writeAll(", \"because\": ");
            try string(w, f.because);
        }
        if (f.edge) |e| {
            try w.writeAll(", \"edge\": ");
            try edge(w, e.*);
        }
        if (f.reference) |r| {
            try w.writeAll(", \"reference\": {\"from\": ");
            try string(w, r.from);
            try w.writeAll(", \"name\": ");
            try string(w, r.name);
            try w.print(", \"offset\": {d}", .{r.offset});
            if (r.line > 0) try w.print(", \"line\": {d}, \"column\": {d}", .{ r.line, r.column });
            if (r.member) |m| {
                try w.writeAll(", \"member\": ");
                try string(w, m);
            }
            try w.print(", \"resolved\": {}, \"kind\": \"{s}\"}}", .{ r.resolved, @tagName(r.kind) });
        }
        if (f.token) |k| {
            try w.writeAll(", \"token\": {\"path\": ");
            try string(w, k.path);
            try w.print(", \"kind\": \"{s}\", \"text\": ", .{@tagName(k.kind)});
            try string(w, k.text);
            try w.print(", \"offset\": {d}, \"line\": {d}, \"column\": {d}}}", .{ k.offset, k.line, k.column });
        }
        if (f.path) |p| {
            try w.writeAll(", \"path\": ");
            try string(w, p);
        }
        if (f.dependency) |d| {
            try w.writeAll(", \"dependency\": {\"manifest\": ");
            try string(w, d.manifest);
            inline for (.{ "name", "requirement", "source", "group" }) |field| {
                try w.writeAll(", \"" ++ field ++ "\": ");
                try string(w, @field(d, field));
            }
            try w.print(", \"origin\": \"{s}\", \"scope\": \"{s}\"}}", .{ @tagName(d.origin), @tagName(d.scope()) });
        }
        if (f.package) |p| {
            try w.writeAll(", \"package\": ");
            try string(w, p);
        }
        if (f.chain.len > 0) {
            try w.writeAll(", \"chain\": [");
            for (f.chain, 0..) |p, j| {
                if (j > 0) try w.writeAll(", ");
                try string(w, p);
            }
            try w.writeByte(']');
        }
        if (f.measure) |m| try w.print(", \"measure\": {{\"count\": {d}, \"limit\": {d}}}", .{ m.count, m.limit });
        if (f.allowance) |allow| try allowance(w, allow.*);
        try w.writeByte('}');
    }
    try w.writeAll(if (findings.len == 0) "]\n}\n" else "\n  ]\n}\n");
}

fn edge(w: *Writer, e: t.Edge) Writer.Error!void {
    try w.writeAll("{\"from\": ");
    try string(w, e.from);
    try w.writeAll(", \"to\": ");
    try string(w, e.to);
    try w.print(", \"kind\": \"{s}\", \"count\": {d}", .{ @tagName(e.kind), e.count.raw() });
    if (e.at) |at| try position(w, at);
    try w.writeByte('}');
}

fn position(w: *Writer, at: t.Position) Writer.Error!void {
    try w.print(", \"at\": {{\"offset\": {d}, \"line\": {d}, \"column\": {d}}}", .{ at.offset, at.line, at.column });
}

fn allowance(w: *Writer, allow: data_module.Allow) Writer.Error!void {
    try w.writeAll(", \"allowance\": {\"from\": ");
    try string(w, allow.from);
    try w.writeAll(", \"to\": ");
    try string(w, allow.to);
    if (allow.kind) |kind| try w.print(", \"kind\": \"{s}\"", .{@tagName(kind)});
    if (allow.at) |place| {
        try w.writeAll(", \"path\": ");
        try string(w, place.path);
        if (place.at) |at| try position(w, at);
    }
    try w.writeByte('}');
}

pub const SarifOptions = struct {
    /// Written before every path in a location: where the scanned root
    /// sits in the repository, ending in `/`, or empty for its top.
    uri_prefix: []const u8 = "",
};

/// Findings as a SARIF 2.1.0 log of one run, for GitHub code scanning and
/// other SARIF readers. Each rule name is a rule id, listed once in name
/// order with its `because` as its description; each finding is a result of
/// its severity at the file it is about, in the order given, and at its line
/// where `Violation.location` has one: a finding about no file, a stale
/// allowance whose place is not known, has no location. SARIF's columns are Unicode code
/// points, which only the file's bytes give: with `read(scratch, io, context,
/// path)` as `scan` takes it, each file a finding has an offset in is read
/// once for them, and without a reader (`read` null, `context` `{}`) no
/// column is written. A null read, or an offset past the bytes, leaves the
/// finding where it would be without a reader; a read error is returned.
pub fn sarif(gpa: std.mem.Allocator, io: std.Io, w: *Writer, findings: []const Violation, context: anytype, comptime read: anytype, options: SarifOptions) (Error || SourceError(read))!void {
    const positions = try gpa.alloc(?Position, findings.len);
    defer gpa.free(positions);
    for (findings, positions) |f, *p| p.* = if (f.location().at) |at| .{ .line = at.line } else null;
    if (@TypeOf(read) != @TypeOf(null)) try locate(gpa, io, findings, context, read, positions);
    try writeSarif(gpa, w, findings, positions, options);
}

/// The errors `sarif` adds for its reader: none without one.
pub fn SourceError(comptime read: anytype) type {
    return if (@TypeOf(read) == @TypeOf(null)) error{} else diagnostic_module.ReadError(read);
}

fn locate(gpa: std.mem.Allocator, io: std.Io, findings: []const Violation, context: anytype, comptime read: anytype, positions: []?Position) (error{OutOfMemory} || diagnostic_module.ReadError(read))!void {
    const Spot = struct {
        const Self = @This();
        path: []const u8,
        offset: usize,
        finding: usize,
        fn less(_: void, a: Self, b: Self) bool {
            const order = std.mem.order(u8, a.path, b.path);
            return if (order != .eq) order == .lt else a.offset < b.offset;
        }
    };
    var spots: std.ArrayList(Spot) = .empty;
    defer spots.deinit(gpa);
    for (findings, 0..) |f, i| {
        const place = f.location();
        // A reference no scan made has an offset and no line.
        const offset = if (f.reference) |r| r.offset else if (place.at) |at| at.offset else continue;
        try spots.append(gpa, .{ .path = place.path, .offset = offset, .finding = i });
    }
    std.mem.sort(Spot, spots.items, {}, Spot.less);
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    var s: usize = 0;
    while (s < spots.items.len) {
        const file = spots.items[s].path;
        var end = s + 1;
        while (end < spots.items.len and std.mem.eql(u8, spots.items[end].path, file)) end += 1;
        defer s = end;
        _ = scratch.reset(.retain_capacity);
        const bytes = (try read(context, scratch.allocator(), io, file)) orelse continue;
        var line: usize = 1;
        var start: usize = 0;
        var at: usize = 0;
        for (spots.items[s..end]) |spot| {
            if (spot.offset > bytes.len) continue;
            while (at < spot.offset) : (at += 1) if (bytes[at] == '\n') {
                line += 1;
                start = at + 1;
            };
            var column: usize = 1;
            for (bytes[start..spot.offset]) |b| column += @intFromBool(b & 0xc0 != 0x80);
            positions[spot.finding] = .{ .line = line, .column = column };
        }
    }
}

const Position = struct { line: usize, column: ?usize = null };

/// A rule as SARIF lists it, once however many rules share its name: at the
/// heaviest severity a finding of it has, for the first reason one gives.
const Rule = struct { id: []const u8, severity: data_module.Severity, because: []const u8 };

/// The rules `findings` name, in name order, in the front of `all`.
fn ruleSet(findings: []const Violation, all: []Rule) []const Rule {
    for (findings, all) |f, *rule| rule.* = .{ .id = f.rule, .severity = f.severity, .because = f.because };
    std.mem.sort(Rule, all, {}, struct {
        fn less(_: void, x: Rule, y: Rule) bool {
            return std.mem.order(u8, x.id, y.id) == .lt;
        }
    }.less);
    var count: usize = 0;
    for (all) |rule| {
        if (count == 0 or !std.mem.eql(u8, all[count - 1].id, rule.id)) {
            all[count] = rule;
            count += 1;
            continue;
        }
        const kept = &all[count - 1];
        if (@backingInt(rule.severity) > @backingInt(kept.severity)) kept.severity = rule.severity;
        if (kept.because.len == 0) kept.because = rule.because;
    }
    return all[0..count];
}

fn writeSarif(gpa: std.mem.Allocator, w: *Writer, findings: []const Violation, positions: []const ?Position, options: SarifOptions) !void {
    const all = try gpa.alloc(Rule, findings.len);
    defer gpa.free(all);
    const rules = ruleSet(findings, all);

    try w.writeAll(
        \\{
        \\  "$schema": "https://json.schemastore.org/sarif-2.1.0.json",
        \\  "version": "2.1.0",
        \\  "runs": [
        \\    {
        \\      "tool": {
        \\        "driver": {
        \\          "name": "gantry",
        \\          "informationUri": "https://github.com/pedronaugusto/gantry",
        \\          "rules": [
    );
    for (rules, 0..) |rule, i| {
        try w.writeAll(if (i == 0) "\n            {\"id\": " else ",\n            {\"id\": ");
        try string(w, rule.id);
        if (rule.because.len > 0) {
            try w.writeAll(", \"fullDescription\": {\"text\": ");
            try string(w, rule.because);
            try w.writeByte('}');
        }
        try w.print(", \"defaultConfiguration\": {{\"level\": \"{s}\"}}}}", .{@tagName(rule.severity)});
    }
    try w.writeAll(if (rules.len == 0) "]\n" else "\n          ]\n");
    try w.writeAll(
        \\        }
        \\      },
        \\      "columnKind": "unicodeCodePoints",
        \\      "results": [
    );
    for (findings, positions, 0..) |f, region, i| {
        const index = std.sort.lowerBound(Rule, rules, f.rule, struct {
            fn order(key: []const u8, item: Rule) std.math.Order {
                return std.mem.order(u8, key, item.id);
            }
        }.order);
        try w.writeAll(if (i == 0) "\n        {\"ruleId\": " else ",\n        {\"ruleId\": ");
        try string(w, f.rule);
        try w.print(", \"ruleIndex\": {d}, \"level\": \"{s}\", \"message\": {{\"text\": \"", .{ index, @tagName(f.severity) });
        try message(w, f);
        try w.writeAll("\"}");
        const path = f.location().path;
        if (path.len == 0) {
            try w.writeByte('}');
            continue;
        }
        try w.writeAll(", \"locations\": [{\"physicalLocation\": {\"artifactLocation\": {\"uri\": \"");
        try uri(w, options.uri_prefix);
        try uri(w, path);
        try w.writeAll("\"}");
        if (region) |p| {
            try w.print(", \"region\": {{\"startLine\": {d}", .{p.line});
            if (p.column) |c| try w.print(", \"startColumn\": {d}", .{c});
            try w.writeByte('}');
        }
        try w.writeAll("}}]}");
    }
    try w.writeAll(if (findings.len == 0) "]\n" else "\n      ]\n");
    try w.writeAll(
        \\    }
        \\  ]
        \\}
        \\
    );
}

fn message(w: *Writer, f: Violation) Writer.Error!void {
    switch (f.reason) {
        .upward, .forbidden, .sibling => if (f.chain.len > 0) {
            for (f.chain, 0..) |p, i| {
                if (i > 0) try w.writeAll(" -> ");
                try body(w, p);
            }
            try w.writeAll(switch (f.reason) {
                .upward => " reaches a higher layer",
                .sibling => " reaches another group",
                else => " is a forbidden chain",
            });
        } else {
            try body(w, f.edge.?.from);
            try w.writeAll(" -> ");
            try body(w, f.edge.?.to);
            try w.writeAll(switch (f.reason) {
                .upward => " goes up a layer",
                .sibling => " crosses into another group",
                else => " is forbidden",
            });
        },
        .entry => {
            try body(w, f.edge.?.from);
            try w.writeAll(" imports ");
            try body(w, f.edge.?.to);
            try w.writeAll(", which nothing may import");
        },
        .cycle => if (f.chain.len > 0) {
            for (f.chain, 0..) |p, i| {
                if (i > 0) try w.writeAll(" -> ");
                try body(w, p);
            }
            try w.writeAll(" is a cycle");
        } else {
            try body(w, f.edge.?.from);
            try w.writeAll(" -> ");
            try body(w, f.edge.?.to);
            try w.writeAll(" is in a cycle");
        },
        .reference => {
            try body(w, f.reference.?.from);
            try w.writeAll(" names ");
            try body(w, f.reference.?.name);
            if (f.reference.?.member) |m| {
                try w.writeByte('.');
                try body(w, m);
            }
        },
        .token => {
            try body(w, f.token.?.text);
            try w.writeAll(" is spelled outside its owners");
        },
        .missing => {
            try body(w, f.path.?);
            try w.writeAll(" is required and missing");
        },
        .unlayered => {
            try body(w, f.path.?);
            try w.writeAll(" is in no layer");
        },
        .unreached => {
            try body(w, f.path.?);
            try w.writeAll(" is reached from no entry");
        },
        .unmet => {
            try body(w, f.path.?);
            try w.writeAll(" imports nothing the rule asks for");
        },
        .dependents, .dependencies => {
            const m = f.measure.?;
            try body(w, f.path.?);
            try w.print("{s} {d} file{s}, {s} the limit of {d}", .{
                if (f.reason == .dependents) " is imported by" else " imports",
                m.count,
                if (m.count == 1) "" else "s",
                if (m.count < m.limit) "under" else "over",
                m.limit,
            });
        },
        .undeclared => {
            try body(w, f.package.?);
            try w.writeAll(" is imported and not declared in ");
            try body(w, f.path.?);
        },
        .unused => {
            try body(w, f.dependency.?.name);
            try w.writeAll(" is declared in ");
            try body(w, f.dependency.?.manifest);
            try w.writeAll(" and imported by no file it governs");
        },
        .stale => {
            try w.writeAll("the allowance from ");
            try body(w, f.allowance.?.from);
            try w.writeAll(" to ");
            try body(w, f.allowance.?.to);
            if (f.allowance.?.kind) |kind| try w.print(" of kind {s}", .{@tagName(kind)});
            try w.writeAll(" exempts nothing");
        },
    }
}

/// A relative URI reference: every byte outside RFC 3986's unreserved set
/// and `/` is percent-encoded, so a path's bytes all survive.
fn uri(w: *Writer, p: []const u8) Writer.Error!void {
    for (p) |c| switch (c) {
        'A'...'Z', 'a'...'z', '0'...'9', '-', '.', '_', '~', '/' => try w.writeByte(c),
        else => try w.print("%{X:0>2}", .{c}),
    };
}
