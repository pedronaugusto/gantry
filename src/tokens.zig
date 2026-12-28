//! Token rule occurrences, taken from the token streams recovery lexes anyway.
const data_module = @import("rules/data.zig");
const patterns_module = @import("rules/patterns.zig");
const std = @import("std");
const sweep = @import("sweep");
const t = @import("types.zig");
const l = @import("lexer.zig");
const frontend_module = @import("frontend.zig");
const Room = @import("lang/room.zig").Room;
const lines_module = @import("lines.zig");
const TokenRule = data_module.TokenRule;

/// Collects the identifiers and string values the rules name, at most once
/// per file. With no rules every call returns at once.
pub const Recorder = struct {
    rules: []const TokenRule = &.{},
    /// Every rule's tokens compiled, with the kind each names.
    patterns: []const Named = &.{},
    /// Graph storage for matched text.
    strings: std.mem.Allocator = undefined,
    found: std.ArrayList(t.Token) = .empty,
    /// Files already recorded, by graph path position.
    done: []bool = &.{},
    filters: [2]Filter = .{ .{}, .{} },
    /// The file being lexed, which `observer` points the lexer at.
    current: File = undefined,

    sequences: []const []const *const sweep.Pattern = &.{},
    endings: Filter = .{},
    width: usize = 0,

    const Named = struct { kind: t.Token.Kind, pattern: *const sweep.Pattern };

    pub fn init(w: std.mem.Allocator, strings: std.mem.Allocator, rules: []const TokenRule, globs: *patterns_module.Globs, files: usize) sweep.CompileError!Recorder {
        if (rules.len == 0) return .{};
        const done = try w.alloc(bool, files);
        @memset(done, false);
        var patterns: std.ArrayList(Named) = .empty;
        for (rules) |rule| for (rule.tokens) |token| try patterns.append(w, .{ .kind = rule.kind, .pattern = try globs.get(.token, token) });
        var r: Recorder = .{ .rules = rules, .patterns = try patterns.toOwnedSlice(w), .strings = strings, .done = done };
        for (rules) |rule| {
            if (rule.kind == .sequence) return error.InvalidPattern;
            for (rule.tokens) |token| r.filters[@backingInt(rule.kind)].add(token);
        }
        var sequences: std.ArrayList([]const *const sweep.Pattern) = .empty;
        for (rules) |rule| for (rule.sequences) |sequence| {
            try sequences.append(w, try globs.sequence(sequence));
            r.endings.add(sequence[sequence.len - 1]);
            r.width = @max(r.width, sequence.len);
        };
        r.sequences = try sequences.toOwnedSlice(w);
        return r;
    }
    pub fn active(r: *const Recorder) bool {
        return r.rules.len > 0;
    }
    /// Whether `index` still needs its token stream.
    pub fn wants(r: *const Recorder, index: usize) bool {
        return r.rules.len > 0 and !r.done[index];
    }
    /// `module.lex` of a file's source, recording rule tokens as the lexer
    /// emits them when this file still wants them. `scratch` holds decoded
    /// strings until the file's scratch is released; matches are copied
    /// into graph storage. Where `frontends` has the language, its units are
    /// the ones recorded (`recover`), and these are for the caller alone.
    pub fn lex(r: *Recorder, comptime module: type, frontends: []const frontend_module.Frontend, scratch: std.mem.Allocator, index: usize, path: []const u8, language: t.Language, source: []const u8) std.mem.Allocator.Error![]const l.Token {
        const listed = frontend_module.find(frontends, language) != null;
        return module.lex(scratch, source, if (listed) null else r.observer(scratch, index, path, language, source));
    }
    /// A file's recovery by the frontend listed for its language, recording
    /// rule tokens as it reads them, or by `module` from the `tokens` that
    /// `lex` gave, each reference at its line.
    pub fn recover(r: *Recorder, comptime module: type, frontends: []const frontend_module.Frontend, scratch: std.mem.Allocator, index: usize, path: []const u8, language: t.Language, source: []const u8, tokens: []const l.Token) frontend_module.RecoverError!t.Recovery {
        const frontend = frontend_module.find(frontends, language) orelse return located(scratch, source, try module.recoverTokens(scratch, source, tokens));
        return located(scratch, source, try held(source, try frontend.recover(scratch, source, r.observer(scratch, index, path, language, source))));
    }
    /// The observer that records file `index` while it is lexed, or null
    /// when it is recorded already or there are no rules. Valid until the
    /// next call.
    pub fn observer(r: *Recorder, scratch: std.mem.Allocator, index: usize, path: []const u8, language: t.Language, source: []const u8) ?*l.Observer {
        if (!r.wants(index)) return null;
        r.done[index] = true;
        const sequences = r.sequences.len > 0;
        r.current = .{
            .recorder = r,
            .scratch = scratch,
            .path = path,
            .language = language,
            .source = source,
            .observer = .{ .token = if (sequences) File.sequenceToken else File.token, .punctuation = sequences, .boundary = if (sequences) File.boundary else null },
        };
        return &r.current.observer;
    }
    /// Occurrences by path and offset, in graph storage.
    pub fn finish(r: *Recorder) std.mem.Allocator.Error![]const t.Token {
        if (!r.active()) return &.{};
        std.mem.sort(t.Token, r.found.items, {}, struct {
            fn less(_: void, x: t.Token, y: t.Token) bool {
                const order = std.mem.order(u8, x.path, y.path);
                return order == .lt or (order == .eq and x.offset < y.offset);
            }
        }.less);
        return r.found.toOwnedSlice(r.strings);
    }
};

