//! Where a value of a TOML document is written, by the way to it.
const std = @import("std");
const gantry = @import("gantry");
const strand = @import("strand");
const Allocator = std.mem.Allocator;

/// A step into a document: a table's key, or an array's element.
pub const Step = union(enum) { field: []const u8, index: usize };

/// The place of the value at `path` in `source`, or of the nearest table that would
/// hold it, or null when the document does not lead there.
pub fn of(arena: Allocator, source: []const u8, path: []const Step) error{OutOfMemory}!?gantry.Position {
    var steps = path.len;
    while (steps > 0) : (steps -= 1) {
        var diagnostics: strand.core.Diagnostics = .{};
        strand.toml.parseLeakySeeded(Walk{ .path = path[0..steps] }, arena, source, .{ .diagnostics = &diagnostics }) catch |cause| switch (cause) {
            error.Found => return .{ .offset = diagnostics.offset, .line = diagnostics.line orelse 1, .column = diagnostics.column orelse 1 },
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
    }
    return null;
}

/// Reads a document as far as the value at `path` and stops there, `error.Found`:
/// the reader's diagnostics then have its place.
const Walk = struct {
    path: []const Step,

    pub fn strandDeserializeSeed(self: Walk, access: anytype) (@TypeOf(access.*).Error || error{Found})!void {
        const event = try access.peek();
        if (self.path.len == 0) return error.Found;
        if (event != .begin) return access.skip();
        const keyed = event.begin.kind == .map or event.begin.kind == .record;
        var compound = try access.begin(event.begin.kind);
        defer compound.abort();
        var index: usize = 0;
        while (try compound.hasNext()) : (index += 1) {
            const key: []const u8 = if (keyed) try compound.key([]const u8) else "";
            const here = switch (self.path[0]) {
                .field => |field| keyed and std.mem.eql(u8, field, key),
                .index => |wanted| !keyed and wanted == index,
            };
            if (here) try compound.elementSeed(Walk{ .path = self.path[1..] }) else _ = try compound.hold();
        }
        try compound.finish();
    }
};

/// Appends the way from `value` to the string that is `text` itself, the same
/// bytes at the same address, and tells whether there is one. An empty string has
/// no address of its own and is never found.
pub fn find(arena: Allocator, comptime T: type, value: T, text: []const u8, path: *std.ArrayList(Step)) error{OutOfMemory}!bool {
    switch (@typeInfo(T)) {
        .optional => |optional| if (value) |held| return find(arena, optional.child, held, text, path),
        .pointer => |pointer| {
            if (comptime T == []const u8) return text.len > 0 and value.ptr == text.ptr and value.len == text.len;
            for (value, 0..) |element, i| {
                try path.append(arena, .{ .index = i });
                if (try find(arena, pointer.child, element, text, path)) return true;
                _ = path.pop();
            }
        },
        .@"struct" => |structure| inline for (structure.field_names, structure.field_types) |field, Field| {
            try path.append(arena, .{ .field = field });
            if (try find(arena, Field, @field(value, field), text, path)) return true;
            _ = path.pop();
        },
        else => {},
    }
    return false;
}
