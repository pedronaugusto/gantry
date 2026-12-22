//! Two names `gantry` has itself, under the module they had before it read Zig. The one reason it is
//! here: a released preflight imports `gantry.zig`, and gantry's own gate builds that preflight over
//! this tree. It goes in the first minor release after preflight imports `gantry` alone.
const gantry = @import("gantry");

/// `gantry.zig_frontend`: gantry reads `.zig` files with or without it.
pub const frontend: gantry.Frontend = gantry.zig_frontend;
/// `gantry.zig_build`.
pub const build = gantry.zig_build;
