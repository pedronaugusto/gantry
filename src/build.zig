//! A configured Zig build, as Zig's build protocol hands it over: `zig build --listen=-` sends a
//! handshake, then the path of its serialized `std.Build.Configuration`. This reads that
//! protocol's frames (`notification`), loads the configuration under bounds (`load`), and lists
//! the modules it compiles with each one's root file and what each import name leads to
//! (`modules`): the build's module table, which a linter or a language server resolves an
//! `@import` of a module name through. Starting the build is the caller's: it runs a child and
//! hands its output here.
const std = @import("std");
const builtin = @import("builtin");
const C = std.Build.Configuration;
const Io = std.Io;

/// The loader of Zig 0.17's serialized configuration, under bounds.
pub const configuration = @import("build/configuration.zig");
pub const load = configuration.load;
pub const LoadError = configuration.LoadError;
pub const LoadOptions = configuration.LoadOptions;
pub const Limits = configuration.Limits;
pub const LoadDiagnostics = configuration.LoadDiagnostics;

/// What `notification` fails with: a build that did not configure, output that is not this Zig's
/// build protocol, the reader's own failure, or memory.
pub const NotificationError = error{
    BuildConfigurationFailed,
    MalformedBuildHandshake,
    MalformedConfigurationPath,
    MissingBuildConfiguration,
    ProtocolFrameTooLong,
    TruncatedProtocolFrame,
    UnexpectedBuildProtocolMessage,
    UnsupportedBuildProtocol,
    ReadFailed,
    OutOfMemory,
};

/// The path of the configuration a build's protocol output names: a handshake of this Zig's
/// build protocol, then one configuration message. Every frame is bounded, and read into memory
/// here or on `a`, so `reader` needs no buffer of its own. A build that failed to configure is
/// `error.BuildConfigurationFailed` as soon as it says so, the errors it sends left unread.
pub fn notification(a: std.mem.Allocator, reader: *Io.Reader) NotificationError![]const u8 {
    var handshake = false;
    var path: ?[]const u8 = null;
    errdefer if (path) |held| a.free(held);
    var frames: usize = 0;
    while (true) {
        var bytes: [@sizeOf(std.zig.Server.Message.Header)]u8 = undefined;
        const got = try reader.readSliceShort(&bytes);
        if (got == 0) break;
        if (got < bytes.len) return error.TruncatedProtocolFrame;
        var fields: Io.Reader = .fixed(&bytes);
        const header = fields.takeStruct(std.zig.Server.Message.Header, .little) catch |err| switch (err) {
            error.EndOfStream => return error.TruncatedProtocolFrame,
            else => |e| return e,
        };
        frames += 1;
        if (frames > 64 or header.bytes_len > 8 * 1024 * 1024) return error.ProtocolFrameTooLong;
        switch (header.tag) {
            .bsp_handshake => {
                if (handshake or path != null or header.bytes_len != @sizeOf(std.zig.Server.Message.Handshake)) return error.MalformedBuildHandshake;
                const hello = reader.takeStruct(std.zig.Server.Message.Handshake, .little) catch |err| switch (err) {
                    error.EndOfStream => return error.TruncatedProtocolFrame,
                    else => |e| return e,
                };
                if (hello.version != std.zig.Server.build_system_version) return error.UnsupportedBuildProtocol;
                if (hello.flags.unused != 0) return error.UnsupportedBuildProtocol;
                handshake = true;
            },
            .bsp_configuration => {
                if (!handshake or path != null or header.bytes_len == 0 or header.bytes_len > 32768) return error.MalformedConfigurationPath;
                const named_path = reader.readAllocAll(a, header.bytes_len) catch |err| switch (err) {
                    error.EndOfStream => return error.TruncatedProtocolFrame,
                    else => |e| return e,
                };
                path = named_path;
                if (std.mem.findScalar(u8, named_path, 0) != null) return error.MalformedConfigurationPath;
            },
            .bsp_configuration_failed => return error.BuildConfigurationFailed,
            // Compiler messages are not build-system handshake/configuration.
            else => return error.UnexpectedBuildProtocolMessage,
        }
    }
    return path orelse error.MissingBuildConfiguration;
}

