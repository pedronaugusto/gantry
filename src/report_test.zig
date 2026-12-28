const std = @import("std");
const g = @import("gantry.zig");
const f = @import("testing/support.zig");
const formats = @import("testing/formats.zig");
const a = std.testing.allocator;
const eq = std.testing.expectEqual;
const expect = std.testing.expect;
const report = g.report;

const paths: []const []const u8 = &.{ "README.md", "assets/logo.svg", "docs/guide.md", "src/lang/c.zig", "src/lang/zig.zig", "src/main.zig", "src/model.zig", "src/store.zig", "tests/main_test.zig" };
const edges: []const g.Edge = &.{
    .{ .from = "src/main.zig", .to = "src/store.zig", .count = .fromRaw(2) },
    .{ .from = "src/store.zig", .to = "src/model.zig" },
    .{ .from = "src/model.zig", .to = "src/store.zig", .kind = .type_only },
    .{ .from = "src/main.zig", .to = "src/lang/zig.zig", .kind = .dynamic },
    .{ .from = "src/lang/zig.zig", .to = "src/lang/c.zig" },
    .{ .from = "src/lang/c.zig", .to = "src/store.zig" },
    .{ .from = "tests/main_test.zig", .to = "src/main.zig", .kind = .@"test" },
    .{ .from = "README.md", .to = "docs/guide.md", .kind = .link },
    .{ .from = "docs/guide.md", .to = "assets/logo.svg", .kind = .asset },
};
const rules: g.rules.Rules = .{
    .forbidden = &.{
        .{ .name = "lang is a leaf", .from = "src/lang/**", .to = "src/store.zig" },
        .{ .name = "main reaches no model", .from = "src/main.zig", .to = "src/model.zig", .transitive = true },
    },
    .nothing_imports = &.{.{ .name = "entry files", .to = "**/main.zig" }},
    .required = &.{.{ .name = "named sources", .paths = &.{"src/root.zig"} }},
    .reachable = &.{.{ .name = "reached docs", .entries = &.{"src/main.zig"}, .files = "docs/**" }},
    .cycles = &.{.{ .name = "cycles" }},
};
const layers: []const g.rules.Layer = &.{
    .{ .name = "lang", .patterns = &.{"src/lang/**"} },
    .{ .name = "core", .patterns = &.{ "src/store.zig", "src/model.zig" } },
    .{ .name = "entry", .patterns = &.{"src/main.zig"} },
};

fn drawn(comptime draw: anytype, graph: *const g.Graph, options: report.Options) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    try draw(a, &out.writer, graph, options);
    return out.toOwnedSlice();
}
/// `actual` is the golden `name`, and a document of the format its extension names.
fn golden(comptime name: []const u8, actual: []const u8) !void {
    try std.testing.expectEqualStrings(@embedFile("testing/golden/" ++ name), actual);
    const ext = comptime std.Io.Dir.path.extension(name);
    const checked = if (comptime std.mem.eql(u8, ext, ".dot"))
        formats.dot(actual)
    else if (comptime std.mem.eql(u8, ext, ".mmd"))
        formats.mermaid(actual)
    else if (comptime std.mem.eql(u8, ext, ".json"))
        formats.json(a, actual)
    else if (comptime std.mem.eql(u8, ext, ".sarif"))
        formats.sarif(a, actual, @embedFile("sarif_schema"))
    else
        @compileError("no format check for " ++ name);
    checked catch |err| {
        std.debug.print("{s}: {s}\n", .{ name, formats.reason() });
        return err;
    };
}

test "dot and mermaid draw nodes, kinds, clusters and findings as their goldens" {
    var graph = try g.Graph.fromEdges(a, paths, edges);
    defer graph.deinit();
    var findings_owned = try graph.check(a, rules);
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    const cases = .{
        .{ "graph", report.Options{ .findings = findings } },
        .{ "directories", report.Options{ .cluster = .directory, .findings = findings } },
        .{ "layers", report.Options{ .cluster = .layer, .layers = layers } },
    };
    inline for (cases) |case| {
        const d = try drawn(report.dot, &graph, case[1]);
        defer a.free(d);
        try golden(case[0] ++ ".dot", d);
        const m = try drawn(report.mermaid, &graph, case[1]);
        defer a.free(m);
        try golden(case[0] ++ ".mmd", m);
    }
}

