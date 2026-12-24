//! CommonMark's reference links (0.31.2, §4.7 and §6.3): the link reference
//! definitions a document holds, read before its links, and the destination
//! a full (`[text][label]`), collapsed (`[label][]`) or shortcut (`[label]`)
//! reference names. A label matches as CommonMark matches it: Unicode case
//! folded (xenoglyph's full folding), its whitespace trimmed and each run of
//! it one space; the first definition of a label is the one. A definition
//! stands where a paragraph could begin: not inside a fence, not indented
//! four spaces, not in a paragraph's continuation. Definitions inside block
//! quotes and list items are not read. A label is at most 999 bytes, as
//! CommonMark's, and link text past that is not read as a reference, so
//! every search for a closer is bounded.
const std = @import("std");
const xenoglyph = @import("xenoglyph");

pub const max_label = 999;

pub const Definitions = struct {
    /// Each normalized label's destination as written, escapes kept.
    targets: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// Where each definition lies, in order: no link is read inside one.
    spans: std.ArrayList(Span) = .empty,

    pub const Span = struct { start: usize, end: usize };

    /// The destination `label` names, or null when no definition has it.
    pub fn get(d: *const Definitions, arena: std.mem.Allocator, label: []const u8) std.mem.Allocator.Error!?[]const u8 {
        if (d.targets.count() == 0) return null;
        const key = try normalize(arena, label) orelse return null;
        return d.targets.get(key);
    }
};