/// A module of the configured build: where its root is and what its import names lead to.
pub const Module = struct {
    /// The root file, relative to the repository or absolute; null when the
    /// build generates it, unless the configuration holds all of it (`contents`).
    root: ?[]const u8,
    imports: []const Binding,
    /// The root's text where the build generates it whole as it configures: an options
    /// module (`b.addOptions`), its declarations constants. A reader takes it as the module's
    /// file, so what imports it names a file the program holds.
    contents: ?[]const u8 = null,
    /// A build script: the build runner compiles it, and the names it imports are its
    /// dependencies' build scripts, never the program's modules of those names.
    script: bool = false,
    pub const Binding = struct { name: []const u8, module: usize };
};

/// What `modules` reads a configuration with.
pub const ModulesOptions = struct {
    /// The package whose files are the repository's: the root build's, or under a development
    /// build (bay's), the root's dependency at the package's own directory.
    checked: C.Package.Index = .root,
    /// Zig's library, where a module the build roots there is read (std's test runner).
    zig_lib: ?[]const u8 = null,
    /// The directory a generated root whose text the configuration holds is named under: the
    /// caller's own namespace for files no disk holds.
    generated: []const u8,
};

/// The configured modules, as a reader resolves a name an import leads by: each module a
/// compile step reaches, its root file where the build names one (generated roots are not on
/// disk) and what each of its import names leads to.
pub fn modules(a: std.mem.Allocator, c: *const C, options: ModulesOptions) std.mem.Allocator.Error![]const Module {
    var indices: std.array_hash_map.Auto(C.Module.Index, void) = .empty;
    var pending: std.ArrayList(C.Module.Index) = .empty;
    // A test's own runner (`test_runner`), which Zig compiles with the bindings of the test's
    // root module: the runner's file is a module of its own over those bindings.
    var runners: std.ArrayList(struct { path: C.LazyPath.Index, module: C.Module.Index }) = .empty;
    for (c.steps) |step| {
        const compiled = step.extended.cast(c, C.Step.Compile) orelse continue;
        try pending.append(a, compiled.root_module);
        switch (compiled.test_runner.u) {
            .default => {},
            .simple, .server => |path| try runners.append(a, .{ .path = path, .module = compiled.root_module }),
        }
    }
    while (pending.pop()) |id| {
        if ((try indices.getOrPut(a, id)).found_existing) continue;
        const imports = id.get(c).import_table.get(c).imports.mal;
        for (imports.items(.module)) |imported| try pending.append(a, imported);
    }
    const out = try a.alloc(Module, indices.count());
    for (indices.keys(), out) |id, *module| {
        const configured = id.get(c);
        const table = configured.import_table.get(c).imports.mal;
        const bindings = try a.alloc(Module.Binding, table.len);
        for (table.items(.name), table.items(.module), bindings) |name, imported, *binding| {
            binding.* = .{ .name = name.slice(c), .module = indices.getIndex(imported).? };
        }
        module.* = .{ .root = try moduleRoot(a, c, options.checked, configured.root_source_file, options.zig_lib), .imports = bindings };
        // A generated root is named by its text: a step's index shifts between the builds of
        // several targets, and one text is one module whatever build made it.
        if (module.root == null) if (try optionsOf(a, c, configured.root_source_file)) |contents| {
            module.root = try named(a, try a.print("{s}/{x:0>16}/options.zig", .{ options.generated, std.hash.Wyhash.hash(0, contents) }));
            module.contents = contents;
        } else if (embedOf(c, configured.root_source_file)) |contents| {
            const generated = configured.root_source_file.unwrap().?.get(c).generated;
            module.root = try named(a, try a.print("{s}/{x:0>16}/{s}", .{ options.generated, std.hash.Wyhash.hash(0, contents), generated.sub_path.slice(c) }));
            module.contents = contents;
        } else if (copyOf(c, configured.root_source_file)) |copied| {
            // The same bytes as the file it copies, which the module reads as that file.
            if (try rootPath(a, c, options.checked, @fromBackingInt(@backingInt(copied.source)))) |source| {
                module.root = if (copied.under.len == 0) source else try named(a, try Io.Dir.path.join(a, &.{ source, copied.under }));
            }
        };
    }
    var all: std.ArrayList(Module) = .fromOwnedSlice(out);
    for (runners.items) |runner| {
        const root = (try moduleRoot(a, c, options.checked, @fromBackingInt(@backingInt(runner.path)), options.zig_lib)) orelse continue;
        try all.append(a, .{ .root = root, .imports = all.items[indices.getIndex(runner.module).?].imports });
    }
    return all.items;
}

