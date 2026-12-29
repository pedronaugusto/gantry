//! Internal storage shared by immutable slice owners.
const std = @import("std");

pub fn Store(comptime T: type) type {
    return struct {
        pub const State = struct {
            arena: std.heap.ArenaAllocator,
            items: []const T = &.{},

            /// By a pointer that writes nothing, as `Owner` holds it.
            pub fn deinit(state: *const State) void {
                var arena = state.arena;
                arena.child_allocator.destroy(state);
                arena.deinit();
            }
        };
        /// Move this owner; do not copy it and deinitialize it twice.
        pub const Owner = struct {
            /// gantry's own: what the handle holds is read by its methods.
            state: *const State,

            /// Borrows read-only results until deinit.
            pub fn items(self: *const Owner) []const T {
                return self.state.items;
            }
            pub fn deinit(self: *Owner) void {
                self.state.deinit();
                self.* = undefined;
            }
        };
        pub fn create(gpa: std.mem.Allocator) std.mem.Allocator.Error!*State {
            const state = try gpa.create(State);
            state.* = .{ .arena = .init(gpa) };
            return state;
        }
    };
}