test "json and sarif write the graph and findings as their goldens" {
    var graph = try g.Graph.fromEdges(a, paths, edges);
    defer graph.deinit();
    var findings_owned = try graph.check(a, rules);
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try report.json(&out.writer, &graph, findings);
    try golden("graph.json", out.written());
    out.clearRetainingCapacity();
    try report.sarif(a, std.testing.io, &out.writer, findings, {}, null, .{ .uri_prefix = "lib/" });
    try golden("graph.sarif", out.written());
}

test "sarif with source places reference and token findings at a line and code point column" {
    const token: g.rules.TokenRule = .{ .name = "os calls", .tokens = &.{"CreateFileW"}, .owners = &.{"src/os/**"} };
    const fixture: f.Fixture = .{ .items = &.{
        .{ .path = "src/app.zig", .text = "const std = @import(\"std\");\n\nconst s = \"héllo\"; const w = @import(\"lookout\");\nconst c = CreateFileW;\n" },
        .{ .path = "src/os/win.zig", .text = "const c = CreateFileW;\n" },
    } };
    var graph = try fixture.scan(a, .{ .tokens = &.{token} });
    defer graph.deinit();
    var findings_owned = try graph.check(a, .{
        .references = &.{.{ .name = "watcher owner", .target = "lookout" }},
        .tokens = &.{token},
    });
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(2, findings.len);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try report.sarif(a, std.testing.io, &out.writer, findings, fixture, f.Fixture.read, .{});
    try golden("source.sarif", out.written());
    // Without source, each keeps its line and has no column.
    out.clearRetainingCapacity();
    try report.sarif(a, std.testing.io, &out.writer, findings, {}, null, .{});
    try expect(std.mem.find(u8, out.written(), "\"region\": {\"startLine\": 4}") != null);
    try expect(std.mem.find(u8, out.written(), "\"region\": {\"startLine\": 3}") != null);
    try eq(2, std.mem.count(u8, out.written(), "\"region\""));
}

test "sarif with source keeps a finding whose file reads null or is shorter than its offset" {
    var graph = try g.Graph.fromEdges(a, &.{"a.zig"}, &.{});
    defer graph.deinit();
    const references = [_]g.Reference{
        .{ .from = "a.zig", .name = "x", .offset = 3 },
        .{ .from = "gone.zig", .name = "y", .offset = 0 },
    };
    const findings = [_]g.rules.Violation{
        .{ .rule = "r", .reason = .reference, .reference = &references[0] },
        .{ .rule = "r", .reason = .reference, .reference = &references[1] },
    };
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    const Short = struct {
        const Self = @This();
        fn read(_: Self, _: std.mem.Allocator, _: std.Io, p: []const u8) !?[]const u8 {
            return if (std.mem.eql(u8, p, "a.zig")) "ab" else null;
        }
    };
    try report.sarif(a, std.testing.io, &out.writer, &findings, Short{}, Short.read, .{});
    try eq(0, std.mem.count(u8, out.written(), "\"region\""));
    const Unreadable = struct {
        const Self = @This();
        fn read(_: Self, _: std.mem.Allocator, _: std.Io, _: []const u8) !?[]const u8 {
            return error.Unreadable;
        }
    };
    try std.testing.expectError(error.Unreadable, report.sarif(a, std.testing.io, &out.writer, &findings, Unreadable{}, Unreadable.read, .{}));
}

const hostile: []const []const u8 = &.{ "a b/#hash&<tag>`tick`.zig", "bad\xffbyte.zig", "new\nline.zig", "pct%20.zig", "q\"uote.zig", "tab\there.zig", "ünï/cödé.zig" };
const hostile_rules: g.rules.Rules = .{
    .forbidden = &.{.{ .name = "rule \"quoted\"\nsecond line", .to = "q\"uote.zig" }},
    .required = &.{.{ .name = "named", .paths = &.{"missing \"x\".zig"} }},
};

fn hostileGraph() !g.Graph {
    var list: [hostile.len]g.Edge = undefined;
    for (hostile, 0..) |p, i| list[i] = .{ .from = p, .to = hostile[(i + 1) % hostile.len] };
    return g.Graph.fromEdges(a, hostile, &list);
}

test "hostile paths and rule names are escaped in every report as their goldens" {
    var graph = try hostileGraph();
    defer graph.deinit();
    var findings_owned = try graph.check(a, hostile_rules);
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try eq(2, findings.len);
    const d = try drawn(report.dot, &graph, .{ .cluster = .directory, .findings = findings });
    defer a.free(d);
    try golden("hostile.dot", d);
    const m = try drawn(report.mermaid, &graph, .{ .cluster = .directory, .findings = findings });
    defer a.free(m);
    try golden("hostile.mmd", m);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try report.json(&out.writer, &graph, findings);
    try golden("hostile.json", out.written());
    out.clearRetainingCapacity();
    try report.sarif(a, std.testing.io, &out.writer, findings, {}, null, .{});
    try golden("hostile.sarif", out.written());
}

