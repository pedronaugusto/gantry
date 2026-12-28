//! What a finding says, in one place for every report that says it in words.
const data_module = @import("../rules/data.zig");
const std = @import("std");
const Violation = data_module.Violation;
const Writer = std.Io.Writer;

/// What `f` says, in one line. `foreign` writes what is not gantry's own words, a
/// path, a name or a pattern, as the report's format quotes it.
pub fn write(w: *Writer, f: Violation, comptime foreign: fn (*Writer, []const u8) Writer.Error!void) Writer.Error!void {
    switch (f.reason) {
        .upward, .forbidden, .sibling => if (f.chain.len > 0) {
            try joined(w, f.chain, foreign);
            try w.writeAll(switch (f.reason) {
                .upward => " reaches a higher layer",
                .sibling => " reaches another group",
                else => " is a forbidden chain",
            });
        } else {
            try joined(w, &.{ f.edge.?.from, f.edge.?.to }, foreign);
            try w.writeAll(switch (f.reason) {
                .upward => " goes up a layer",
                .sibling => " crosses into another group",
                else => " is forbidden",
            });
        },
        .entry => {
            try foreign(w, f.edge.?.from);
            try w.writeAll(" imports ");
            try foreign(w, f.edge.?.to);
            try w.writeAll(", which nothing may import");
        },
        .cycle => {
            try joined(w, f.chain, foreign);
            try w.writeAll(" is a cycle");
        },
        .reference => {
            try foreign(w, f.reference.?.from);
            try w.writeAll(" names ");
            try foreign(w, f.reference.?.name);
            if (f.reference.?.member) |m| {
                try w.writeByte('.');
                try foreign(w, m);
            }
        },
        .token => {
            try foreign(w, f.token.?.text);
            try w.writeAll(" is spelled outside its owners");
        },
        .missing => {
            try foreign(w, f.path.?);
            try w.writeAll(" is required and missing");
        },
        .unlayered => {
            try foreign(w, f.path.?);
            try w.writeAll(" is in no layer");
        },
        .unreached => {
            try foreign(w, f.path.?);
            try w.writeAll(" is reached from no entry");
        },
        .unmet => {
            try foreign(w, f.path.?);
            try w.writeAll(" imports nothing the rule asks for");
        },
        .dependents, .dependencies => {
            const m = f.measure.?;
            try foreign(w, f.path.?);
            try w.print("{s} {d} file{s}, {s} the limit of {d}", .{
                if (f.reason == .dependents) " is imported by" else " imports",
                m.count,
                if (m.count == 1) "" else "s",
                if (m.count < m.limit) "under" else "over",
                m.limit,
            });
        },
        .undeclared => {
            try foreign(w, f.package.?);
            try w.writeAll(" is imported and not declared in ");
            try foreign(w, f.path.?);
        },
        .unused => {
            try foreign(w, f.dependency.?.name);
            try w.writeAll(" is declared in ");
            try foreign(w, f.dependency.?.manifest);
            try w.writeAll(" and imported by no file it governs");
        },
        .stale => {
            try w.writeAll("the allowance from ");
            try foreign(w, f.allowance.?.from);
            try w.writeAll(" to ");
            try foreign(w, f.allowance.?.to);
            if (f.allowance.?.kind) |kind| try w.print(" of kind {s}", .{@tagName(kind)});
            try w.writeAll(" exempts nothing");
        },
    }
}

/// `paths` with an arrow between each.
fn joined(w: *Writer, paths: []const []const u8, comptime foreign: fn (*Writer, []const u8) Writer.Error!void) Writer.Error!void {
    for (paths, 0..) |p, i| {
        if (i > 0) try w.writeAll(" -> ");
        try foreign(w, p);
    }
}