/// `recovery`, unless its references name far more than `source` holds: each
/// member reference repeats its module's name, which the graph copies.
pub fn held(source: []const u8, recovery: t.Recovery) error{SourceTooLarge}!t.Recovery {
    var room: Room = .of(source);
    for (recovery.specs) |spec| try room.take(spec.name.len + (if (spec.member) |member| member.len else 0));
    return recovery;
}

/// `recovery` with each reference's line and column in `source`.
pub fn located(arena: std.mem.Allocator, source: []const u8, recovery: t.Recovery) std.mem.Allocator.Error!t.Recovery {
    var placed = recovery;
    placed.specs = try lines_module.locate(arena, source, recovery.specs);
    return placed;
}

/// One file's observer: each word or string is checked as it is lexed,
/// with the stream so far for the token before it.
const File = struct {
    /// What the lexer calls; the file is the struct holding it.
    observer: l.Observer,
    recorder: *Recorder,
    scratch: std.mem.Allocator,
    path: []const u8,
    language: t.Language,
    source: []const u8,
    line: usize = 1,
    line_start: usize = 0,
    counted: usize = 0,
    window: []l.Token = &.{},
    used: usize = 0,
    next: usize = 0,

    fn token(observer: *l.Observer, tokens: []const l.Token) error{OutOfMemory}!void {
        const f: *File = @fieldParentPtr("observer", observer);
        const r = f.recorder;
        const i = tokens.len - 1;
        const current = tokens[i];
        var kind: t.Token.Kind = undefined;
        var text: []const u8 = undefined;
        if (current.kind == .word) {
            if (!r.filters[@backingInt(t.Token.Kind.identifier)].admits(current.text) or number(current)) return;
            kind = .identifier;
            text = current.text;
        } else {
            kind = .string;
            const filter = &r.filters[@backingInt(kind)];
            if (filter.empty()) return;
            // Go runes are not strings.
            if (f.language == .go and f.source[current.offset] == '\'') return;
            text = try value(f.scratch, f.language, current.text, raw(f.language, f.source, tokens, i));
            if (!filter.admits(text)) return;
        }
        for (r.patterns) |named| {
            if (named.kind == kind and named.pattern.matches(text)) break;
        } else return;
        while (f.counted < current.offset) : (f.counted += 1) if (f.source[f.counted] == '\n') {
            f.line += 1;
            f.line_start = f.counted + 1;
        };
        try r.found.append(r.strings, .{
            .path = f.path,
            .kind = kind,
            .text = try r.strings.dupe(u8, text),
            .offset = current.offset,
            .line = f.line,
            .column = current.offset - f.line_start + 1,
        });
    }

    fn sequenceToken(observer: *l.Observer, stream: []const l.Token) error{OutOfMemory}!void {
        const f: *File = @fieldParentPtr("observer", observer);
        const current = stream[stream.len - 1];
        switch (current.kind) {
            .word => try f.sequence(current),
            .punctuation => try f.sequence(current),
            .string => f.used = 0,
            .template => f.used = 0,
            .newline => {},
        }
        if (current.kind == .word or current.kind == .string) try token(observer, stream);
    }

    fn boundary(observer: *l.Observer) void {
        const f: *File = @fieldParentPtr("observer", observer);
        f.used = 0;
    }

    /// The nth code token back from the end of the bounded sequence window.
    fn back(f: *const File, n: usize) l.Token {
        return f.window[(f.next + f.window.len - n) % f.window.len];
    }

    fn sequence(f: *File, current: l.Token) !void {
        const r = f.recorder;
        if (f.window.len == 0) f.window = try f.scratch.alloc(l.Token, r.width);
        f.window[f.next] = current;
        f.next = (f.next + 1) % f.window.len;
        f.used = @min(f.used + 1, f.window.len);
        if (!r.endings.admits(current.text)) return;
        const recorded = r.found.items.len;
        for (r.sequences) |parts| {
            if (parts.len > f.used) continue;
            for (parts, 0..) |part, i| {
                if (!part.matches(f.back(parts.len - i).text)) break;
            } else {
                const offset = f.back(parts.len).offset;
                // Several rules may name the same occurrence: it ends at this
                // token, so where it starts tells it from the others.
                for (r.found.items[recorded..]) |found| {
                    if (found.kind == .sequence and found.offset == offset) break;
                } else {
                    var length = parts.len - 1;
                    for (0..parts.len) |i| length += f.back(parts.len - i).text.len;
                    var text: std.ArrayList(u8) = try .initCapacity(r.strings, length);
                    const spelled = try r.strings.alloc([]const u8, parts.len);
                    for (spelled, 0..) |*slot, i| {
                        if (i > 0) text.appendAssumeCapacity(' ');
                        const from = text.items.len;
                        text.appendSliceAssumeCapacity(f.back(parts.len - i).text);
                        slot.* = text.items[from..];
                    }
                    while (f.counted < offset) : (f.counted += 1) if (f.source[f.counted] == '\n') {
                        f.line += 1;
                        f.line_start = f.counted + 1;
                    };
                    const back_lines = std.mem.count(u8, f.source[offset..f.counted], "\n");
                    const start = if (back_lines == 0) f.line_start else if (std.mem.findScalarLast(u8, f.source[0..offset], '\n')) |n| n + 1 else 0;
                    try r.found.append(r.strings, .{
                        .kind = .sequence,
                        .path = f.path,
                        .text = text.items,
                        .parts = spelled,
                        .offset = offset,
                        .line = f.line - back_lines,
                        .column = offset - start + 1,
                    });
                }
            }
        }
    }
};