test "hostile paths: dot quotes close, ids stay distinct and no raw control byte is written" {
    var graph = try hostileGraph();
    defer graph.deinit();
    const d = try drawn(report.dot, &graph, .{});
    defer a.free(d);
    var ids: std.ArrayList([]const u8) = .empty;
    defer ids.deinit(a);
    var lines = std.mem.splitScalar(u8, d, '\n');
    while (lines.next()) |line| {
        var quoted = false;
        var start: usize = 0;
        var i: usize = 0;
        while (i < line.len) : (i += 1) {
            try expect(line[i] >= 0x20 and line[i] != 0x7f);
            if (quoted and line[i] == '\\') {
                i += 1;
            } else if (line[i] == '"') {
                if (quoted and std.mem.endsWith(u8, line, "\";") and std.mem.find(u8, line, "->") == null) try ids.append(a, line[start..i]);
                quoted = !quoted;
                start = i + 1;
            }
        }
        try expect(!quoted);
    }
    try eq(hostile.len, ids.items.len);
    for (ids.items, 0..) |x, i| for (ids.items[i + 1 ..]) |y| try expect(!std.mem.eql(u8, x, y));
}

test "hostile paths: mermaid labels hold no quote and json and sarif read back as the paths" {
    var graph = try hostileGraph();
    defer graph.deinit();
    const m = try drawn(report.mermaid, &graph, .{});
    defer a.free(m);
    var lines = std.mem.splitScalar(u8, m, '\n');
    while (lines.next()) |line| try expect(std.mem.count(u8, line, "\"") % 2 == 0 and std.mem.count(u8, line, "\"") <= 2);

    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try report.json(&out.writer, &graph, &.{});
    const parsed = try std.json.parseFromSlice(std.json.Value, a, out.written(), .{});
    defer parsed.deinit();
    const nodes = parsed.value.object.get("nodes").?.array.items;
    try eq(hostile.len, nodes.len);
    for (hostile, nodes) |p, node| {
        const read = node.object.get("path").?.string;
        if (std.unicode.utf8ValidateSlice(p)) try std.testing.expectEqualStrings(p, read) else try std.testing.expectEqualStrings("bad\u{fffd}byte.zig", read);
    }

    // Every byte of a path survives a SARIF URI.
    const violations = try a.alloc(g.rules.Violation, hostile.len);
    defer a.free(violations);
    for (hostile, violations) |p, *v| v.* = .{ .rule = "r", .reason = .unreached, .path = p };
    out.clearRetainingCapacity();
    try report.sarif(a, std.testing.io, &out.writer, violations, {}, null, .{});
    const log = try std.json.parseFromSlice(std.json.Value, a, out.written(), .{});
    defer log.deinit();
    const results = log.value.object.get("runs").?.array.items[0].object.get("results").?.array.items;
    for (hostile, results) |p, result| {
        const uri = result.object.get("locations").?.array.items[0].object.get("physicalLocation").?.object.get("artifactLocation").?.object.get("uri").?.string;
        var decoded: std.ArrayList(u8) = .empty;
        defer decoded.deinit(a);
        var i: usize = 0;
        while (i < uri.len) : (i += 1) {
            if (uri[i] == '%') {
                try decoded.append(a, try std.fmt.parseInt(u8, uri[i + 1 .. i + 3], 16));
                i += 2;
            } else try decoded.append(a, uri[i]);
        }
        try std.testing.expectEqualStrings(p, decoded.items);
    }
}

test "reports are the same for the same graph whatever the input edge order" {
    var reversed: [edges.len]g.Edge = undefined;
    for (edges, 0..) |e, i| reversed[edges.len - 1 - i] = e;
    var one = try g.Graph.fromEdges(a, paths, edges);
    defer one.deinit();
    var two = try g.Graph.fromEdges(a, paths, &reversed);
    defer two.deinit();
    inline for (.{ report.dot, report.mermaid }) |draw| {
        const x = try drawn(draw, &one, .{ .cluster = .directory });
        defer a.free(x);
        const y = try drawn(draw, &two, .{ .cluster = .directory });
        defer a.free(y);
        try std.testing.expectEqualStrings(x, y);
    }
}

