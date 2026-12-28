//! Lines and byte columns of offsets in one source, for the references a scan
//! keeps.
const std = @import("std");
const aegis = @import("aegis");
const t = @import("types.zig");

/// Where each line of a source starts, as far as offsets are asked for.
pub const Lines = struct {
    starts: []const usize,

    /// The lines of `source` that start at or before `last`.
    pub fn init(arena: std.mem.Allocator, source: []const u8, last: usize) std.mem.Allocator.Error!Lines {
        const text = source[0..@min(last, source.len)];
        const starts = try arena.alloc(usize, std.mem.countScalar(u8, text, '\n') + 1);
        starts[0] = 0;
        var n: usize = 1;
        var from: usize = 0;
        while (std.mem.findScalarPos(u8, text, from, '\n')) |newline| {
            from = newline + 1;
            starts[n] = from;
            n += 1;
        }
        aegis.assert.invariant(n == starts.len, "a start for every line");
        return .{ .starts = starts };
    }
    /// The place of `offset`, on the last line for one past the source, as a
    /// caller's frontend can give.
    pub fn at(l: Lines, offset: usize) t.Position {
        const line = std.sort.partitionPoint(usize, l.starts, offset, struct {
            fn before(asked: usize, start: usize) bool {
                return start <= asked;
            }
        }.before);
        aegis.assert.invariant(line > 0, "the first line starts at 0");
        return .{ .offset = offset, .line = line, .column = (offset - l.starts[line - 1]) +| 1 };
    }
};

/// `specs` with the line and column of each offset in `source`. A source
/// with none builds no table.
pub fn locate(arena: std.mem.Allocator, source: []const u8, specs: []const t.Spec) std.mem.Allocator.Error![]const t.Spec {
    if (specs.len == 0) return specs;
    var last: usize = 0;
    for (specs) |spec| last = @max(last, spec.offset);
    const lines: Lines = try .init(arena, source, last);
    const placed = try arena.dupe(t.Spec, specs);
    for (placed) |*spec| {
        const at = lines.at(spec.offset);
        spec.line = at.line;
        spec.column = at.column;
    }
    return placed;
}