/// A word that is a numeric literal. A word spelled other than it reads (a
/// Zig `@"64"`) is a quoted identifier, whatever its first byte.
fn number(word: l.Token) bool {
    return word.text.len > 0 and std.ascii.isDigit(word.text[0]) and word.end - word.offset == word.text.len;
}

/// Rejects most tokens by first byte and length before any pattern runs.
const Filter = struct {
    first: [256]bool = @splat(false),
    any_first: bool = false,
    /// Bit n admits length n; bit 63 admits 63 and longer.
    lengths: u64 = 0,

    fn add(f: *Filter, pattern: []const u8) void {
        var least: usize = 0;
        var open = false;
        for (pattern) |c| {
            if (c == '*') open = true else least += 1;
        }
        if (pattern.len == 0 or pattern[0] == '*' or pattern[0] == '?') f.any_first = true else f.first[pattern[0]] = true;
        if (open) {
            f.lengths |= ~@as(u64, 0) << @intCast(@min(least, 63));
        } else f.lengths |= @as(u64, 1) << @intCast(@min(least, 63));
    }
    fn empty(f: *const Filter) bool {
        return f.lengths == 0;
    }
    fn admits(f: *const Filter, text: []const u8) bool {
        if (f.lengths & (@as(u64, 1) << @intCast(@min(text.len, 63))) == 0) return false;
        return f.any_first or (text.len > 0 and f.first[text[0]]);
    }
};

