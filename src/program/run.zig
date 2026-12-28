//! One run: the configuration read, the files selected and scanned, the rules
//! checked and a report written.
const std = @import("std");
const cli_module = @import("cli.zig");
const config_module = @import("config.zig");
const gantry = @import("gantry");
const select_module = @import("select.zig");
const Cli = cli_module.Cli;
const Writer = std.Io.Writer;

/// What ends a run without an exit code of its own.
pub const Error = error{ WriteFailed, OutOfMemory, Canceled };

/// Exit codes: nothing at `error`, a finding at `error`, and a check that could not
/// be made.
pub const clean = 0;
pub const found = 1;
pub const failed = 2;

/// The most bytes `gantry.toml` may hold.
const config_bytes = 1 << 20;

/// Runs `cli` from `cwd`: the report goes to `out`, and what stops or spoils a run
/// to `errors`. Neither is flushed. The result is the exit code.
pub fn run(gpa: std.mem.Allocator, io: std.Io, cwd: std.Io.Dir, cli: Cli, out: *Writer, errors: *Writer) Error!u8 {
    if (cli.misuse()) |mistake| return complain(errors, "{s}", .{mistake});
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const directory = std.Io.Dir.path.dirname(cli.config) orelse ".";
    const root = cwd.openDir(io, directory, .{ .iterate = true }) catch |cause| switch (cause) {
        error.Canceled => return error.Canceled,
        else => return complain(errors, "{s}: {t}", .{ directory, cause }),
    };
    defer root.close(io);
    const name = std.Io.Dir.path.basename(cli.config);
    const config_reader: gantry.DirReader = .{ .dir = .of(root), .limit = .limited(config_bytes) };
    const source = config_reader.read(arena, io, name) catch |cause| switch (cause) {
        error.OutOfMemory, error.Canceled => |stop| return stop,
        error.FileNotFound => return complain(errors, "{s} is not here; --config names another", .{cli.config}),
        else => return complain(errors, "{s}: {t}", .{ cli.config, cause }),
    };
    const loaded = config_module.read(arena, cli.config, source.?, errors) catch |cause| switch (cause) {
        error.InvalidConfig => return failed,
        error.WriteFailed, error.OutOfMemory => |stop| return stop,
    };

    const files = loaded.config.files;
    var paths = select_module.select(gpa, io, root, files) catch |cause| switch (cause) {
        error.OutOfMemory, error.Canceled => |stop| return stop,
        else => return complain(errors, "listing the files: {t}", .{cause}),
    };
    defer paths.deinit();
    const reader: gantry.DirReader = .{ .dir = .of(root), .limit = .limited64(files.max_bytes) };
    var diagnostics: gantry.Diagnostics = .init(gpa);
    defer diagnostics.deinit();
    var options = loaded.options;
    options.diagnostics = &diagnostics;
    var graph = gantry.scan(gpa, io, paths.items(), reader, gantry.DirReader.read, options) catch |cause| switch (cause) {
        error.OutOfMemory, error.Canceled => |stop| return stop,
        else => return unscanned(arena, io, reader, errors, cause, diagnostics.failure),
    };
    defer graph.deinit();
    var findings = graph.check(gpa, loaded.rules) catch |cause| switch (cause) {
        error.OutOfMemory => return error.OutOfMemory,
        // `config.read` refused what the rest are about, so this is a fault here.
        else => return complain(errors, "checking: {t}", .{cause}),
    };
    defer findings.deinit();
    for (findings.items()) |finding| {
        if (finding.allowance) |allowance| try config_module.locateAllowance(arena, name, source.?, &loaded, allowance);
    }

    const written = try report(gpa, io, cli, &loaded, &graph, findings.items(), reader, out, errors);
    if (!written) return failed;
    if (try unread(errors, &graph)) return failed;
    return if (findings.count(.@"error") > 0) found else clean;
}

/// Writes the report `cli` asks for; false when it could not be made.
fn report(gpa: std.mem.Allocator, io: std.Io, cli: Cli, loaded: *const config_module.Loaded, graph: *const gantry.Graph, findings: []const gantry.rules.Violation, reader: gantry.DirReader, out: *Writer, errors: *Writer) Error!bool {
    switch (cli.format) {
        .text => try gantry.report.text(out, findings),
        .markdown => try gantry.report.markdown(out, findings),
        .json => try gantry.report.json(out, graph, findings),
        .sarif => gantry.report.sarif(gpa, io, out, findings, reader, gantry.DirReader.read, .{ .uri_prefix = cli.uri_prefix }) catch |cause| switch (cause) {
            error.WriteFailed, error.OutOfMemory, error.Canceled => |stop| return stop,
            else => {
                _ = try complain(errors, "reading a file again for its columns: {t}", .{cause});
                return false;
            },
        },
        .dot, .mermaid => return draw(gpa, cli, loaded, graph, findings, out, errors),
    }
    return true;
}