test "empty graph and no findings give well-formed reports" {
    var graph = try g.Graph.fromEdges(a, &.{}, &.{});
    defer graph.deinit();
    const d = try drawn(report.dot, &graph, .{ .cluster = .directory });
    defer a.free(d);
    try std.testing.expectEqualStrings("digraph \"gantry\" {\n  rankdir=LR;\n  node [shape=box, style=rounded];\n}\n", d);
    const m = try drawn(report.mermaid, &graph, .{ .cluster = .layer, .layers = layers });
    defer a.free(m);
    try std.testing.expectEqualStrings("flowchart LR\n", m);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try report.json(&out.writer, &graph, &.{});
    const parsed = try std.json.parseFromSlice(std.json.Value, a, out.written(), .{});
    parsed.deinit();
    out.clearRetainingCapacity();
    try report.sarif(a, std.testing.io, &out.writer, &.{}, {}, null, .{});
    const log = try std.json.parseFromSlice(std.json.Value, a, out.written(), .{});
    log.deinit();
}

test "reports release everything when an allocation fails" {
    var graph = try g.Graph.fromEdges(a, paths, edges);
    defer graph.deinit();
    var findings_owned = try graph.check(a, rules);
    defer findings_owned.deinit();
    const findings = findings_owned.items();
    try f.checkAllAllocationFailures(struct {
        fn run(gpa: std.mem.Allocator, graph_: *const g.Graph, findings_: []const g.rules.Violation) !void {
            var buffer: [16 * 1024]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buffer);
            try report.dot(gpa, &w, graph_, .{ .cluster = .layer, .layers = layers, .findings = findings_ });
            w = .fixed(&buffer);
            try report.mermaid(gpa, &w, graph_, .{ .cluster = .directory, .findings = findings_ });
            w = .fixed(&buffer);
            try report.sarif(gpa, std.testing.io, &w, findings_, {}, null, .{});
        }
    }.run, .{ &graph, findings });
}

test "layer reports reject malformed patterns even with no paths" {
    var graph = try g.Graph.fromEdges(a, &.{}, &.{});
    defer graph.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    const options: g.report.Options = .{ .cluster = .layer, .layers = &.{.{ .name = "bad", .patterns = &.{"["} }} };
    try std.testing.expectError(error.InvalidPattern, g.report.dot(a, &out.writer, &graph, options));
    try std.testing.expectError(error.InvalidPattern, g.report.mermaid(a, &out.writer, &graph, options));
}

test "the SARIF check refuses a document the 2.1.0 schema refuses" {
    const schema = @embedFile("sarif_schema");
    const ok = "{\"version\":\"2.1.0\",\"runs\":[{\"tool\":{\"driver\":{\"name\":\"x\"}},\"results\":[{\"level\":\"error\",\"message\":{\"text\":\"t\"}}]}]}";
    try formats.sarif(a, ok, schema);
    for ([_][]const u8{
        "{\"runs\":[]}",
        "{\"version\":\"2.0.0\",\"runs\":[]}",
        "{\"version\":\"2.1.0\",\"runs\":[{\"tool\":{\"driver\":{}}}]}",
        "{\"version\":\"2.1.0\",\"runs\":[{\"tool\":{\"driver\":{\"name\":\"x\"}},\"results\":[{\"level\":\"bogus\",\"message\":{\"text\":\"t\"}}]}]}",
        "{\"version\":\"2.1.0\",\"runs\":[{\"tool\":{\"driver\":{\"name\":\"x\"}},\"results\":[{\"message\":{}}]}]}",
    }) |bad| try std.testing.expectError(error.SchemaViolation, formats.sarif(a, bad, schema));
}

test "json and sarif give a finding its severity and its rule's reason" {
    var graph = try g.Graph.fromEdges(a, &.{ "a.zig", "b.zig" }, &.{.{ .from = "a.zig", .to = "b.zig" }});
    defer graph.deinit();
    // Two rules of one name: SARIF lists them once, at the heavier severity.
    const findings = [_]g.rules.Violation{
        .{ .rule = "r", .reason = .forbidden, .edge = &graph.edges()[0], .severity = .note },
        .{ .rule = "r", .reason = .forbidden, .edge = &graph.edges()[0], .severity = .warning, .because = "b is \"private\"" },
    };
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try report.sarif(a, std.testing.io, &out.writer, &findings, {}, null, .{});
    try formats.sarif(a, out.written(), @embedFile("sarif_schema"));
    try eq(1, std.mem.count(u8, out.written(), "{\"id\": \"r\", \"fullDescription\": {\"text\": \"b is \\\"private\\\"\"}, \"defaultConfiguration\": {\"level\": \"warning\"}}"));
    try eq(1, std.mem.count(u8, out.written(), "\"ruleIndex\": 0, \"level\": \"note\""));
    try eq(1, std.mem.count(u8, out.written(), "\"ruleIndex\": 0, \"level\": \"warning\""));
    out.clearRetainingCapacity();
    try report.json(&out.writer, &graph, &findings);
    try formats.json(a, out.written());
    try eq(1, std.mem.count(u8, out.written(), "\"severity\": \"note\", \"edge\""));
    try eq(1, std.mem.count(u8, out.written(), "\"severity\": \"warning\", \"because\": \"b is \\\"private\\\"\", \"edge\""));
}

