//! The `gantry` program: `gantry.toml` read, its project checked, and the exit code.
const std = @import("std");
const ensign = @import("ensign");
const Cli = @import("program/cli.zig").Cli;
const runner = @import("program/run.zig");

pub fn main(init: std.process.Init) !void {
    // `--help`, `--version` and mistakes are answered here, and the program exits.
    const cli = ensign.parseOrExit(Cli, init);
    var out_buffer: [8192]u8 = undefined;
    var out = ensign.stdout(init.io, &out_buffer);
    var errors_buffer: [1024]u8 = undefined;
    var errors = ensign.stderr(init.io, &errors_buffer);
    const status = finished(init, cli, &out.interface, &errors.interface) catch |cause| switch (cause) {
        // The writer has why a write failed: a cancel in either ends the program as one.
        error.WriteFailed => {
            if (out.err) |why| if (why == error.Canceled) return error.Canceled;
            if (errors.err) |why| if (why == error.Canceled) return error.Canceled;
            std.process.exit(runner.failed);
        },
        error.OutOfMemory => {
            std.log.err("out of memory", .{});
            std.process.exit(runner.failed);
        },
        error.Canceled => return error.Canceled,
    };
    if (status != runner.clean) std.process.exit(status);
}

/// The run's exit code once all it wrote is out: a report cut short is no report.
fn finished(init: std.process.Init, cli: Cli, out: *std.Io.Writer, errors: *std.Io.Writer) runner.Error!u8 {
    const status = try runner.run(init.gpa, init.io, .cwd(), cli, out, errors);
    try out.flush();
    try errors.flush();
    return status;
}
