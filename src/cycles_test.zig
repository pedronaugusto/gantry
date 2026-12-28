const std = @import("std");
const g = @import("gantry.zig");
const a = std.testing.allocator;
const eq = std.testing.expectEqual;
const strings = std.testing.expectEqualStrings;

const nodes = [_][]const u8{ "0", "1", "2", "3", "4", "5" };
const n = nodes.len;
const Matrix = [n][n]bool;

/// The first closed walk of `left` more steps from `at` back to `path[0]`, the
/// lowest file at each step: every walk is tried, in order.
fn walk(m: Matrix, path: *std.ArrayList(usize), left: usize) bool {
    const at = path.items[path.items.len - 1];
    if (left == 0) return at == path.items[0];
    for (0..n) |next| if (m[at][next]) {
        path.appendAssumeCapacity(next);
        if (walk(m, path, left - 1)) return true;
        _ = path.pop();
    };
    return false;
}

/// Which files reach which, over one edge or more.
fn closure(m: Matrix) Matrix {
    var reach = m;
    for (0..n) |k| for (0..n) |i| for (0..n) |j| {
        reach[i][j] = reach[i][j] or (reach[i][k] and reach[k][j]);
    };
    return reach;
}

/// Whether there is an edge from `from` to `to` on a closed walk through one of
/// `files`.
fn cyclic(m: Matrix, from: usize, to: usize, files: [n]bool) bool {
    const reach = closure(m);
    if (!m[from][to] or !reach[to][from]) return false;
    for (files, 0..) |file, i| if (file and reach[from][i] and reach[i][from]) return true;
    return false;
}

/// What a cycle rule must find, worked out by trying every walk: for each set
/// of files that reach each other, by its lowest, the first shortest walk.
fn expected(m: Matrix, starts: [n]bool, buffer: *[n][n + 1]usize) []const []const usize {
    const S = struct {
        var lists: [n][]const usize = undefined;
    };
    const reach = closure(m);
    var found: usize = 0;
    for (0..n) |low| {
        var lowest = true;
        for (0..low) |i| lowest = lowest and !(reach[i][low] and reach[low][i]);
        if (!lowest) continue;
        search: for (1..n + 1) |length| for (low..n) |start| {
            if (!starts[start] or (start != low and !(reach[low][start] and reach[start][low]))) continue;
            var path: std.ArrayList(usize) = .initBuffer(&buffer[found]);
            path.appendAssumeCapacity(start);
            if (!walk(m, &path, length)) continue;
            S.lists[found] = path.items;
            found += 1;
            break :search;
        };
    }
    return S.lists[0..found];
}