test "a stale allowance is reported where it is written, and with no location where that is not known" {
    var graph = try g.Graph.fromEdges(a, &.{"a"}, &.{});
    defer graph.deinit();
    var findings = try graph.check(a, .{ .forbidden = &.{.{ .name = "none" }}, .allowed = &.{
        .{ .rule = "none", .from = "a \"b\"", .kind = .link, .at = .{ .path = "gantry.toml", .at = .{ .offset = 12, .line = 3, .column = 1 } } },
        .{ .rule = "none", .to = "b" },
    } });
    defer findings.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try report.json(&out.writer, &graph, findings.items());
    try formats.json(a, out.written());
    try expect(std.mem.find(u8, out.written(), "\"allowance\": {\"from\": \"a \\\"b\\\"\", \"to\": \"**\", \"kind\": \"link\", \"path\": \"gantry.toml\", \"at\": {\"offset\": 12, \"line\": 3, \"column\": 1}}") != null);
    out.clearRetainingCapacity();
    try report.sarif(a, std.testing.io, &out.writer, findings.items(), {}, null, .{});
    try formats.sarif(a, out.written(), @embedFile("sarif_schema"));
    try expect(std.mem.find(u8, out.written(), "\"text\": \"the allowance from a \\\"b\\\" to ** of kind link exempts nothing\"}, \"locations\": [{\"physicalLocation\": {\"artifactLocation\": {\"uri\": \"gantry.toml\"}, \"region\": {\"startLine\": 3}}}]}") != null);
    try expect(std.mem.find(u8, out.written(), "\"text\": \"the allowance from ** to b exempts nothing\"}}") != null);
    try eq(1, std.mem.count(u8, out.written(), "\"locations\""));
}

/// What `report.text` and `report.markdown` write of `findings`.
fn expectWords(findings: []const g.rules.Violation, text: []const u8, markdown: []const u8) !void {
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try report.text(&out.writer, findings);
    try std.testing.expectEqualStrings(text, out.written());
    out.clearRetainingCapacity();
    try report.markdown(&out.writer, findings);
    try std.testing.expectEqualStrings(markdown, out.written());
}

test "text and markdown say where, how grave, what and why" {
    var graph = try (f.Fixture{ .items = &.{
        .{ .path = "app.zig", .text = "const c = @import(\"core.zig\");\n" },
        .{ .path = "core.zig", .text = "// top\nconst a = @import(\"app.zig\");\n" },
    } }).scan(a, .{});
    defer graph.deinit();
    var findings = try graph.check(a, .{
        .ordered = &.{.{ .name = "layers", .because = "core ships alone\nsee docs|layers.md", .severity = .warning, .layers = &.{
            .{ .name = "core", .patterns = &.{"core.zig"} },
            .{ .name = "app", .patterns = &.{"app.zig"} },
        } }},
        .required = &.{.{ .name = "readme", .paths = &.{"README.md"} }},
        .cycles = &.{.{ .name = "cycles", .severity = .note }},
        .allowed = &.{.{ .rule = "cycles", .from = "none" }},
    });
    defer findings.deinit();
    // `@import` is the reference: column 11 of its line.
    try expectWords(findings.items(),
        \\core.zig:2:11: warning: core.zig -> app.zig goes up a layer [layers]
        \\    core ships alone
        \\    see docs|layers.md
        \\README.md: error: README.md is required and missing [readme]
        \\app.zig:1:11: note: app.zig -> core.zig -> app.zig is a cycle [cycles]
        \\note: the allowance from none to ** exempts nothing [cycles]
        \\
    ,
        \\| Severity | Where | Finding | Rule |
        \\|---|---|---|---|
        \\| warning | `core.zig:2:11` | `core.zig` -> `app.zig` goes up a layer | `layers`: core ships alone see docs\|layers.md |
        \\| error | `README.md` | `README.md` is required and missing | `readme` |
        \\| note | `app.zig:1:11` | `app.zig` -> `core.zig` -> `app.zig` is a cycle | `cycles` |
        \\| note |  | the allowance from `none` to `**` exempts nothing | `cycles` |
        \\
    );
    try expectWords(&.{}, "", "No findings.\n");
}

