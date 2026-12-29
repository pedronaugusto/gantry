//! Construction storage for the public analysis owner.
const reach_module = @import("reach.zig");
const std = @import("std");
const t = @import("../types.zig");
const State = @This();
allocator: std.mem.Allocator,
arena: std.heap.ArenaAllocator,
layers: []const t.Layer = &.{},
cycles: []const t.Cycle = &.{},
components: []const []const []const u8 = &.{},
/// Sorted node paths; positions in them number the adjacency.
paths: []const []const u8 = &.{},
forward: Adjacency = empty,
backward: Adjacency = empty,
coupling: []const t.Coupling = &.{},
directory_coupling: []const t.Coupling = &.{},
const Adjacency = reach_module.Adjacency;
const empty: Adjacency = .{ .offsets = &.{}, .targets = &.{} };

pub fn init(gpa: std.mem.Allocator) std.mem.Allocator.Error!*State {
    const self = try gpa.create(State);
    self.* = .{ .allocator = gpa, .arena = .init(gpa) };
    return self;
}
/// By a pointer that writes nothing, as the handles hold it.
pub fn deinit(self: *const State) void {
    const gpa = self.allocator;
    var arena = self.arena;
    gpa.destroy(self);
    arena.deinit();
}