/// The text an options step (`b.addOptions`) writes at `index`, the root of a module, as the
/// step writes it: its contents, then each path option as `pub const NAME: []const u8`. A path
/// is the run's (an artifact's, a file's, a directory's: the step writes it only as it runs), so
/// its value is `undefined` here; its name and type are the configuration's, and they are what a
/// reader reads of it.
fn optionsOf(a: std.mem.Allocator, c: *const C, index: C.LazyPath.OptionalIndex) std.mem.Allocator.Error!?[]const u8 {
    const path = (index.unwrap() orelse return null).get(c);
    if (path != .generated or path.generated.flags.up != 0) return null;
    for (c.steps) |step| {
        const options = step.extended.cast(c, C.Step.Options) orelse continue;
        if (options.generated_file != path.generated.index) continue;
        var text: Io.Writer.Allocating = .init(a);
        // The writer's one failure is memory.
        text.writer.writeAll(options.contents.slice(c)) catch return error.OutOfMemory;
        for ([_][]const C.Step.Options.NamedPath{ options.files.slice, options.directories.slice, options.untracked_paths.slice }) |paths| for (paths) |each| {
            text.writer.print("pub const {f}: []const u8 = undefined;\n", .{std.zig.fmtId(each.name.slice(c))}) catch return error.OutOfMemory;
        };
        return text.written();
    }
    return null;
}

/// The bytes a WriteFile step embeds at `index`, the root of a module: content the
/// configuration holds (`b.addWriteFiles().add(name, bytes)`). A file it copies is the run's.
fn embedOf(c: *const C, index: C.LazyPath.OptionalIndex) ?[]const u8 {
    const path = (index.unwrap() orelse return null).get(c);
    if (path != .generated or path.generated.flags.up != 0) return null;
    for (c.steps) |step| {
        const files = step.extended.cast(c, C.Step.WriteFile) orelse continue;
        if (files.generated_directory != path.generated.index) continue;
        for (files.embeds.slice) |embed| if (std.mem.eql(u8, embed.sub_path.slice(c), path.generated.sub_path.slice(c))) return embed.contents.slice(c);
    }
    return null;
}

/// The source a WriteFile step copies to `index`, the root of a module: a file it copies
/// (`addCopyFile`), or a directory it copies (`addCopyDirectory`) with the path under it, where
/// the directory's extension filters let the file through. A file it embeds is `embedOf`'s.
fn copyOf(c: *const C, index: C.LazyPath.OptionalIndex) ?struct { source: C.LazyPath.Index, under: []const u8 } {
    const path = (index.unwrap() orelse return null).get(c);
    if (path != .generated or path.generated.flags.up != 0) return null;
    const wanted = path.generated.sub_path.slice(c);
    for (c.steps) |step| {
        const files = step.extended.cast(c, C.Step.WriteFile) orelse continue;
        if (files.generated_directory != path.generated.index) continue;
        for (files.copies.slice) |copy| if (std.mem.eql(u8, copy.sub_path.slice(c), wanted)) return .{ .source = copy.src_file, .under = "" };
        for (files.directories.slice) |directory| {
            const base = directory.sub_path.slice(c);
            const under = if (base.len == 0) wanted else if (wanted.len > base.len and std.mem.startsWith(u8, wanted, base) and wanted[base.len] == '/') wanted[base.len + 1 ..] else continue;
            if (!copiedExtension(c, directory, Io.Dir.path.extension(under))) continue;
            return .{ .source = directory.src_path, .under = under };
        }
    }
    return null;
}