test "text and markdown write hostile paths and reasons as one line of what they are" {
    // A newline, an escape sequence, a direction override, a byte that is no
    // UTF-8, a table's bar, backticks at both ends and backslashes.
    const cases = [_]struct { path: []const u8, line: []const u8, cell: []const u8 }{
        .{ .path = "a\nb", .line = "a\\nb", .cell = "`a\\nb`" },
        .{ .path = "\x1b[31mred", .line = "\\x1b[31mred", .cell = "`\\x1b[31mred`" },
        .{ .path = "x\u{202e}gpj.zig", .line = "x\\u{202e}gpj.zig", .cell = "`x\\u{202e}gpj.zig`" },
        .{ .path = "\u{85}\u{e9}\xff", .line = "\\u{85}\u{e9}\\xff", .cell = "`\\u{85}\u{e9}\\xff`" },
        .{ .path = "a|b", .line = "a|b", .cell = "`a\\|b`" },
        .{ .path = "`a``b`", .line = "`a``b`", .cell = "``` `a``b` ```" },
        .{ .path = " a", .line = " a", .cell = "`  a `" },
        .{ .path = "a\\b", .line = "a\\\\b", .cell = "`a\\\\b`" },
        .{ .path = "", .line = "", .cell = "`  `" },
    };
    for (cases) |case| {
        const finding: g.rules.Violation = .{ .rule = case.path, .reason = .missing, .path = "p" };
        const line = try a.print("p: error: p is required and missing [{s}]\n", .{case.line});
        defer a.free(line);
        const table = try a.print("| Severity | Where | Finding | Rule |\n|---|---|---|---|\n| error | `p` | `p` is required and missing | {s} |\n", .{case.cell});
        defer a.free(table);
        try expectWords(&.{finding}, line, table);
    }
    const reason: g.rules.Violation = .{ .rule = "r", .reason = .missing, .path = "p", .because = "<b>*no*</b> \\ [x](y) \x07\u{200f}`z`" };
    try expectWords(
        &.{reason},
        "p: error: p is required and missing [r]\n    <b>*no*</b> \\\\ [x](y) \\x07\\u{200f}`z`\n",
        "| Severity | Where | Finding | Rule |\n|---|---|---|---|\n" ++
            "| error | `p` | `p` is required and missing | `r`: \\<b\\>\\*no\\*\\</b\\> \\\\\\\\ \\[x\\](y) \\\\x07\\\\u{200f}\\`z\\` |\n",
    );
}

test "every report of a check is the same bytes in any order of the files and edges" {
    var reversed_paths: [paths.len][]const u8 = undefined;
    var reversed_edges: [edges.len]g.Edge = undefined;
    @memcpy(&reversed_paths, paths);
    @memcpy(&reversed_edges, edges);
    std.mem.reverse([]const u8, &reversed_paths);
    std.mem.reverse(g.Edge, &reversed_edges);
    var written: [2][5][]u8 = undefined;
    var made: usize = 0;
    defer for (0..made) |i| a.free(written[i / 5][i % 5]);
    for ([_][]const []const u8{ paths, &reversed_paths }, [_][]const g.Edge{ edges, &reversed_edges }, 0..) |p, e, run| {
        var graph = try g.Graph.fromEdges(a, p, e);
        defer graph.deinit();
        var findings = try graph.check(a, rules);
        defer findings.deinit();
        for (0..5) |which| {
            var out: std.Io.Writer.Allocating = .init(a);
            errdefer out.deinit();
            switch (which) {
                0 => try report.text(&out.writer, findings.items()),
                1 => try report.markdown(&out.writer, findings.items()),
                2 => try report.json(&out.writer, &graph, findings.items()),
                3 => try report.sarif(a, std.testing.io, &out.writer, findings.items(), {}, null, .{}),
                else => try report.dot(a, &out.writer, &graph, .{ .findings = findings.items() }),
            }
            written[run][which] = try out.toOwnedSlice();
            made += 1;
        }
    }
    for (written[0], written[1]) |x, y| try std.testing.expectEqualStrings(x, y);
}
