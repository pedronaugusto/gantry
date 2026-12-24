//! Markdown and asset recovery have separate lexical rules from source code.
const types_module = @import("types.zig");
const resolve_module = @import("resolve.zig");
const std = @import("std");
const p = @import("path.zig");
const aegis = @import("aegis");
const references = @import("references.zig");
const room_module = @import("lang/room.zig");
const Room = room_module.Room;
const Spec = types_module.Spec;
const Context = resolve_module.Context;
pub const Names = std.StringHashMapUnmanaged(?[]const u8);
pub fn names(arena: std.mem.Allocator, paths: []const []const u8) std.mem.Allocator.Error!Names {
    var map: Names = .empty;
    for (paths) |path| {
        const base = p.base(path);
        const key = if (std.mem.endsWith(u8, base, ".md")) base[0 .. base.len - 3] else base;
        const e = try map.getOrPut(arena, key);
        e.value_ptr.* = if (e.found_existing) null else path;
    }
    return map;
}
/// Inline links, wiki links and CommonMark's reference links
/// (`references.zig`): a definition read first, a full, collapsed or
/// shortcut reference taken where its label is defined, at the reference.
/// Every search for a closer is bounded or remembered, so the time is linear
/// in the text however many openers lack a closer. A text whose references
/// repeat far more destination than it holds is `SourceTooLarge`.
pub fn links(arena: std.mem.Allocator, text: []const u8) room_module.Error![]const Spec {
    var out: std.ArrayList(Spec) = .empty;
    var room: Room = .of(text);
    var spans = try CodeSpans.init(arena, text);
    const definitions = try references.read(arena, text);
    var definition: usize = 0;
    var i: usize = 0;
    var fence: references.Fence = .{};
    // A wiki link stays on its line; before this offset, no `]]` closes one.
    var wiki_unclosed: usize = 0;
    while (i < text.len) {
        if (i == 0 or text[i - 1] == '\n') {
            const line_end = std.mem.findScalarPos(u8, text, i, '\n') orelse text.len;
            const next = @min(line_end + 1, text.len);
            const line = text[i..line_end];
            const rest = std.mem.trimStart(u8, line, " ");
            const indented = line.len - rest.len >= 4;
            if (fence.char != 0) {
                if (!indented and fence.closedBy(rest)) fence = .{};
                i = next;
                continue;
            }
            if (!indented) if (references.Fence.opens(rest)) |opened| {
                fence = opened;
                i = next;
                continue;
            };
        }
        // A definition is no link: its destination counts where a reference names it.
        while (definition < definitions.spans.items.len and definitions.spans.items[definition].end <= i) definition += 1;
        if (definition < definitions.spans.items.len and definitions.spans.items[definition].start <= i) {
            i = definitions.spans.items[definition].end;
            continue;
        }
        if (std.mem.startsWith(u8, text[i..], "<!--")) {
            i = if (std.mem.findPos(u8, text, i + 4, "-->")) |end| end + 3 else text.len;
            continue;
        }
        if (text[i] == '\\') {
            i = @min(i + 2, text.len);
            continue;
        }
        if (text[i] == '`') {
            var end = i;
            while (end < text.len and text[end] == '`') : (end += 1) {}
            i = spans.close(text, i, end - i) orelse end;
            continue;
        }
        if (std.mem.startsWith(u8, text[i..], "[[")) {
            const line = if (i < wiki_unclosed) wiki_unclosed else std.mem.findScalarPos(u8, text, i, '\n') orelse text.len;
            const end = (if (i < wiki_unclosed) null else std.mem.findPos(u8, text[0..line], i + 2, "]]")) orelse {
                wiki_unclosed = line;
                i += 2;
                continue;
            };
            const raw = text[i + 2 .. end];
            const name = std.mem.trim(u8, raw[0 .. std.mem.findAny(u8, raw, "|#") orelse raw.len], " \t");
            if (name.len > 0) try out.append(arena, .{ .name = name, .offset = i, .member = "wiki" });
            i = end + 2;
            continue;
        }
        if (text[i] == '[') if (try reference(arena, text, i, &definitions)) |found| {
            try appendDestination(&out, &room, arena, found.destination, i);
            i = found.end;
            continue;
        };
        if (std.mem.startsWith(u8, text[i..], "](")) {
            var start = i + 2;
            while (start < text.len and std.ascii.isWhitespace(text[start])) : (start += 1) {}
            const angle = start < text.len and text[start] == '<';
            if (angle) start += 1;
            var end = start;
            var depth: usize = 0;
            while (end < text.len) : (end += 1) {
                const c = text[end];
                if (c == '\\') {
                    end = @min(end + 1, text.len - 1);
                    continue;
                }
                if (angle) {
                    if (c == '>') break;
                } else {
                    if (c == '(') depth += 1;
                    if (c == ')') {
                        if (depth == 0) break;
                        depth -= 1;
                    }
                    if (std.ascii.isWhitespace(c) and depth == 0) break;
                }
            }
            try appendDestination(&out, &room, arena, text[start..end], i);
            i = end;
            continue;
        }
        i += 1;
    }
    return out.toOwnedSlice(arena);
}

