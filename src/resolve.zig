const config_module = @import("lang/go/config.zig");
const tsconfig_module = @import("tsconfig.zig");
const config_module_ = @import("lang/nim/config.zig");
const path_module = @import("resolve/path.zig");
const languages_module = @import("lang.zig");
const std = @import("std");
const sweep = @import("sweep");
const p = @import("path.zig");
const t = @import("types.zig");
pub const PythonInitializers = enum { ancestors, explicit, modulefinder };
pub const NamedModule = struct { name: []const u8, path: []const u8, from: []const u8 = "**" };
pub const GoModule = config_module.Module;
/// The length of the longest of `paths`, for `Context.longest`.
pub fn longest(paths: []const []const u8) usize {
    var most: usize = 0;
    for (paths) |path| most = @max(most, path.len);
    return most;
}
pub const Context = struct {
    allocator: std.mem.Allocator,
    files: *const std.StringHashMapUnmanaged(void),
    /// The longest selected path's length: a name of plain parts that is
    /// longer names none of them.
    longest: usize = std.math.maxInt(usize),
    packages: *const std.StringHashMapUnmanaged(std.ArrayList([]const u8)),
    go_modules: []const GoModule,
    go_workspaces: []const config_module.Workspace = &.{},
    named_modules: []const NamedModule,
    /// Each named module's `from`, compiled, in the same order.
    named_from: []const *const sweep.Pattern,
    include_roots: []const []const u8,
    python_roots: []const []const u8,
    python_initializers: PythonInitializers = .ancestors,
    python_reexports: *const std.StringHashMapUnmanaged([]const []const u8) = &.empty,
    ts_configs: []const tsconfig_module.Config = &.{},
    nim_configs: []const config_module_.Config = &.{},
    java_packages: *const std.StringHashMapUnmanaged(std.ArrayList([]const u8)) = &.empty,
    /// The length of the longest of their names: a longer prefix is none.
    java_longest: usize = std.math.maxInt(usize),
    /// The selected file `name` and one of `suffixes` spell under `root`. A
    /// miss frees what it allocated, newest first, so that a long name tried
    /// many ways keeps nothing in an arena.
    pub fn candidate(c: Context, root: []const u8, name: []const u8, suffixes: []const []const u8) std.mem.Allocator.Error!?[]const u8 {
        for (suffixes) |suffix| {
            const raw = path_module.spell(c.allocator, root, name, suffix) catch |err| switch (err) {
                error.InvalidPath => return null,
                else => |e| return e,
            };
            defer c.allocator.free(raw);
            const norm = p.normalize(c.allocator, raw) catch |err| switch (err) {
                error.InvalidPath => continue,
                else => |e| return e,
            };
            if (c.files.contains(norm)) return norm;
            c.allocator.free(norm);
        }
        return null;
    }
    pub fn targets(c: Context, from: []const u8, language: t.Language, spec: t.Spec) t.ResolveError![]const []const u8 {
        return switch (language) {
            inline else => |lang| @field(languages_module, @tagName(lang)).resolve(c, from, spec),
        };
    }
    pub fn python(c: Context, out: *std.ArrayList([]const u8), root: []const u8, rel: []const u8) std.mem.Allocator.Error!void {
        // Only follow ancestors after the full module resolves: importing an
        // attribute from a package must not invent a module for that attribute.
        const target = try c.candidate(root, rel, if (rel.len == 0) &.{"__init__.py"} else &.{ ".py", "/__init__.py" });
        if (target) |v| {
            try out.append(c.allocator, v);
            if (c.python_initializers == .explicit) return;
            var parent = p.dir(rel);
            while (parent.len > 0) : (parent = p.dir(parent)) {
                if (parent.len > c.longest) continue;
                if (try c.candidate(root, parent, &.{"/__init__.py"})) |init| try out.append(c.allocator, init);
            }
        }
    }
};
