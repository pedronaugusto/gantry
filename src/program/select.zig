//! The files a run reads: what no `.gitignore` leaves out, less what the
//! configuration does.
//!
//! Only the ignore files under the root count, and not a user's own or one above
//! the root, so the same tree gives the same files on every machine.
const std = @import("std");
const gantry = @import("gantry");
const sweep = @import("sweep");
const Files = @import("config.zig").Files;

/// What selecting fails with: listing a directory, reading an ignore file, or a
/// pattern a check of the configuration would have refused.
pub const Error = gantry.WalkError || sweep.ignore.FileError || gantry.rules.CompileError;

/// The files `files` takes under `dir`, in path order. The caller frees them with
/// `deinit`.
pub fn select(gpa: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, files: Files) Error!gantry.Paths {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    var globs: gantry.rules.Globs = .{ .arena = scratch.allocator() };
    var checker: sweep.ignore.Checker = .init(.init(gpa, .{}), dir);
    defer checker.deinit();
    var selection: Selection = .{
        .io = io,
        .checker = &checker,
        .include = try globs.list(.path, files.include),
        .exclude = try globs.list(.path, files.exclude),
    };
    var paths = try gantry.walk(gpa, io, dir, &selection, Selection.keep);
    errdefer paths.deinit();
    if (selection.failure) |failure| return failure;
    return paths;
}

const Selection = struct {
    io: std.Io,
    checker: *sweep.ignore.Checker,
    include: []const *const gantry.rules.Pattern,
    exclude: []const *const gantry.rules.Pattern,
    /// The first ignore file that could not be read: the walk asks yes or no.
    failure: ?sweep.ignore.FileError = null,

    fn keep(s: *Selection, path: []const u8, kind: std.Io.File.Kind) bool {
        if (s.failure != null) return false;
        const directory = kind == .directory;
        // git's own directory is ignored by git without a line that says so.
        if (std.mem.eql(u8, std.Io.Dir.path.basename(path), ".git")) return false;
        // What is above `path` was asked about before it.
        if (gantry.rules.anyOf(s.exclude, path)) return false;
        const ignored = s.checker.match(s.io, path, if (directory) .dir else .file) catch |cause| {
            s.failure = cause;
            return false;
        };
        return !ignored.excluded and (directory or s.included(path));
    }
    /// Whether a pattern matches `path` or a directory above it.
    fn included(s: *const Selection, path: []const u8) bool {
        var end: usize = 0;
        while (std.mem.findScalarPos(u8, path, end, '/')) |slash| : (end = slash + 1) {
            if (gantry.rules.anyOf(s.include, path[0..slash])) return true;
        }
        return gantry.rules.anyOf(s.include, path);
    }
};