/// A link's destination as a file in the project: its fragment dropped, and
/// nothing when it is empty, a URL with a scheme, or absolute.
fn appendDestination(out: *std.ArrayList(Spec), room: *Room, arena: std.mem.Allocator, raw: []const u8, offset: usize) room_module.Error!void {
    const name = raw[0 .. std.mem.findScalar(u8, raw, '#') orelse raw.len];
    if (name.len == 0 or name[0] == '/' or std.mem.findScalar(u8, name, ':') != null) return;
    try room.take(name.len);
    try out.append(arena, .{ .name = try unescape(arena, name), .offset = offset });
}

const Reference = struct { destination: []const u8, end: usize };

/// The reference whose `[` is at `i`, when its label is defined: full
/// (`[text][label]`), collapsed (`[label][]`) or shortcut (`[label]`). Null
/// otherwise, and for an inline link, which the `](` branch reads.
fn reference(arena: std.mem.Allocator, text: []const u8, i: usize, definitions: *const references.Definitions) std.mem.Allocator.Error!?Reference {
    if (definitions.targets.count() == 0) return null;
    const close = references.textEnd(text, i) orelse return null;
    const after = close + 1;
    if (after < text.len and text[after] == '(') return null;
    if (after < text.len and text[after] == '[') {
        if (after + 1 < text.len and text[after + 1] == ']') {
            const found = try definitions.get(arena, text[i + 1 .. close]) orelse return null;
            return .{ .destination = found, .end = after + 2 };
        }
        const label_close = references.labelEnd(text, after) orelse return null;
        const found = try definitions.get(arena, text[after + 1 .. label_close]) orelse return null;
        return .{ .destination = found, .end = label_close + 1 };
    }
    const found = try definitions.get(arena, text[i + 1 .. close]) orelse return null;
    return .{ .destination = found, .end = after };
}
/// Backtick runs by length, so a code span finds the next run of its own
/// length in its own block (CommonMark's closer) without searching the text
/// again.
const CodeSpans = struct {
    /// Run starts by run length, ascending, with the next unread one.
    runs: std.AutoHashMapUnmanaged(usize, struct { starts: std.ArrayList(usize) = .empty, next: usize = 0 }) = .empty,
    /// Where the block of the last opener ends.
    block_end: usize = 0,

    fn init(arena: std.mem.Allocator, text: []const u8) !CodeSpans {
        var spans: CodeSpans = .{};
        var i: usize = 0;
        while (std.mem.findScalarPos(u8, text, i, '`')) |start| {
            var end = start;
            while (end < text.len and text[end] == '`') : (end += 1) {}
            const entry = try spans.runs.getOrPut(arena, end - start);
            if (!entry.found_existing) entry.value_ptr.* = .{};
            try entry.value_ptr.starts.append(arena, start);
            i = end;
        }
        return spans;
    }
    /// The end of the run that closes the span opened at `start`, if any.
    /// Openers come in text order, so each length's cursor and the block's
    /// end only move on.
    fn close(spans: *CodeSpans, text: []const u8, start: usize, len: usize) ?usize {
        const entry = spans.runs.getPtr(len) orelse return null;
        while (entry.next < entry.starts.items.len and entry.starts.items[entry.next] <= start) entry.next += 1;
        if (entry.next == entry.starts.items.len) return null;
        const closer = entry.starts.items[entry.next];
        if (!nestedFence(text, start, len)) {
            if (start >= spans.block_end) spans.block_end = references.blockEnd(text, start);
            if (closer >= spans.block_end) return null;
        }
        return closer + len;
    }
};
/// Whether the run at `start` opens a fence inside a list item or a block
/// quote: only their marks stand before it on its line, and no backtick after
/// it. Its code holds blank lines, and the next run as long closes it.
fn nestedFence(text: []const u8, start: usize, len: usize) bool {
    if (len < 3) return false;
    var i = start;
    while (i > 0 and std.mem.findScalar(u8, " \t>-*+.)0123456789", text[i - 1]) != null) i -= 1;
    if (i > 0 and text[i - 1] != '\n') return false;
    const line_end = std.mem.findScalarPos(u8, text, start, '\n') orelse text.len;
    return references.Fence.opens(text[start..line_end]) != null;
}
/// A destination's backslash escapes, then its `%XX` bytes, as GitHub and
/// editors write a space (`my%20file.md`). Any other `%` stays as written.
fn unescape(arena: std.mem.Allocator, name: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < name.len) : (i += 1) {
        if (name[i] == '\\' and i + 1 < name.len) {
            i += 1;
        } else if (name[i] == '%' and i + 2 < name.len and std.ascii.isHex(name[i + 1]) and std.ascii.isHex(name[i + 2])) {
            try out.append(arena, (hexDigit(name[i + 1]) << 4) | hexDigit(name[i + 2]));
            i += 2;
            continue;
        }
        try out.append(arena, name[i]);
    }
    return out.toOwnedSlice(arena);
}
fn hexDigit(c: u8) u8 {
    aegis.assert.invariant(std.ascii.isHex(c), "std.ascii.isHex(c)");
    return if (c <= '9') c - '0' else (c | 0x20) - 'a' + 10;
}
pub fn linkTarget(ctx: Context, index: *const Names, from: []const u8, spec: Spec) std.mem.Allocator.Error!?[]const u8 {
    if (try ctx.candidate(p.dir(from), spec.name, &.{ "", ".md" })) |path| return path;
    if (spec.member != null) {
        if (try ctx.candidate("", spec.name, &.{ "", ".md" })) |path| return path;
        if (index.get(spec.name)) |entry| return entry;
    }
    return null;
}
pub fn assets(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const Spec {
    var out: std.ArrayList(Spec) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (!pathByte(text[i])) {
            i += 1;
            continue;
        }
        const start = i;
        while (i < text.len and pathByte(text[i])) : (i += 1) {}
        const name = text[start..i];
        if (name.len >= 3) try out.append(arena, .{ .name = name, .offset = start });
    }
    return out.toOwnedSlice(arena);
}
fn pathByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c >= 128 or std.mem.findScalar(u8, "./_-@", c) != null;
}
pub fn assetText(path: []const u8) bool {
    const ext = std.Io.Dir.path.extension(path);
    for ([_][]const u8{ ".md", ".txt", ".json", ".yaml", ".yml", ".toml", ".zon", ".html", ".css", ".xml", ".svg", ".csv" }) |e| if (std.mem.eql(u8, e, ext)) return true;
    return false;
}
