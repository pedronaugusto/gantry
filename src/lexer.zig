//! Shared byte machinery, instantiated separately by each language module.
//! Tokens retain source offsets. Comments and character literals never emit words.
const std = @import("std");
const aegis = @import("aegis");
/// The rules a text is read with: each source language by its own name.
/// Manifests borrow the nearest rules (TOML reads as Python, go.mod as Go),
/// and Gradle build scripts are Groovy or Kotlin.
pub const Syntax = enum { c, javascript, python, go, rust, nim, java, groovy, kotlin };
const frontend = @import("frontend.zig");
pub const Token = frontend.Lexeme;
/// Called as each code token or string joins a stream, with the stream so far.
pub const Observer = frontend.Observer;
pub fn lex(comptime lang: Syntax, arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]Token {
    return lexSeen(lang, arena, text, null);
}
/// `lex`, telling `seen` of each code token and string as it is emitted. One
/// lexer serves both, so a scan without observers runs the same code.
pub fn lexSeen(comptime lang: Syntax, arena: std.mem.Allocator, text: []const u8, seen: ?*Observer) std.mem.Allocator.Error![]Token {
    return tokenize(lang, true, arena, text, seen);
}
/// `compact(lexSeen(…))`, without emitting the newlines it would drop.
pub fn lexCompact(comptime lang: Syntax, arena: std.mem.Allocator, text: []const u8, seen: ?*Observer) std.mem.Allocator.Error![]Token {
    return tokenize(lang, false, arena, text, seen);
}
fn tokenize(comptime lang: Syntax, comptime newlines: bool, gpa: std.mem.Allocator, text: []const u8, seen: ?*Observer) std.mem.Allocator.Error![]Token {
    var out: Stream = .{ .total = text.len };
    try out.reserve(gpa, tokenCapacity(text.len));
    var i: usize = 0;
    var regex_allowed = true;
    var control_pending = false;
    errdefer out.list.deinit(gpa);
    var controls: std.ArrayList(bool) = .empty;
    defer controls.deinit(gpa);
    var templates: std.ArrayList(usize) = .empty;
    defer templates.deinit(gpa);
    // A leading byte order mark is no part of the text; skipping it keeps
    // every offset a byte offset of the file.
    if (std.mem.startsWith(u8, text, bom)) i = bom.len;
    if (shebang(lang, text[i..])) i = lineEnd(text, i);
    while (i < text.len) {
        const start = i;
        const c = text[i];
        if ((lang == .python or lang == .c) and c == '\\') if (continued(text, i)) |next| {
            i = next;
            continue;
        };
        if (lang == .javascript and (c == '`' or (c == '}' and templates.items.len > 0 and templates.items[templates.items.len - 1] == 0))) {
            // Retain an opaque boundary so a string inside an interpolation
            // cannot become the literal operand of an enclosing import call.
            try out.push(gpa, .{ .kind = .template, .text = text[start .. start + 1], .offset = start, .end = start + 1 });
            if (seen) |observer| if (observer.punctuation) try observer.token(observer, out.list.items);
            if (c == '}') _ = templates.pop();
            i += 1;
            while (i < text.len) {
                if (text[i] == '\\') {
                    i = @min(i + 2, text.len);
                    continue;
                }
                if (text[i] == '`') {
                    i += 1;
                    regex_allowed = false;
                    break;
                }
                if (text[i] == '$' and i + 1 < text.len and text[i + 1] == '{') {
                    try templates.append(gpa, 0);
                    i += 2;
                    regex_allowed = true;
                    break;
                }
                i += 1;
            }
            continue;
        }
        if (try skipTrivia(lang, newlines, gpa, text, start, &out)) |end| {
            i = end;
            continue;
        }
        if (lang == .javascript and c == '/' and regex_allowed and !tagEnd(text, start, out.list.items)) {
            if (seen) |observer| if (observer.boundary) |boundary| boundary(observer);
            i = regexEnd(text, start);
            regex_allowed = false;
            continue;
        }
        const before_literal = out.list.items.len;
        if (try literal(lang, gpa, text, start, &out, seen)) |end| {
            if (seen) |observer| if (observer.boundary) |boundary| {
                if (out.list.items.len == before_literal or out.list.items[out.list.items.len - 1].kind == .template) boundary(observer);
            };
            i = end;
            regex_allowed = false;
            continue;
        }
        if (identIn(lang, c)) {
            i += 1;
            while (i < text.len and identIn(lang, text[i])) : (i += 1) {}
            var from = start;
            // Rust's `r#type` is the name `type`, whatever word it is.
            if (lang == .rust and std.mem.eql(u8, text[start..i], "r") and i + 1 < text.len and text[i] == '#' and identIn(lang, text[i + 1]) and !std.ascii.isDigit(text[i + 1])) {
                from = i + 1;
                i = from;
                while (i < text.len and identIn(lang, text[i])) : (i += 1) {}
            }
            const word = text[from..i];
            try out.push(gpa, .{ .kind = .word, .text = word, .offset = start, .end = i });
            if (seen) |observer| try observer.token(observer, out.list.items);
            if (lang == .javascript) {
                const class = js_words.get(word) orelse .other;
                control_pending = class == .control;
                regex_allowed = class == .operand;
            }
            continue;
        }
        i += 1;
        try out.push(gpa, .{ .kind = .punctuation, .text = text[start..i], .offset = start, .end = i });
        if (seen) |observer| if (observer.punctuation) try observer.token(observer, out.list.items);
        if (lang == .javascript) {
            regex_allowed = operandAfter(text, start);
            if (c == '(') {
                try controls.append(gpa, control_pending);
                control_pending = false;
            }
            if (c == ')') regex_allowed = controls.pop() orelse false;
            if (templates.items.len > 0) {
                if (c == '{') templates.items[templates.items.len - 1] += 1;
                if (c == '}') templates.items[templates.items.len - 1] -= 1;
            }
        }
    }
    return out.list.toOwnedSlice(gpa);
}
/// Where the regular expression that opens at `start` ends, its flags with it:
/// at its closing `/`, or at the end of the line it is not closed on.
fn regexEnd(text: []const u8, start: usize) usize {
    var i = start + 1;
    var bracket = false;
    while (i < text.len and text[i] != '\n') {
        if (text[i] == '\\') {
            i = @min(i + 2, text.len);
            continue;
        }
        if (text[i] == '[') bracket = true;
        if (text[i] == ']') bracket = false;
        i += 1;
        if (text[i - 1] == '/' and !bracket) break;
    }
    while (i < text.len and std.ascii.isAlphabetic(text[i])) : (i += 1) {}
    return i;
}
/// A token stream as it is lexed. It grows by the density of the text read
/// so far, so a long stream moves a few times rather than at every half
/// again, and a sparse text never holds room for tokens it lacks.
// A sparse large file reserves at most a few hundred tokens.
fn tokenCapacity(bytes: usize) usize {
    if (bytes >= 1024) return @min(bytes / 4 + 4, 512);
    return 0;
}

