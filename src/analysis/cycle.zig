//! Strongly connected components and the shortest cycle in each, over a graph
//! held as adjacency arrays. Nodes are numbered by sorted path, so the lowest
//! position is the first path, and every choice takes the lowest.
const std = @import("std");
const aegis = @import("aegis");
const reach = @import("reach.zig");
const Adjacency = reach.Adjacency;
const Filter = reach.Filter;

/// Kosaraju's components over the edges `filter` follows: finish order, then
/// walks back. Each component's nodes ascend, and components by their lowest.
pub fn components(arena: std.mem.Allocator, forward: Adjacency, backward: Adjacency, filter: Filter) std.mem.Allocator.Error![]const []const u32 {
    const n = forward.offsets.len - 1;
    const seen = try arena.alloc(bool, n);
    @memset(seen, false);
    // Each node being visited, with the next of its edges to look at.
    var frames: std.ArrayList(struct { node: u32, next: u32 }) = .empty;
    var finish: std.ArrayList(u32) = .empty;
    for (0..n) |start| {
        if (seen[start]) continue;
        seen[start] = true;
        try frames.append(arena, .{ .node = @intCast(start), .next = forward.offsets[start] }); // safe: Adjacency holds fewer nodes than u32 counts.
        while (frames.items.len > 0) {
            const frame = &frames.items[frames.items.len - 1];
            if (frame.next == forward.offsets[frame.node + 1]) {
                try finish.append(arena, frame.node);
                _ = frames.pop();
                continue;
            }
            const k = frame.next;
            frame.next += 1;
            const child = forward.targets[k];
            if (seen[child] or !filter.takes(forward, k)) continue;
            seen[child] = true;
            try frames.append(arena, .{ .node = child, .next = forward.offsets[child] });
        }
    }
    @memset(seen, false);
    var groups: std.ArrayList([]const u32) = .empty;
    var stack: std.ArrayList(u32) = .empty;
    var f = finish.items.len;
    while (f > 0) {
        f -= 1;
        const start = finish.items[f];
        if (seen[start]) continue;
        var members: std.ArrayList(u32) = .empty;
        seen[start] = true;
        try stack.append(arena, start);
        while (stack.pop()) |v| {
            try members.append(arena, v);
            for (backward.offsets[v]..backward.offsets[v + 1]) |k| {
                const before = backward.targets[k];
                if (seen[before] or !filter.takes(backward, k)) continue;
                seen[before] = true;
                try stack.append(arena, before);
            }
        }
        std.mem.sort(u32, members.items, {}, std.sort.asc(u32));
        try groups.append(arena, try members.toOwnedSlice(arena));
    }
    std.mem.sort([]const u32, groups.items, {}, struct {
        fn less(_: void, x: []const u32, y: []const u32) bool {
            return x[0] < y[0];
        }
    }.less);
    return groups.items;
}