fn draw(gpa: std.mem.Allocator, cli: Cli, loaded: *const config_module.Loaded, graph: *const gantry.Graph, findings: []const gantry.rules.Violation, out: *Writer, errors: *Writer) Error!bool {
    var options: gantry.report.Options = .{ .cluster = cli.cluster, .findings = findings };
    if (cli.cluster == .layer) {
        if (loaded.rules.ordered.len == 0) {
            _ = try complain(errors, "--cluster layer: {s} has no ordered rule", .{cli.config});
            return false;
        }
        options.layers = loaded.rules.ordered[0].layers;
    }
    var near: ?gantry.Graph = null;
    defer if (near) |*g| g.deinit();
    if (cli.around.len > 0) {
        near = graph.neighbours(gpa, cli.around, cli.steps) catch |cause| switch (cause) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidPattern, error.PatternTooLong => {
                _ = try complain(errors, "--around: {t}", .{cause});
                return false;
            },
        };
        if (near.?.paths().len == 0) {
            _ = try complain(errors, "--around: no file matches", .{});
            return false;
        }
    }
    const files = if (near) |*g| g else graph;
    var directories: ?gantry.Graph = null;
    defer if (directories) |*g| g.deinit();
    if (cli.depth) |depth| directories = files.aggregate(gpa, depth) catch |cause| switch (cause) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            _ = try complain(errors, "--depth: {t}", .{cause});
            return false;
        },
    };
    const drawn = if (directories) |*g| g else files;
    const result = if (cli.format == .dot) gantry.report.dot(gpa, out, drawn, options) else gantry.report.mermaid(gpa, out, drawn, options);
    result catch |cause| switch (cause) {
        error.WriteFailed, error.OutOfMemory => |stop| return stop,
        else => {
            _ = try complain(errors, "drawing: {t}", .{cause});
            return false;
        },
    };
    return true;
}

/// A line of the program's own on `errors`, and the exit code it stands for.
fn complain(errors: *Writer, comptime format: []const u8, args: anytype) Writer.Error!u8 {
    try errors.print("gantry: " ++ format ++ "\n", args);
    return failed;
}

/// Says why a scan ended, at the line of the import that ended it.
fn unscanned(arena: std.mem.Allocator, io: std.Io, reader: gantry.DirReader, errors: *Writer, cause: anyerror, failure: ?gantry.Diagnostics.Failure) Error!u8 {
    const f = failure orelse return complain(errors, "scanning: {t}", .{cause});
    const at = f.path orelse return complain(errors, "scanning, {t}: {t}", .{ f.phase, cause });
    const file = std.ascii.hexEscape(at, .lower);
    if (cause == error.StreamTooLong) return complain(errors, "{f}: larger than files.max_bytes", .{file});
    const offset = f.offset orelse return complain(errors, "{f}: {t}", .{ file, cause });
    const text = (reader.read(arena, io, at) catch |again| switch (again) {
        error.OutOfMemory, error.Canceled => |stop| return stop,
        else => return complain(errors, "{f}: byte {d}: {t}", .{ file, offset.raw(), cause }),
    }).?;
    const before = text[0..@min(offset.raw(), text.len)];
    const start = if (std.mem.findScalarLast(u8, before, '\n')) |newline| newline + 1 else 0;
    return complain(errors, "{f}:{d}:{d}: {t}", .{ file, std.mem.countScalar(u8, before, '\n') + 1, before.len - start + 1, cause });
}

/// Names each file the scan could not use, which the rules were not held to, and
/// tells whether there is one.
fn unread(errors: *Writer, graph: *const gantry.Graph) Writer.Error!bool {
    for (graph.invalid()) |file| {
        _ = try complain(errors, "{f}: {t}; the check is not whole without it: mend it, or leave it out with files.exclude", .{ std.ascii.hexEscape(file.path, .lower), file.cause });
    }
    return graph.invalid().len > 0;
}