const Stream = struct {
    list: std.ArrayList(Token) = .empty,
    /// The length of the text.
    total: usize,
    fn reserve(s: *Stream, arena: std.mem.Allocator, capacity: usize) std.mem.Allocator.Error!void {
        if (capacity == 0) return;
        try s.list.ensureTotalCapacityPrecise(arena, capacity);
    }
    inline fn push(s: *Stream, arena: std.mem.Allocator, token: Token) !void {
        aegis.assert.invariant(token.offset < token.end, "token.offset < token.end");
        aegis.assert.invariant(token.end <= s.total, "token.end <= s.total");
        if (s.list.items.len > 0) aegis.assert.invariant(s.list.items[s.list.items.len - 1].end <= token.offset, "s.list.items[s.list.items.len - 1].end <= token.offset");
        if (s.list.items.len == s.list.capacity) try s.grow(arena, token.end);
        s.list.appendAssumeCapacity(token);
    }
    fn grow(s: *Stream, arena: std.mem.Allocator, read: usize) !void {
        @branchHint(.unlikely);
        const n = s.list.items.len;
        // A short stream has too little behind it to project from.
        if (n < 512) return s.list.ensureUnusedCapacity(arena, 1);
        const projected = @as(u128, n) * s.total / @max(read, 1);
        // Between half again and four times what is held.
        const least = n + n / 2 + 16;
        const most = 4 * n + 16;
        try s.list.ensureTotalCapacityPrecise(arena, @intCast(@min(@max(projected, least), most)));
    }
};
/// The UTF-8 byte order mark, which editors on Windows put first.
pub const bom = "\xEF\xBB\xBF";
fn ident(c: u8) bool {
    return words[c];
}
/// JavaScript words that decide whether a following `/` starts a regular
/// expression: an operand may follow these keywords, and the parenthesis
/// after a control keyword closes a condition.
const js_words = std.StaticStringMap(enum { control, operand, other }).initComptime(.{
    .{ "if", .control },     .{ "while", .control },      .{ "for", .control },    .{ "with", .control },
    .{ "switch", .control }, .{ "catch", .control },      .{ "return", .operand }, .{ "throw", .operand },
    .{ "case", .operand },   .{ "else", .operand },       .{ "do", .operand },     .{ "yield", .operand },
    .{ "await", .operand },  .{ "typeof", .operand },     .{ "void", .operand },   .{ "delete", .operand },
    .{ "in", .operand },     .{ "instanceof", .operand },
});
/// Whether a `/` after the JavaScript punctuation at `i` starts a regular
/// expression: an operand follows an opening bracket, a separator, an
/// operator or an arrow. The second of `++` or `--` can close an operand
/// (`n++ / 2`), and a `<` or `>` of its own can be a tag's.
fn operandAfter(text: []const u8, i: usize) bool {
    const before = if (i > 0) text[i - 1] else 0;
    return switch (text[i]) {
        '(', '[', '{', '}', ',', ';', ':', '?', '=', '!', '&', '|', '^', '~', '*', '%' => true,
        '+', '-' => before != text[i],
        '>' => before == '=',
        else => false,
    };
}
/// Whether the `/` at `i` closes a JSX tag, `<A x={1} />`: a `}` alone could
/// end a block, which a regular expression may follow.
fn tagEnd(text: []const u8, i: usize, before: []const Token) bool {
    return i + 1 < text.len and text[i + 1] == '>' and before.len > 0 and before[before.len - 1].is("}");
}
/// Name bytes, and whitespace other than the newline a stream can keep,
/// by table: the scan loop asks for every byte.
const words = blk: {
    var t: [256]bool = undefined;
    for (&t, 0..) |*v, c| v.* = std.ascii.isAlphanumeric(c) or c == '_' or c == '$' or c >= 128;
    break :blk t;
};
const space = blk: {
    var t: [256]bool = undefined;
    for (&t, 0..) |*v, c| v.* = c != '\n' and std.ascii.isWhitespace(c);
    break :blk t;
};
/// `$` is an operator in Nim, not part of a name.
fn identIn(comptime lang: Syntax, c: u8) bool {
    return ident(c) and !(lang == .nim and c == '$');
}
/// Past the line ending after the `\` at `i`, or null where none follows: the
/// next line continues this one, whichever way the file ends its lines.
pub fn continued(t: []const u8, i: usize) ?usize {
    if (std.mem.startsWith(u8, t[i + 1 ..], "\n")) return i + 2;
    return if (std.mem.startsWith(u8, t[i + 1 ..], "\r\n")) i + 3 else null;
}
/// Whether `text` starts with a line for the system's program loader. Rust's
/// `#![…]` is an attribute.
fn shebang(comptime lang: Syntax, text: []const u8) bool {
    if (!std.mem.startsWith(u8, text, "#!")) return false;
    return switch (lang) {
        .groovy, .kotlin, .javascript => true,
        .rust => !std.mem.startsWith(u8, std.mem.trimStart(u8, text[2..], " \t\r\n"), "["),
        .c, .python, .go, .nim, .java => false,
    };
}
fn lineEnd(t: []const u8, i: usize) usize {
    return std.mem.findScalarPos(u8, t, i, '\n') orelse t.len;
}
/// Nim block comments `#[ ]#` and doc block comments `##[ ]##` nest, each closing with its own
/// mark: a doc comment's `]##`, so its second `#` is no line comment after it.
fn nimComment(t: []const u8, start: usize) usize {
    const doc = t[start + 1] == '#';
    const open: []const u8 = if (doc) "##[" else "#[";
    const close: []const u8 = if (doc) "]##" else "]#";
    var i = start + open.len;
    var depth: usize = 1;
    while (i < t.len) {
        if (std.mem.startsWith(u8, t[i..], open)) {
            depth += 1;
            i += open.len;
        } else if (std.mem.startsWith(u8, t[i..], close)) {
            depth -= 1;
            i += close.len;
            if (depth == 0) return i;
        } else i += 1;
    }
    return t.len;
}
/// The end of a Java text block or a Groovy or Kotlin triple-quoted string.
fn blockEnd(t: []const u8, from: usize, quote: []const u8, escapes: bool) usize {
    var i = from;
    while (i < t.len) {
        if (escapes and t[i] == '\\') {
            i += 2;
            continue;
        }
        if (std.mem.startsWith(u8, t[i..], quote)) return i + quote.len;
        i += 1;
    }
    return t.len;
}
const Scanned = struct { end: usize, closed: bool, code: bool };
/// A Groovy or Kotlin double-quoted string, whose `${…}` code can hold
/// braces and further strings. Nesting is kept on an explicit stack, so
/// source depth never consumes the call stack.
fn interpolation(gpa: std.mem.Allocator, t: []const u8, from: usize) !Scanned {
    const Frame = union(enum) { string, code: usize };
    var frames: std.ArrayList(Frame) = .empty;
    defer frames.deinit(gpa);
    try frames.append(gpa, .string);
    var code = false;
    var i = from;
    while (i < t.len) {
        const c = t[i];
        switch (frames.items[frames.items.len - 1]) {
            .string => {
                if (c == '\\') {
                    i += 2;
                    continue;
                }
                if (c == '\n' and frames.items.len == 1) break;
                if (c == '"') {
                    _ = frames.pop();
                    i += 1;
                    if (frames.items.len == 0) return .{ .end = i, .closed = true, .code = code };
                    continue;
                }
                if (c == '$' and i + 1 < t.len and t[i + 1] == '{') {
                    code = true;
                    try frames.append(gpa, .{ .code = 1 });
                    i += 2;
                    continue;
                }
                if (c == '$' and i + 1 < t.len and (std.ascii.isAlphabetic(t[i + 1]) or t[i + 1] == '_')) code = true;
                i += 1;
            },
            .code => |*depth| {
                if (c == '{') depth.* += 1;
                if (c == '}') {
                    depth.* -= 1;
                    if (depth.* == 0) _ = frames.pop();
                } else if (c == '"') {
                    try frames.append(gpa, .string);
                } else if (c == '\'') {
                    // A Kotlin character or a Groovy single-quoted string.
                    i += 1;
                    while (i < t.len and t[i] != '\'' and t[i] != '\n') : (i += if (t[i] == '\\') 2 else 1) {}
                }
                i += 1;
            },
        }
    }
    return .{ .end = @min(i, t.len), .closed = false, .code = code };
}
fn tripleEnd(t: []const u8, from: usize, quote: []const u8) usize {
    const close = std.mem.findPos(u8, t, from, quote) orelse return t.len;
    var end = close + quote.len;
    // Nim keeps extra quotes before the closing three inside the string.
    while (end < t.len and t[end] == quote[0]) : (end += 1) {}
    return end;
}
fn nimRawEnd(t: []const u8, from: usize) usize {
    var i = from;
    while (i < t.len and t[i] != '\n') : (i += 1) {
        if (t[i] != '"') continue;
        if (i + 1 < t.len and t[i + 1] == '"') {
            i += 1;
            continue;
        }
        return i + 1;
    }
    return i;
}
fn nimCharEnd(t: []const u8, i: usize) ?usize {
    if (i > 0 and std.ascii.isAlphanumeric(t[i - 1])) return null;
    if (i + 1 < t.len and t[i + 1] == '\\') {
        var end = i + 3;
        while (end < t.len and end < i + 12 and t[end] != '\'' and t[end] != '\n') : (end += 1) {}
        return if (end < t.len and t[end] == '\'') end + 1 else null;
    }
    if (i + 2 < t.len and t[i + 1] != '\n' and t[i + 2] == '\'') return i + 3;
    return null;
}
/// Drop newlines for languages where a declaration freely spans lines.
/// Works in place: the stream shrinks rather than being copied.
pub fn compact(tokens: []Token) []Token {
    var n: usize = 0;
    for (tokens) |t| if (t.kind != .newline) {
        tokens[n] = t;
        n += 1;
    };
    return tokens[0..n];
}
/// Whether the token at `i` is the dot of a member access: a `.` of its own,
/// not the end of a `..` or `...` (a range, a spread, Python's ellipsis),
/// which leaves what follows it an expression.
pub fn memberDot(tokens: []const Token, i: usize) bool {
    if (!tokens[i].is(".")) return false;
    return i == 0 or !tokens[i - 1].is(".") or tokens[i - 1].end != tokens[i].offset;
}
/// What decoding a literal fails with: an escape its language does not define, or memory.
pub const DecodeError = error{ InvalidEscape, OutOfMemory };
/// Decode the ordinary escapes shared by JS, Go and manifest literals.
/// Unsupported escapes are an error rather than an invented path.
pub fn decode(arena: std.mem.Allocator, text: []const u8) DecodeError![]const u8 {
    return decodeImpl(arena, text, false);
}
pub fn decodeJs(arena: std.mem.Allocator, text: []const u8) DecodeError![]const u8 {
    return decodeImpl(arena, text, true);
}
fn decodeImpl(arena: std.mem.Allocator, text: []const u8, javascript: bool) DecodeError![]const u8 {
    if (std.mem.findScalar(u8, text, '\\') == null) return text;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] != '\\') {
            try out.append(arena, text[i]);
            continue;
        }
        if (continued(text, i)) |next| {
            i = next - 1;
            continue;
        }
        i += 1;
        if (i == text.len) return error.InvalidEscape;
        switch (text[i]) {
            '\\', '\'', '"', '/' => try out.append(arena, text[i]),
            'n' => try out.append(arena, '\n'),
            'r' => try out.append(arena, '\r'),
            't' => try out.append(arena, '\t'),
            'b' => try out.append(arena, 8),
            'f' => try out.append(arena, 12),
            'v' => try out.append(arena, 11),
            '0' => try out.append(arena, 0),
            'x', 'u', 'U' => {
                const escape = text[i];
                const brace = javascript and escape == 'u' and i + 1 < text.len and text[i + 1] == '{';
                const begin = i + (if (brace) @as(usize, 2) else 1);
                const finish = if (brace) std.mem.findScalarPos(u8, text, begin, '}') orelse return error.InvalidEscape else begin + (if (escape == 'x') @as(usize, 2) else if (escape == 'u') @as(usize, 4) else 8);
                if (finish > text.len or finish == begin) return error.InvalidEscape;
                var code = std.fmt.parseInt(u21, text[begin..finish], 16) catch return error.InvalidEscape;
                i = if (brace) finish else finish - 1;
                if (javascript and !brace and escape == 'u' and code >= 0xd800 and code <= 0xdbff) {
                    if (i + 7 > text.len or !std.mem.eql(u8, text[i + 1 .. i + 3], "\\u")) return error.InvalidEscape;
                    const low = std.fmt.parseInt(u21, text[i + 3 .. i + 7], 16) catch return error.InvalidEscape;
                    if (low < 0xdc00 or low > 0xdfff) return error.InvalidEscape;
                    code = 0x10000 + (code - 0xd800) * 0x400 + (low - 0xdc00);
                    i += 6;
                }
                if (escape == 'x' and !javascript) try out.append(arena, @intCast(code)) else {
                    var buf: [4]u8 = @splat(0);
                    const len = std.unicode.utf8Encode(code, &buf) catch return error.InvalidEscape;
                    try out.appendSlice(arena, buf[0..len]);
                }
            },
            else => if (javascript) try out.append(arena, text[i]) else return error.InvalidEscape,
        }
    }
    return out.toOwnedSlice(arena);
}

