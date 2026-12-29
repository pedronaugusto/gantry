//! One owner for lexical references and the constructs recovery could not read.
const std = @import("std");
const t = @import("../types.zig");
const State = @This();
arena: std.heap.ArenaAllocator,
recovery: t.Recovery = .{},

pub fn create(gpa: std.mem.Allocator) std.mem.Allocator.Error!*State {
    const state = try gpa.create(State);
    state.* = .{ .arena = .init(gpa) };
    return state;
}
/// By a pointer that writes nothing, as the handles hold it.
pub fn deinit(state: *const State) void {
    var arena = state.arena;
    arena.child_allocator.destroy(state);
    arena.deinit();
}
