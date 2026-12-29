//! Owned lexical recovery from an anonymous source buffer.
const t = @import("types.zig");
const store = @import("imports/State.zig");

/// Move this owner; do not copy it and deinitialize it twice.
pub const Imports = struct {
    /// gantry's own: what the handle holds is read by its methods.
    state: *const store,

    /// Borrows read-only recovered references until deinit.
    pub fn items(self: *const Imports) []const t.Spec {
        return self.state.recovery.specs;
    }
    /// Import-shaped constructs outside lexical recovery. Source paths are null
    /// because `imports` receives anonymous bytes; scans supply selected paths.
    pub fn unsupported(self: *const Imports) []const t.UnsupportedReference {
        return self.state.recovery.unsupported;
    }
    pub fn deinit(self: *Imports) void {
        self.state.deinit();
        self.* = undefined;
    }
};