/// Whitespace, comments, and opaque raw literals never produce operands.
fn skipTrivia(comptime lang: Syntax, comptime newlines: bool, arena: std.mem.Allocator, text: []const u8, start: usize, out: anytype) !?usize {
    aegis.assert.invariant(start < text.len, "start < text.len");
    var i = start;
    const c = text[i];
    if (c == '\n') {
        i += 1;
        if (newlines) try out.push(arena, .{ .kind = .newline, .text = text[start..i], .offset = start, .end = i });
        return i;
    }
    if (space[c]) {
        i += 1;
        while (i < text.len and space[text[i]]) : (i += 1) {}
        return i;
    }
    if (lang == .nim and c == '#' and (std.mem.startsWith(u8, text[i..], "#[") or std.mem.startsWith(u8, text[i..], "##["))) {
        i = nimComment(text, i);
        return i;
    }
    if ((lang == .python or lang == .nim) and c == '#') {
        i = lineEnd(text, i);
        return i;
    }
    const slashes = lang != .python and lang != .nim;
    if (slashes and i + 1 < text.len and c == '/' and text[i + 1] == '/') {
        i = lineEnd(text, i);
        return i;
    }
    if (slashes and i + 1 < text.len and c == '/' and text[i + 1] == '*') {
        i += 2;
        var depth: usize = 1;
        while (i < text.len and depth > 0) {
            if (i + 1 < text.len and text[i] == '*' and text[i + 1] == '/') {
                depth -= 1;
                i += 2;
            } else if ((lang == .rust or lang == .kotlin) and i + 1 < text.len and text[i] == '/' and text[i + 1] == '*') {
                depth += 1;
                i += 2;
            } else {
                if (newlines and lang == .c and text[i] == '\n') try out.push(arena, .{ .kind = .newline, .text = text[i .. i + 1], .offset = i, .end = i + 1 });
                i += 1;
            }
        }
        return i;
    }
    // Rust raw strings and C++ raw string literals.
    if (lang == .rust and (c == 'r' or (c == 'b' and i + 1 < text.len and text[i + 1] == 'r'))) {
        const prefix: usize = if (c == 'b') 2 else 1;
        var q = i + prefix;
        while (q < text.len and text[q] == '#') : (q += 1) {}
        if (q < text.len and text[q] == '"') {
            const hashes = q - i - prefix;
            i = q + 1;
            while (i < text.len) : (i += 1) {
                if (text[i] != '"' or i + 1 + hashes > text.len) continue;
                var h: usize = 0;
                while (h < hashes and text[i + 1 + h] == '#') : (h += 1) {}
                if (h == hashes) {
                    i += 1 + hashes;
                    break;
                }
            }
            return i;
        }
    }
    if (lang == .c) {
        const prefix: ?usize = if (std.mem.startsWith(u8, text[i..], "R\"")) 2 else if (std.mem.startsWith(u8, text[i..], "u8R\"")) 4 else if (std.mem.startsWith(u8, text[i..], "uR\"") or std.mem.startsWith(u8, text[i..], "UR\"") or std.mem.startsWith(u8, text[i..], "LR\"")) 3 else null;
        if (prefix) |width| {
            // A delimiter is at most 16 bytes: look no further for its `(`.
            const window = text[0..@min(text.len, i + width + 17)];
            const open = std.mem.findScalarPos(u8, window, i + width, '(') orelse text.len;
            if (open < text.len) {
                const delimiter = text[i + width .. open];
                i = open + 1;
                while (i < text.len) : (i += 1) {
                    if (text[i] == ')' and std.mem.startsWith(u8, text[i + 1 ..], delimiter) and i + 1 + delimiter.len < text.len and text[i + 1 + delimiter.len] == '"') {
                        i += delimiter.len + 2;
                        break;
                    }
                }
                return i;
            }
        }
    }
    return null;
}