/// Finds the shortest cycle in one component after another, on one workspace.
///
/// Each start is walked back from, breadth first, no further than a cycle
/// shorter than the best can go. A start that was tried is taken out: a cycle
/// through it is no shorter than the best. What then has no edge in or none out
/// is on no cycle and goes too, so a ring costs one walk however long it is. The
/// worst is a component whose shortest cycle is long and which holds many: its
/// nodes times its edges.
pub const Search = struct {
    arena: std.mem.Allocator,
    forward: Adjacency,
    backward: Adjacency,
    filter: Filter,
    /// Each node's component, by its place in `components`' result.
    component: []const u32,
    /// The component being searched.
    id: u32 = 0,
    /// Whether a node may still lie on a shorter cycle.
    alive: []bool,
    /// Followed edges from and to live nodes of the component.
    ins: []u32,
    outs: []u32,
    /// Steps to the start of round `stamp`.
    dist: []u32,
    stamp: []u32,
    round: u32 = 0,
    queue: std.ArrayList(u32) = .empty,

    pub fn init(arena: std.mem.Allocator, forward: Adjacency, backward: Adjacency, filter: Filter, groups: []const []const u32) std.mem.Allocator.Error!Search {
        const n = forward.offsets.len - 1;
        const component = try arena.alloc(u32, n);
        for (groups, 0..) |members, id| for (members) |v| {
            component[v] = @intCast(id); // safe: no more components than nodes, which u32 counts.
        };
        const search: Search = .{
            .arena = arena,
            .forward = forward,
            .backward = backward,
            .filter = filter,
            .component = component,
            .alive = try arena.alloc(bool, n),
            .ins = try arena.alloc(u32, n),
            .outs = try arena.alloc(u32, n),
            .dist = try arena.alloc(u32, n),
            .stamp = try arena.alloc(u32, n),
        };
        @memset(search.alive, false);
        @memset(search.stamp, 0);
        return search;
    }

    /// The shortest cycle in component `id`, whose nodes are `members`, that
    /// passes through a node `starts` holds (null: any), written to `out` from
    /// that node back to it. Of the shortest it is the one with the lowest
    /// start, then the lowest node at each step. False when there is none.
    pub fn shortest(s: *Search, id: usize, members: []const u32, starts: ?[]const bool, out: *std.ArrayList(u32)) std.mem.Allocator.Error!bool {
        out.clearRetainingCapacity();
        s.id = @intCast(id); // safe: a place among the components `init` numbered.
        for (members) |v| {
            s.alive[v] = true;
            s.ins[v] = 0;
            s.outs[v] = 0;
        }
        for (members) |v| for (s.forward.offsets[v]..s.forward.offsets[v + 1]) |k| {
            if (!s.inside(s.forward, k)) continue;
            const child = s.forward.targets[k];
            s.outs[v] += 1;
            s.ins[child] += 1;
            if (child == v and (starts == null or starts.?[v]) and out.items.len == 0) try out.appendSlice(s.arena, &.{ v, v });
        };
        if (out.items.len > 0) return true;
        var best: usize = std.math.maxInt(usize);
        for (members) |v| {
            // A file that imports itself was looked for above: two is the least left.
            if (best == 2) break;
            if (!s.alive[v] or (starts != null and !starts.?[v])) continue;
            if (try s.around(v, best)) |length| {
                best = length;
                try s.trace(v, length, out);
            }
            try s.drop(v);
        }
        return out.items.len > 0;
    }

    /// Whether the edge at `k` of `adjacency` is followed to a live node of the
    /// component.
    fn inside(s: *const Search, adjacency: Adjacency, k: usize) bool {
        const v = adjacency.targets[k];
        return s.component[v] == s.id and s.alive[v] and s.filter.takes(adjacency, k);
    }

    /// The length of the shortest cycle through `start` if it is under `best`.
    /// `dist` then holds the steps to `start` of every node a shorter way from
    /// it than the cycle.
    fn around(s: *Search, start: u32, best: usize) std.mem.Allocator.Error!?usize {
        s.round += 1;
        s.queue.clearRetainingCapacity();
        s.stamp[start] = s.round;
        s.dist[start] = 0;
        try s.queue.append(s.arena, start);
        var head: usize = 0;
        while (head < s.queue.items.len) : (head += 1) {
            const v = s.queue.items[head];
            const length = @as(usize, s.dist[v]) + 1;
            if (length >= best) return null;
            for (s.backward.offsets[v]..s.backward.offsets[v + 1]) |k| {
                if (!s.inside(s.backward, k)) continue;
                const before = s.backward.targets[k];
                if (before == start) return length;
                if (s.stamp[before] == s.round) continue;
                s.stamp[before] = s.round;
                s.dist[before] = s.dist[v] + 1;
                try s.queue.append(s.arena, before);
            }
        }
        return null;
    }

    /// The cycle `around` measured, the lowest node at each step.
    fn trace(s: *Search, start: u32, length: usize, out: *std.ArrayList(u32)) std.mem.Allocator.Error!void {
        out.clearRetainingCapacity();
        try out.append(s.arena, start);
        var v = start;
        var left = length - 1;
        while (left > 0) : (left -= 1) {
            var next: ?u32 = null;
            for (s.forward.offsets[v]..s.forward.offsets[v + 1]) |k| {
                const child = s.forward.targets[k];
                if (!s.inside(s.forward, k) or s.stamp[child] != s.round or s.dist[child] != left) continue;
                if (next == null or child < next.?) next = child;
            }
            aegis.assert.invariant(next != null, "a node on the cycle has a neighbour one step nearer its start");
            v = next.?;
            try out.append(s.arena, v);
        }
        try out.append(s.arena, start);
    }

    /// Takes `start` out, and whatever is on no cycle without it.
    fn drop(s: *Search, start: u32) std.mem.Allocator.Error!void {
        s.alive[start] = false;
        s.queue.clearRetainingCapacity();
        try s.queue.append(s.arena, start);
        while (s.queue.pop()) |v| {
            for (s.forward.offsets[v]..s.forward.offsets[v + 1]) |k| {
                if (!s.inside(s.forward, k)) continue;
                const child = s.forward.targets[k];
                s.ins[child] -= 1;
                if (s.ins[child] == 0) try s.lose(child);
            }
            for (s.backward.offsets[v]..s.backward.offsets[v + 1]) |k| {
                if (!s.inside(s.backward, k)) continue;
                const before = s.backward.targets[k];
                s.outs[before] -= 1;
                if (s.outs[before] == 0) try s.lose(before);
            }
        }
    }
    fn lose(s: *Search, v: u32) std.mem.Allocator.Error!void {
        s.alive[v] = false;
        try s.queue.append(s.arena, v);
    }
};