test "a cycle rule finds what trying every walk finds, in any order of the edges" {
    var prng: std.Random.DefaultPrng = .init(0x6379636c65);
    const random = prng.random();
    for (0..400) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        const density = 1 + random.uintLessThan(u8, 12);
        var list: std.ArrayList(g.Edge) = .empty;
        defer list.deinit(a);
        var all: Matrix = @splat(@splat(false));
        var imports: Matrix = @splat(@splat(false));
        for (0..n) |i| for (0..n) |j| for ([_]g.Kind{ .import, .link }) |kind| {
            if (random.uintLessThan(u8, 32) >= density) continue;
            try list.append(a, .{ .from = nodes[i], .to = nodes[j], .kind = kind });
            all[i][j] = true;
            if (kind == .import) imports[i][j] = true;
        };
        random.shuffle(g.Edge, list.items);
        var graph = try g.Graph.fromEdges(a, &nodes, list.items);
        defer graph.deinit();

        var allowed = imports;
        allowed[1][3] = false;
        const every: [n]bool = @splat(true);
        const even = [n]bool{ true, false, true, false, true, false };
        const cases = [_]struct { rule: g.rules.CycleRule, matrix: Matrix, starts: [n]bool, allowed: []const g.rules.Allow = &.{} }{
            .{ .rule = .{ .name = "all" }, .matrix = all, .starts = every },
            .{ .rule = .{ .name = "even", .files = "[024]" }, .matrix = all, .starts = even },
            .{ .rule = .{ .name = "allowed", .files = "[024]", .kind = .import }, .matrix = allowed, .starts = even, .allowed = &.{.{ .rule = "allowed", .from = "1", .to = "3" }} },
        };
        for (cases) |case| {
            var findings = try graph.check(a, .{ .cycles = &.{case.rule}, .allowed = case.allowed });
            defer findings.deinit();
            var buffer: [n][n + 1]usize = undefined;
            const want = expected(case.matrix, case.starts, &buffer);
            const stale = case.allowed.len > 0 and !cyclic(imports, 1, 3, even);
            try eq(want.len + @intFromBool(stale), findings.items().len);
            if (stale) try eq(g.rules.Violation.Reason.stale, findings.items()[want.len].reason);
            for (want, findings.items()[0..want.len]) |path, finding| {
                try eq(g.rules.Violation.Reason.cycle, finding.reason);
                try eq(path.len, finding.chain.len);
                for (path, finding.chain) |node, name| try strings(nodes[node], name);
                try strings(finding.chain[0], finding.edge.?.from);
                try strings(finding.chain[1], finding.edge.?.to);
                if (case.rule.kind) |kind| try eq(kind, finding.edge.?.kind);
            }
        }
        // The analysis shows the same cycles.
        var analysis = try graph.analyze(a);
        defer analysis.deinit();
        var buffer: [n][n + 1]usize = undefined;
        const want = expected(all, every, &buffer);
        try eq(want.len, analysis.cycles().len);
        for (want, analysis.cycles()) |path, cycle| {
            try eq(path.len, cycle.path.len);
            for (path, cycle.path) |node, name| try strings(nodes[node], name);
        }
    }
}

test "a cycle of the rule's kind is found beside a shorter one of another" {
    var graph = try g.Graph.fromEdges(a, &.{ "a", "b", "c" }, &.{
        .{ .from = "a", .to = "b" },
        .{ .from = "b", .to = "c" },
        .{ .from = "c", .to = "a" },
        .{ .from = "b", .to = "a", .kind = .test_only },
    });
    defer graph.deinit();
    var findings = try graph.check(a, .{ .cycles = &.{
        .{ .name = "imports", .kind = .import, .because = "a build order", .severity = .warning },
        .{ .name = "links", .kind = .link },
        .{ .name = "elsewhere", .files = "lib/**" },
    } });
    defer findings.deinit();
    try eq(1, findings.items().len);
    const finding = findings.items()[0];
    try strings("imports", finding.rule);
    try strings("a build order", finding.because);
    try eq(g.rules.Severity.warning, finding.severity);
    try eq(4, finding.chain.len);
    for ([_][]const u8{ "a", "b", "c", "a" }, finding.chain) |want, path| try strings(want, path);
}

test "a long ring with a short cycle at its end" {
    // A ring of 3000 files, and the last two import each other.
    const count = 3000;
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const s = arena.allocator();
    const paths = try s.alloc([]const u8, count);
    for (paths, 0..) |*path, i| path.* = try s.print("f{d:0>4}", .{i});
    var edges: std.ArrayList(g.Edge) = .empty;
    for (0..count) |i| try edges.append(s, .{ .from = paths[i], .to = paths[(i + 1) % count] });
    var ring = try g.Graph.fromEdges(a, paths, edges.items);
    defer ring.deinit();
    var whole = try ring.check(a, .{ .cycles = &.{.{ .name = "none" }} });
    defer whole.deinit();
    try eq(1, whole.items().len);
    try eq(count + 1, whole.items()[0].chain.len);

    try edges.append(s, .{ .from = paths[count - 1], .to = paths[count - 2] });
    var graph = try g.Graph.fromEdges(a, paths, edges.items);
    defer graph.deinit();
    var findings = try graph.check(a, .{ .cycles = &.{.{ .name = "none" }} });
    defer findings.deinit();
    try eq(1, findings.items().len);
    for ([_][]const u8{ "f2998", "f2999", "f2998" }, findings.items()[0].chain) |want, path| try strings(want, path);
}