/// Quoted operands and interpolation boundaries, with source offsets intact.
fn literal(comptime lang: Syntax, arena: std.mem.Allocator, text: []const u8, start: usize, out: anytype, seen: ?*Observer) !?usize {
    var i = start;
    const c = text[i];
    if (lang == .nim and c == '"' and (std.mem.startsWith(u8, text[i..], "\"\"\"") or (i > 0 and ident(text[i - 1])))) {
        // Triple-quoted and prefixed strings are raw: `\` is a byte and a
        // prefixed one doubles its quote. A prefix like `fmt` makes a call.
        const triple = std.mem.startsWith(u8, text[i..], "\"\"\"");
        i = if (triple) tripleEnd(text, i + 3, "\"\"\"") else nimRawEnd(text, i + 1);
        if (!triple) try out.push(arena, .{ .kind = .template, .text = text[start..i], .offset = start, .end = i });
        return i;
    }
    if ((lang == .java or lang == .groovy or lang == .kotlin) and (std.mem.startsWith(u8, text[i..], "\"\"\"") or (lang == .groovy and std.mem.startsWith(u8, text[i..], "'''")))) {
        // Text blocks and triple-quoted strings are never plain operands.
        i = blockEnd(text, i + 3, text[i .. i + 3], lang != .kotlin);
        return i;
    }
    if ((lang == .groovy or lang == .kotlin) and c == '"') {
        const scanned = try interpolation(arena, text, i + 1);
        i = scanned.end;
        if (scanned.closed) try out.push(arena, .{ .kind = if (scanned.code) .template else .string, .text = text[start + 1 .. i - 1], .offset = start, .end = i });
        return i;
    }
    if (lang == .kotlin and c == '`') {
        // A backquoted Kotlin name is a word.
        const close = std.mem.findAnyPos(u8, text, i + 1, "`\n") orelse text.len;
        if (close < text.len and text[close] == '`') {
            try out.push(arena, .{ .kind = .word, .text = text[i + 1 .. close], .offset = start, .end = close + 1 });
            i = close + 1;
            return i;
        }
    }
    if (lang == .nim and c == '\'') {
        // A quote after a number starts a type suffix (`1'i8`), not a character.
        if (nimCharEnd(text, i)) |end| {
            i = end;
            return i;
        }
    }
    if (c == '"' or (c == '\'' and lang != .nim) or ((lang == .go or lang == .javascript) and c == '`')) {
        // A Rust lifetime is an identifier, not a character literal.
        if (lang == .rust and c == '\'' and i + 1 < text.len and ident(text[i + 1])) {
            var end = i + 2;
            while (end < text.len and ident(text[end])) : (end += 1) {}
            if (end == text.len or text[end] != '\'') {
                i += 1;
                return i;
            }
        }
        const triple = lang == .python and i + 2 < text.len and text[i + 1] == c and text[i + 2] == c;
        // Only these literals run across lines. Any other quote left open
        // at a newline (an apostrophe in JSX text or `#if 0` prose) ends
        // there, so the rest of the file is still read as code.
        const multiline = triple or c == '`' or (lang == .rust and c == '"');
        const width: usize = if (triple) 3 else 1;
        i += width;
        const content = i;
        while (i < text.len) {
            if (!(lang == .go and c == '`') and text[i] == '\\') {
                i = continued(text, i) orelse @min(i + 2, text.len);
                continue;
            }
            if (!multiline and text[i] == '\n') break;
            if (text[i] == c and (!triple or (i + 2 < text.len and text[i + 1] == c and text[i + 2] == c))) break;
            i += 1;
        }
        const end = i;
        const closed = i < text.len and text[i] == c;
        if (closed) i = @min(i + width, text.len);
        const character = c == '\'' and (lang == .c or lang == .rust or lang == .java or lang == .kotlin);
        if (closed and !triple and !character and !(lang == .javascript and c == '`')) {
            try out.push(arena, .{ .kind = .string, .text = text[content..end], .offset = start, .end = i });
            if (seen) |observer| try observer.token(observer, out.list.items);
        }
        return i;
    }
    return null;
}

comptime {
    aegis.assert.invariant(space.len == 1 << @bitSizeOf(u8), "the whitespace table covers every byte");
}