/// Every link reference definition of `text`.
pub fn read(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!Definitions {
    var d: Definitions = .{};
    var i: usize = 0;
    var paragraph = false;
    var fence: Fence = .{};
    while (i < text.len) {
        const line_end = std.mem.findScalarPos(u8, text, i, '\n') orelse text.len;
        const next = if (line_end < text.len) line_end + 1 else text.len;
        const line = text[i..line_end];
        var indent: usize = 0;
        while (indent < line.len and line[indent] == ' ') : (indent += 1) {}
        const rest = line[indent..];
        if (fence.char != 0) {
            if (indent < 4 and fence.closedBy(rest)) fence = .{};
        } else if (blank(rest)) {
            paragraph = false;
        } else if (indent >= 4 or rest[0] == '\t') {
            // Indented code, or a paragraph's continuation: no definition.
        } else if (Fence.opens(rest)) |opened| {
            fence = opened;
            paragraph = false;
        } else if (!paragraph and rest[0] == '[') {
            if (try definition(arena, text, i + indent)) |def| {
                const entry = try d.targets.getOrPut(arena, def.label);
                if (!entry.found_existing) entry.value_ptr.* = def.destination;
                try d.spans.append(arena, .{ .start = i, .end = def.end });
                i = def.end;
                continue;
            }
            paragraph = true;
        } else {
            // An ATX heading is a line of its own; anything else is text.
            paragraph = rest[0] != '#';
        }
        i = next;
    }
    return d;
}

/// The fence a code block is in (CommonMark §4.5), or none while `char` is 0.
/// A line is read without its indentation, which is under four spaces.
pub const Fence = struct {
    char: u8 = 0,
    len: usize = 0,

    /// The fence the line `rest` opens. Backticks followed by another on
    /// their line are a code span's, for a backtick fence's info string
    /// holds none.
    pub fn opens(rest: []const u8) ?Fence {
        if (rest.len == 0 or (rest[0] != '`' and rest[0] != '~')) return null;
        var n: usize = 0;
        while (n < rest.len and rest[n] == rest[0]) : (n += 1) {}
        if (n < 3 or (rest[0] == '`' and std.mem.findScalar(u8, rest[n..], '`') != null)) return null;
        return .{ .char = rest[0], .len = n };
    }

    /// Whether the line `rest` closes it: a run as long, and nothing after it.
    pub fn closedBy(f: Fence, rest: []const u8) bool {
        var n: usize = 0;
        while (n < rest.len and rest[n] == f.char) : (n += 1) {}
        return n >= f.len and blank(rest[n..]);
    }
};

/// Where the block holding `at` ends, which is the farthest a code span
/// opened there can close: the next line that cannot continue it, or the end
/// of the line for a heading.
pub fn blockEnd(text: []const u8, at: usize) usize {
    const line = if (std.mem.findScalarLast(u8, text[0..at], '\n')) |newline| newline + 1 else 0;
    var next = lineAfter(text, at);
    if (heading(inContainer(text[line..next]))) return next;
    while (next < text.len) {
        const after = lineAfter(text, next);
        if (startsBlock(inContainer(text[next..after]))) return next;
        next = after;
    }
    return text.len;
}

/// A line without the indentation and block quote marks before its text.
fn inContainer(line: []const u8) []const u8 {
    return std.mem.trimEnd(u8, std.mem.trimStart(u8, line, " \t>"), "\r\n");
}

/// Whether the line `rest` ends the paragraph before it: a blank line, a
/// heading or the line under one, a thematic break, a fence or a list item.
fn startsBlock(rest: []const u8) bool {
    return blank(rest) or heading(rest) or underline(rest) or listItem(rest) or Fence.opens(rest) != null;
}

/// An ATX heading (CommonMark §4.2): one to six `#`, then a space or the end.
fn heading(rest: []const u8) bool {
    const level = std.mem.findNone(u8, rest, "#") orelse rest.len;
    return level >= 1 and level <= 6 and (level == rest.len or rest[level] == ' ' or rest[level] == '\t');
}

/// A setext heading's underline or a thematic break (§4.3, §4.1): one mark
/// repeated, with spaces or none between.
fn underline(rest: []const u8) bool {
    if (rest.len == 0 or std.mem.findScalar(u8, "=-*_", rest[0]) == null) return false;
    for (rest) |c| if (c != rest[0] and c != ' ' and c != '\t') return false;
    return true;
}

/// A list item's marker (§5.2), a bullet or up to nine digits and `.` or
/// `)`, then a space.
fn listItem(rest: []const u8) bool {
    var mark: usize = 0;
    while (mark < rest.len and mark < 9 and std.ascii.isDigit(rest[mark])) mark += 1;
    if (mark + 1 >= rest.len or (rest[mark + 1] != ' ' and rest[mark + 1] != '\t')) return false;
    return std.mem.findScalar(u8, if (mark == 0) "-*+" else ".)", rest[mark]) != null;
}

fn blank(s: []const u8) bool {
    for (s) |c| if (c != ' ' and c != '\t' and c != '\r') return false;
    return true;
}

const Definition = struct { label: []const u8, destination: []const u8, end: usize };

/// The definition starting at `s` (its `[`), or null when none does: a
/// label, `:`, a destination after spaces and at most one line ending, an
/// optional title, and nothing else on its last line.
fn definition(arena: std.mem.Allocator, text: []const u8, s: usize) std.mem.Allocator.Error!?Definition {
    const close = labelEnd(text, s) orelse return null;
    if (close + 1 >= text.len or text[close + 1] != ':') return null;
    const label = try normalize(arena, text[s + 1 .. close]) orelse return null;
    const at = skipToContent(text, close + 2) orelse return null;
    const dest = destination(text, at) orelse return null;
    var t = dest.end;
    while (t < text.len and (text[t] == ' ' or text[t] == '\t')) : (t += 1) {}
    if (t >= text.len or text[t] == '\n' or text[t] == '\r') {
        // The line ends: a title may stand on the next, or the definition ends here.
        const line_after = lineAfter(text, t);
        const end = title(text, line_after) orelse line_after;
        return .{ .label = label, .destination = dest.text, .end = end };
    }
    // More on the destination's line: whitespace, then a title closing it.
    if (t == dest.end) return null;
    const end = title(text, t) orelse return null;
    return .{ .label = label, .destination = dest.text, .end = end };
}

/// The `]` closing the label opened at `s`, within `max_label` bytes, with
/// no unescaped `[` and no blank line inside.
pub fn labelEnd(text: []const u8, s: usize) ?usize {
    var j = s + 1;
    while (j < text.len and j - (s + 1) <= max_label) : (j += 1) {
        switch (text[j]) {
            '\\' => j += 1,
            '[' => return null,
            ']' => return if (normalizedEmpty(text[s + 1 .. j])) null else j,
            '\n' => if (blankLineAt(text, j + 1)) return null,
            else => {},
        }
    }
    return null;
}

/// The `]` closing link text opened at `s`, brackets balanced, within
/// `max_label` bytes.
pub fn textEnd(text: []const u8, s: usize) ?usize {
    var depth: usize = 0;
    var j = s + 1;
    while (j < text.len and j - (s + 1) <= max_label) : (j += 1) {
        switch (text[j]) {
            '\\' => j += 1,
            '[' => depth += 1,
            ']' => {
                if (depth == 0) return j;
                depth -= 1;
            },
            '\n' => if (blankLineAt(text, j + 1)) return null,
            else => {},
        }
    }
    return null;
}

fn normalizedEmpty(label: []const u8) bool {
    for (label) |c| if (!std.ascii.isWhitespace(c)) return false;
    return true;
}

/// Whether the line starting at `j` holds only whitespace.
fn blankLineAt(text: []const u8, j: usize) bool {
    var k = j;
    while (k < text.len and text[k] != '\n') : (k += 1) if (text[k] != ' ' and text[k] != '\t' and text[k] != '\r') return false;
    return true;
}

/// Past spaces and tabs and at most one line ending, to the destination;
/// null when a blank line or the end comes first.
pub fn skipToContent(text: []const u8, from: usize) ?usize {
    var j = from;
    var endings: u8 = 0;
    while (j < text.len) : (j += 1) {
        switch (text[j]) {
            ' ', '\t', '\r' => {},
            '\n' => {
                endings += 1;
                if (endings > 1) return null;
            },
            else => return j,
        }
    }
    return null;
}

pub const Destination = struct { text: []const u8, end: usize };

/// `<...>` on one line, or a run with no space or control byte and its
/// parentheses balanced; empty only in angle brackets. An inline link's is
/// read by the same rule (§6.3).
pub fn destination(text: []const u8, at: usize) ?Destination {
    if (text[at] == '<') {
        var k = at + 1;
        while (k < text.len) : (k += 1) {
            switch (text[k]) {
                '\\' => k += 1,
                '\n', '<' => return null,
                '>' => return .{ .text = text[at + 1 .. k], .end = k + 1 },
                else => {},
            }
        }
        return null;
    }
    var k = at;
    var depth: usize = 0;
    while (k < text.len) : (k += 1) {
        const c = text[k];
        if (c <= ' ' or c == 0x7f) break;
        if (c == '\\') {
            k += 1;
            continue;
        }
        if (c == '(') {
            depth += 1;
            if (depth > 32) return null;
        }
        if (c == ')') {
            if (depth == 0) break;
            depth -= 1;
        }
    }
    if (k == at or depth != 0) return null;
    return .{ .text = text[at..@min(k, text.len)], .end = @min(k, text.len) };
}

/// Where the line holding `j` ends, past its line ending.
fn lineAfter(text: []const u8, j: usize) usize {
    const e = std.mem.findScalarPos(u8, text, j, '\n') orelse return text.len;
    return e + 1;
}

/// The end of a title starting at `from` (spaces before it allowed) and
/// what follows it on its line, past the line ending; null when there is
/// none, it holds a blank line, or more follows it on its last line.
fn title(text: []const u8, from: usize) ?usize {
    var j = from;
    while (j < text.len and (text[j] == ' ' or text[j] == '\t')) : (j += 1) {}
    if (j >= text.len) return null;
    const closer: u8 = switch (text[j]) {
        '"' => '"',
        '\'' => '\'',
        '(' => ')',
        else => return null,
    };
    var k = j + 1;
    while (k < text.len) : (k += 1) {
        const c = text[k];
        if (c == '\\') {
            k += 1;
            continue;
        }
        if (c == '\n' and blankLineAt(text, k + 1)) return null;
        if (closer == ')' and c == '(') return null;
        if (c == closer) break;
    } else return null;
    var e = k + 1;
    while (e < text.len and (text[e] == ' ' or text[e] == '\t' or text[e] == '\r')) : (e += 1) {}
    if (e < text.len and text[e] != '\n') return null;
    return if (e < text.len) e + 1 else e;
}

/// `label` as labels match: whitespace runs one space, trimmed, then fully
/// case folded; null when nothing is left.
pub fn normalize(arena: std.mem.Allocator, label: []const u8) std.mem.Allocator.Error!?[]const u8 {
    var collapsed: std.ArrayList(u8) = .empty;
    var space = false;
    for (label) |c| {
        if (c == ' ' or c == '\t' or c == '\n' or c == '\r') {
            space = collapsed.items.len > 0;
            continue;
        }
        if (space) try collapsed.append(arena, ' ');
        space = false;
        try collapsed.append(arena, c);
    }
    if (collapsed.items.len == 0) return null;
    var folded: std.Io.Writer.Allocating = .init(arena);
    xenoglyph.case.write(&folded.writer, .fold, collapsed.items, .{}) catch return error.OutOfMemory;
    return folded.written();
}