/// Whether a directory copy takes a file of `extension`: one its includes name, where it has
/// them, and none its excludes name.
fn copiedExtension(c: *const C, directory: C.Step.WriteFile.Directory, extension: []const u8) bool {
    if (directory.include_extensions.slice(c)) |included| {
        for (included) |each| {
            if (std.mem.eql(u8, each.slice(c), extension)) break;
        } else return false;
    }
    if (directory.exclude_extensions.slice(c)) |excluded| {
        for (excluded) |each| if (std.mem.eql(u8, each.slice(c), extension)) return false;
    }
    return true;
}

/// A module's root file as `rootPath` names it, or a file of Zig's library (`b.graph.path(.zig_lib,
/// ...)`) where the build roots it there and the reader was told where the library is.
fn moduleRoot(a: std.mem.Allocator, c: *const C, checked: C.Package.Index, index: C.LazyPath.OptionalIndex, zig_lib: ?[]const u8) !?[]const u8 {
    const path = (index.unwrap() orelse return null).get(c);
    if (path == .relative and path.relative.flags.base == .zig_lib) {
        return try named(a, try Io.Dir.path.join(a, &.{ zig_lib orelse return null, path.relative.sub_path.slice(c) }));
    }
    return rootPath(a, c, checked, index);
}

/// Where a module's root file is, relative to the repository's root: the checked
/// package's files are the repository's, wherever the configured build sits.
fn rootPath(a: std.mem.Allocator, c: *const C, checked: C.Package.Index, index: C.LazyPath.OptionalIndex) !?[]const u8 {
    const path = (index.unwrap() orelse return null).get(c);
    switch (path) {
        .source_path => |source| {
            if (source.owner == checked) return try named(a, source.sub_path.slice(c));
            const package = source.owner.get(c) orelse return try named(a, source.sub_path.slice(c));
            const own = checked.get(c) orelse return try named(a, try Io.Dir.path.join(a, &.{ package.root_path.slice(c), source.sub_path.slice(c) }));
            return try packagePath(a, own.root_path.slice(c), package.root_path.slice(c), source.sub_path.slice(c));
        },
        .relative => |relative| return if (relative.flags.base == .cwd) try named(a, relative.sub_path.slice(c)) else null,
        .generated => return null,
    }
}

/// A file of the package at `root`, as a reader names it: relative to the repository when that
/// package is the checked one reached again (a build that depends on its own package twice,
/// as a benchmark built in another mode does, has two packages at one directory), else
/// where the package is.
pub fn packagePath(a: std.mem.Allocator, checked_root: []const u8, root: []const u8, sub_path: []const u8) std.mem.Allocator.Error![]const u8 {
    const own = try Io.Dir.path.resolveAlloc(a, &.{checked_root});
    const other = try Io.Dir.path.resolveAlloc(a, &.{root});
    if (std.mem.eql(u8, own, other)) return try named(a, sub_path);
    return try named(a, try Io.Dir.path.join(a, &.{ root, sub_path }));
}

/// A path of the configured build with `/` on every host, on `a`. Zig's build keeps a module's
/// paths with `\` on Windows (`std.Build.Graph.dupePath`), so a Windows configuration hands them
/// over so.
pub fn named(a: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]const u8 {
    const name = try a.dupe(u8, path);
    if (builtin.target.os.tag == .windows) std.mem.replaceScalar(u8, name, '\\', '/');
    return name;
}