/// A Go backquoted string or a Python string with an `r` prefix keeps its
/// backslashes.
fn raw(language: t.Language, source: []const u8, tokens: []const l.Token, i: usize) bool {
    const token = tokens[i];
    return switch (language) {
        .go => source[token.offset] == '`',
        .python => i > 0 and tokens[i - 1].kind == .word and tokens[i - 1].end == token.offset and std.mem.findAny(u8, tokens[i - 1].text, "rR") != null,
        else => false,
    };
}

/// A string literal's value: the escapes its language defines, with an
/// unknown escape kept as written, but in JavaScript, where it is the
/// character after the `\`. Code points are UTF-8; `\x` is a byte in Zig, C,
/// Go, Rust and Nim and a code point in Python and JavaScript. A line a `\`
/// continues joins the next where the language has it.
pub fn value(arena: std.mem.Allocator, language: t.Language, text: []const u8, keep: bool) std.mem.Allocator.Error![]const u8 {
    if (keep or std.mem.findScalar(u8, text, '\\') == null) return text;
    var out: std.ArrayList(u8) = try .initCapacity(arena, text.len);
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] != '\\' or i + 1 == text.len) {
            out.appendAssumeCapacity(text[i]);
            i += 1;
            continue;
        }
        const c = text[i + 1];
        switch (language) {
            .c, .python, .javascript, .rust => if (l.continued(text, i)) |next| {
                i = next;
                // Rust drops the next line's indentation too.
                if (language == .rust) i = std.mem.findNonePos(u8, text, i, " \t\r\n") orelse text.len;
                continue;
            },
            .zig, .go, .nim, .java => {},
        }
        const simple: ?u8 = switch (c) {
            '\\', '\'', '"' => c,
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            's' => if (language == .java) ' ' else null,
            'c' => if (language == .nim) '\r' else null,
            'l' => if (language == .nim) '\n' else null,
            'a' => if (language == .zig or language == .rust or language == .java or language == .javascript) null else 7,
            'b' => if (language == .zig or language == .rust) null else 8,
            'f' => if (language == .zig or language == .rust) null else 12,
            'v' => if (language == .zig or language == .rust or language == .java) null else 11,
            'e' => if (language == .c or language == .nim) 27 else null,
            '?' => if (language == .c) '?' else null,
            // `\0` is NUL there; elsewhere it starts an octal or decimal escape.
            '0' => if (language == .zig or language == .rust or (language == .javascript and !(i + 2 < text.len and std.ascii.isDigit(text[i + 2])))) 0 else null,
            else => null,
        };
        if (simple) |byte| {
            try out.append(arena, byte);
            i += 2;
            continue;
        }
        if (escape(language, text, i)) |decoded| {
            if (decoded.byte) {
                try out.append(arena, @intCast(decoded.code));
            } else {
                var buf: [4]u8 = @splat(0);
                const len = std.unicode.utf8Encode(decoded.code, &buf) catch {
                    try out.appendSlice(arena, text[i..decoded.end]);
                    i = decoded.end;
                    continue;
                };
                try out.appendSlice(arena, buf[0..len]);
            }
            i = decoded.end;
            continue;
        }
        // A bad `\x` or `\u` is no escape of JavaScript's either.
        const start = if (language == .javascript and c != 'x' and c != 'u') i + 1 else i;
        try out.appendSlice(arena, text[start .. i + 2]);
        i += 2;
    }
    return out.items;
}
const Escape = struct { code: u21, end: usize, byte: bool };
/// Numeric escapes at `text[i] == '\\'`.
fn escape(language: t.Language, text: []const u8, i: usize) ?Escape {
    const c = text[i + 1];
    const byte_x = language != .python and language != .javascript;
    switch (c) {
        'x' => {
            if (language == .java) return null;
            // C reads every following hex digit; the others exactly two.
            const max: usize = if (language == .c) text.len else i + 4;
            const digits = hexRun(text, i + 2, max);
            if (digits == i + 2 or (language != .c and digits != i + 4)) return null;
            const code = std.fmt.parseInt(u32, text[i + 2 .. digits], 16) catch return null;
            return .{ .code = @intCast(code & 0xff), .end = digits, .byte = byte_x };
        },
        'u', 'U' => {
            if (c == 'u' and i + 2 < text.len and text[i + 2] == '{') {
                if (language != .zig and language != .rust and language != .javascript and language != .nim) return null;
                const close = std.mem.findScalarPos(u8, text, i + 3, '}') orelse return null;
                const code = std.fmt.parseInt(u21, text[i + 3 .. close], 16) catch return null;
                return .{ .code = code, .end = close + 1, .byte = false };
            }
            if (c == 'U' and (language == .zig or language == .rust or language == .javascript or language == .java)) return null;
            if (c == 'u' and (language == .zig or language == .rust)) return null;
            const width: usize = if (c == 'u') 4 else 8;
            if (i + 2 + width > text.len or hexRun(text, i + 2, i + 2 + width) != i + 2 + width) return null;
            const code = std.fmt.parseInt(u21, text[i + 2 .. i + 2 + width], 16) catch return null;
            const end = i + 2 + width;
            // These two spell UTF-16: a pair is one code point.
            if (language == .javascript or language == .java) if (lowSurrogate(text, end)) |low| {
                if (code >= 0xd800 and code <= 0xdbff) return .{ .code = 0x10000 + (code - 0xd800) * 0x400 + low, .end = end + 6, .byte = false };
            };
            return .{ .code = code, .end = end, .byte = false };
        },
        '0'...'9' => {
            if (language == .nim) {
                // Nim spells a byte in decimal.
                var end = i + 1;
                while (end < text.len and end < i + 4 and std.ascii.isDigit(text[end])) : (end += 1) {}
                const code = std.fmt.parseInt(u16, text[i + 1 .. end], 10) catch return null;
                if (code > 255) return null;
                return .{ .code = @intCast(code), .end = end, .byte = true };
            }
            if (language == .zig or language == .rust or c > '7') return null;
            var end = i + 1;
            while (end < text.len and end < i + 4 and text[end] >= '0' and text[end] <= '7') : (end += 1) {}
            if (language == .go and end != i + 4) return null;
            const code = std.fmt.parseInt(u16, text[i + 1 .. end], 8) catch return null;
            if (code > 255) return null;
            return .{ .code = @intCast(code), .end = end, .byte = byte_x };
        },
        else => return null,
    }
}
/// The low half of a surrogate pair escaped at `i`, less its base.
fn lowSurrogate(text: []const u8, i: usize) ?u21 {
    if (!std.mem.startsWith(u8, text[i..], "\\u") or hexRun(text, i + 2, i + 6) != i + 6) return null;
    const code = std.fmt.parseInt(u21, text[i + 2 .. i + 6], 16) catch return null;
    return if (code >= 0xdc00 and code <= 0xdfff) code - 0xdc00 else null;
}
fn hexRun(text: []const u8, from: usize, max: usize) usize {
    var end = from;
    while (end < text.len and end < max and std.ascii.isHex(text[end])) : (end += 1) {}
    return end;
}
