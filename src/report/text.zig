//! Findings for a person: lines for a terminal, and a Markdown table for a pull
//! request.
//!
//! Paths, names and reasons are other people's bytes. Here each control
//! character, line separator, direction mark and byte that is not UTF-8 is written
//! as an escape, so a finding is one line and says what it seems to.
const aegis = @import("aegis");
const data_module = @import("../rules/data.zig");
const json_module = @import("json.zig");
const message_module = @import("message.zig");
const std = @import("std");
const Violation = data_module.Violation;
const t = @import("../types.zig");
const Writer = std.Io.Writer;

/// Findings as lines, in the order given:
///
///     src/core/log.zig:3:20: error: src/core/log.zig -> src/app/main.zig goes up a layer [layers]
///         core ships alone
///
/// The place is the file, line and byte column `Violation.location` has, as far
/// as it has them, which editors and CI logs link. The rule's `because` follows,
/// its lines indented. No findings write nothing.
pub fn text(w: *Writer, findings: []const Violation) Writer.Error!void {
    for (findings) |f| {
        const at = f.location();
        if (at.path.len > 0) {
            try plain(w, at.path);
            try position(w, at.at);
            try w.writeAll(": ");
        }
        try w.print("{s}: ", .{@tagName(f.severity)});
        try message_module.write(w, f, plain);
        try w.writeAll(" [");
        try plain(w, f.rule);
        try w.writeAll("]\n");
        var lines = std.mem.tokenizeAny(u8, f.because, "\r\n");
        while (lines.next()) |line| {
            try w.writeAll("    ");
            try plain(w, line);
            try w.writeByte('\n');
        }
    }
}

/// Findings as a Markdown table of severity, place, finding and rule, in the order
/// given, or the line `No findings.` Paths and names are code spans, so none is
/// read as Markdown, and the rule's `because` stands beside its name with its
/// punctuation escaped.
pub fn markdown(w: *Writer, findings: []const Violation) Writer.Error!void {
    if (findings.len == 0) return w.writeAll("No findings.\n");
    try w.writeAll("| Severity | Where | Finding | Rule |\n|---|---|---|---|\n");
    for (findings) |f| {
        try w.print("| {s} | ", .{@tagName(f.severity)});
        const at = f.location();
        if (at.path.len > 0) try span(w, at.path, at.at);
        try w.writeAll(" | ");
        try message_module.write(w, f, code);
        try w.writeAll(" | ");
        try code(w, f.rule);
        if (f.because.len > 0) {
            try w.writeAll(": ");
            try escaped(.prose, w, std.mem.trim(u8, f.because, " \r\n\t"));
        }
        try w.writeAll(" |\n");
    }
}

/// The line and column after a path, when they are known.
fn position(w: *Writer, at: ?t.Position) Writer.Error!void {
    if (at) |p| try w.print(":{d}:{d}", .{ p.line, p.column });
}

fn plain(w: *Writer, s: []const u8) Writer.Error!void {
    try escaped(.line, w, s);
}
fn code(w: *Writer, s: []const u8) Writer.Error!void {
    try span(w, s, null);
}

/// `s`, and the place `at` in it, as a Markdown code span in a table's cell. The
/// fence is one backtick longer than any run in `s`; no escape adds one.
fn span(w: *Writer, s: []const u8, at: ?t.Position) Writer.Error!void {
    var longest: usize = 0;
    var run: usize = 0;
    for (s) |c| {
        run = if (c == '`') run + 1 else 0;
        longest = @max(longest, run);
    }
    // A space keeps a backtick at either end off the fence. Markdown takes one
    // from each end, so an `s` with spaces of its own there needs them too, and
    // an empty one has to hold something.
    const padded = s.len == 0 or edged(s[0]) or (at == null and edged(s[s.len - 1]));
    try w.splatByteAll('`', longest + 1);
    if (padded) try w.writeByte(' ');
    try escaped(.cell, w, s);
    try position(w, at);
    if (padded) try w.writeByte(' ');
    try w.splatByteAll('`', longest + 1);
}
fn edged(c: u8) bool {
    return c == '`' or c == ' ';
}

/// Where a foreign text stands: on a line of its own, in a code span of a table's
/// cell, or in a cell as Markdown prose.
const Style = enum { line, cell, prose };

/// `s` with what does not print, or changes how the rest does, as an escape, and
/// `\` as `\\`, so no two strings are written alike.
fn escaped(comptime style: Style, w: *Writer, s: []const u8) Writer.Error!void {
    // Prose reads `\` as its own escape, so one that is to be seen is doubled.
    const slash = if (style == .prose) "\\\\" else "\\";
    var i: usize = 0;
    while (i < s.len) {
        const n = json_module.sequence(s, i) orelse {
            try w.print(slash ++ "x{x:0>2}", .{s[i]});
            i += 1;
            continue;
        };
        const character = s[i..][0..n];
        i += n;
        if (n > 1) {
            const decoded = switch (n) {
                2 => std.unicode.utf8Decode2(character[0..2].*),
                3 => std.unicode.utf8Decode3(character[0..3].*),
                4 => std.unicode.utf8Decode4(character[0..4].*),
                else => aegis.assert.never("a character is one to four bytes"),
            };
            const point = decoded catch aegis.assert.never("json.sequence found it valid");
            if (hidden(point)) try w.print(slash ++ "u{{{x}}}", .{point}) else try w.writeAll(character);
            continue;
        }
        switch (character[0]) {
            '\\' => try w.writeAll(slash ++ slash),
            // A line break in prose is the space it reads as.
            '\n' => try w.writeAll(if (style == .prose) " " else slash ++ "n"),
            '\r' => try w.writeAll(slash ++ "r"),
            '\t' => try w.writeAll(slash ++ "t"),
            0...0x08, 0x0b, 0x0c, 0x0e...0x1f, 0x7f => try w.print(slash ++ "x{x:0>2}", .{character[0]}),
            // A cell ends at one even inside a code span.
            '|' => try w.writeAll(if (style == .line) "|" else "\\|"),
            '`', '*', '_', '[', ']', '<', '>', '#', '~', '&', '$' => {
                if (style == .prose) try w.writeByte('\\');
                try w.writeByte(character[0]);
            },
            else => try w.writeByte(character[0]),
        }
    }
}

/// Whether `point` prints nothing and changes the line it stands in: the C1
/// controls, the line and paragraph separators, and the marks that set or override
/// a direction.
fn hidden(point: u21) bool {
    return switch (point) {
        0x80...0x9f, 0x061c, 0x200e, 0x200f, 0x2028...0x202e, 0x2066...0x2069 => true,
        else => false,
    };
}
