//! `gantry.toml`: which files to read, how to resolve their imports, and the rules
//! they are held to.
//!
//! The tables are the library's own types by their own names: `[scan]` is
//! `gantry.Options`, and each list of rules a field of `gantry.rules.Rules`. What a
//! file must not say, or cannot, has a type of its own here, and `complete` holds
//! each to the library's: a field the library gains is a compile error until a file
//! can say it.
const std = @import("std");
const gantry = @import("gantry");
const place = @import("place.zig");
const strand = @import("strand");
const Allocator = std.mem.Allocator;
const Step = place.Step;
const Writer = std.Io.Writer;
const rules_module = gantry.rules;

/// The file as it is written.
pub const Config = struct {
    files: Files = .{},
    scan: Scan = .{},
    ordered: []const rules_module.OrderedLayers = &.{},
    forbidden: []const rules_module.EdgeRule = &.{},
    allowed: []const Allowed = &.{},
    nothing_imports: []const Entry = &.{},
    independent: []const rules_module.Independent = &.{},
    references: []const rules_module.ReferenceRule = &.{},
    required: []const rules_module.Required = &.{},
    reachable: []const rules_module.Reachable = &.{},
    must_import: []const rules_module.MustImport = &.{},
    limits: []const rules_module.Limit = &.{},
    dependencies: []const rules_module.DependencyRule = &.{},
    tokens: []const Token = &.{},
    cycles: []const rules_module.CycleRule = &.{},
};

/// The files that are read, among those no `.gitignore` leaves out.
pub const Files = struct {
    /// Path patterns: a file is taken when one matches it or a directory above it.
    include: []const []const u8 = &.{"**"},
    /// Path patterns: a file one matches, or a directory above it, is left out.
    exclude: []const []const u8 = &.{},
    /// The most bytes one file may hold. A larger one ends the run.
    max_bytes: u64 = 64 << 20,
};

/// How imports are read and resolved: `gantry.Options`, less what only a program
/// that calls gantry can give. The token rules are the file's `tokens`.
pub const Scan = struct {
    kinds: []const gantry.Kind = defaults.kinds,
    manifests: bool = defaults.manifests,
    strict_imports: bool = defaults.strict_imports,
    named_modules: []const gantry.NamedModule = defaults.named_modules,
    include_roots: []const []const u8 = defaults.include_roots,
    python_roots: []const []const u8 = defaults.python_roots,
    go_target: ?gantry.GoTarget = defaults.go_target,
    python_initializers: gantry.PythonInitializers = defaults.python_initializers,
    python_star_reexports: bool = defaults.python_star_reexports,
    test_paths: []const []const u8 = defaults.test_paths,

    const defaults: gantry.Options = .{};
};

/// `rules.Allow`, whose `at` is this file's to know.
pub const Allowed = struct {
    rule: []const u8,
    from: []const u8 = "**",
    to: []const u8 = "**",
    kind: ?gantry.Kind = null,
    because: []const u8 = "",
};

/// `rules.EdgeRule` as `nothing_imports` reads it, which looks at neither `from` nor
/// `transitive`.
pub const Entry = struct {
    name: []const u8,
    to: []const u8 = "**",
    kind: ?gantry.Kind = null,
    because: []const u8 = "",
    severity: rules_module.Severity = .@"error",
};

/// `rules.TokenRule`, whose `kind` cannot be the one a list of `sequences` stands for.
pub const Token = struct {
    name: []const u8,
    kind: enum { identifier, string } = .identifier,
    tokens: []const []const u8 = &.{},
    sequences: []const []const []const u8 = &.{},
    owners: []const []const u8 = &.{},
    because: []const u8 = "",
    severity: rules_module.Severity = .@"error",
};

comptime {
    complete(rules_module.Rules, Config, &.{});
    complete(gantry.Options, Scan, &.{ "tokens", "frontends", "diagnostics" });
    complete(rules_module.Allow, Allowed, &.{"at"});
    complete(rules_module.EdgeRule, Entry, &.{ "from", "transitive" });
    complete(rules_module.TokenRule, Token, &.{});
}

/// Every field of `Library` but `left_out` is one of `Written`.
fn complete(comptime Library: type, comptime Written: type, comptime left_out: []const []const u8) void {
    for (@typeInfo(Library).@"struct".field_names) |name| {
        for (left_out) |out| {
            if (std.mem.eql(u8, out, name)) break;
        } else if (!@hasField(Written, name)) @compileError("gantry.toml cannot say " ++ @typeName(Library) ++ "." ++ name);
    }
}

/// What a run takes from the file.
pub const Loaded = struct {
    /// As it is written, for where a value of it lies.
    config: Config,
    options: gantry.Options,
    rules: rules_module.Rules,
    /// `rules.allowed`, for `locateAllowance` to write to.
    allowed: []rules_module.Allow,
};

/// The configuration `source` spells, whose strings it borrows. When it cannot be
/// used, what is wrong is written to `errors`, a line for each fault, as
/// `name:line:column: where: what; what may stand there`.
pub fn read(arena: Allocator, name: []const u8, source: []const u8, errors: *Writer) error{ InvalidConfig, WriteFailed, OutOfMemory }!Loaded {
    var diagnostics: strand.core.Diagnostics = .{};
    const config = strand.toml.parseLeaky(Config, arena, source, .{ .diagnostics = &diagnostics }) catch |cause| {
        if (cause == error.OutOfMemory) return error.OutOfMemory;
        try refuse(arena, name, source, cause, &diagnostics, errors);
        return error.InvalidConfig;
    };
    const loaded: Loaded = try load(arena, config);
    var faults: Faults = .{ .arena = arena, .name = name, .source = source, .config = &loaded.config, .errors = errors };
    try faults.check(loaded.rules);
    if (faults.count > 0) return error.InvalidConfig;
    return loaded;
}

fn load(arena: Allocator, config: Config) error{OutOfMemory}!Loaded {
    const allowed = try arena.alloc(rules_module.Allow, config.allowed.len);
    for (config.allowed, allowed) |from, *to| to.* = .{ .rule = from.rule, .from = from.from, .to = from.to, .kind = from.kind, .because = from.because };
    const entries = try arena.alloc(rules_module.EdgeRule, config.nothing_imports.len);
    for (config.nothing_imports, entries) |from, *to| to.* = .{ .name = from.name, .to = from.to, .kind = from.kind, .because = from.because, .severity = from.severity };
    const tokens = try arena.alloc(rules_module.TokenRule, config.tokens.len);
    for (config.tokens, tokens) |from, *to| to.* = .{
        .name = from.name,
        .kind = switch (from.kind) {
            .identifier => .identifier,
            .string => .string,
        },
        .tokens = from.tokens,
        .sequences = from.sequences,
        .owners = from.owners,
        .because = from.because,
        .severity = from.severity,
    };
    var rules: rules_module.Rules = .{ .allowed = allowed, .nothing_imports = entries, .tokens = tokens };
    inline for (@typeInfo(rules_module.Rules).@"struct".field_names) |field| {
        if (comptime @FieldType(rules_module.Rules, field) == @FieldType(Config, field)) @field(rules, field) = @field(config, field);
    }
    var options: gantry.Options = .{ .tokens = tokens };
    inline for (@typeInfo(Scan).@"struct".field_names) |field| @field(options, field) = @field(config.scan, field);
    return .{ .config = config, .options = options, .rules = rules, .allowed = allowed };
}

/// Sets where `allowance`, one of the loaded rules', is written in the file `name`.
pub fn locateAllowance(arena: Allocator, name: []const u8, source: []const u8, loaded: *const Loaded, allowance: *const rules_module.Allow) error{OutOfMemory}!void {
    for (loaded.allowed, 0..) |*mine, i| if (mine == allowance) {
        mine.at = .{ .path = name, .at = try place.of(arena, source, &.{ .{ .field = "allowed" }, .{ .index = i } }) };
        return;
    };
}

/// What a file that reads well says wrongly.
const Faults = struct {
    arena: Allocator,
    name: []const u8,
    source: []const u8,
    config: *const Config,
    errors: *Writer,
    count: usize = 0,

    /// A fault at `path`.
    fn add(f: *Faults, path: []const Step, comptime format: []const u8, args: anytype) error{ WriteFailed, OutOfMemory }!void {
        f.count += 1;
        try start(f.errors, f.name, try place.of(f.arena, f.source, path), path);
        try f.errors.print(format ++ "\n", args);
    }
    /// A fault at the string `text`, which is one of the configuration's.
    fn at(f: *Faults, text: []const u8, comptime format: []const u8, args: anytype) error{ WriteFailed, OutOfMemory }!void {
        var path: std.ArrayList(Step) = .empty;
        _ = try place.find(f.arena, Config, f.config.*, text, &path);
        try f.add(path.items, format, args);
    }
    fn check(f: *Faults, rules: rules_module.Rules) error{ WriteFailed, OutOfMemory }!void {
        const c = f.config;
        for (c.files.include) |pattern| try f.checked(pattern);
        for (c.files.exclude) |pattern| try f.checked(pattern);
        for (c.scan.test_paths) |pattern| try f.checked(pattern);
        for (c.scan.named_modules) |module| try f.checked(module.from);
        for (c.ordered, 0..) |rule, i| {
            // A rule with no layers is there for `covers`, and has no other to name.
            if (rule.default_layer < @max(rule.layers.len, 1)) continue;
            try f.add(&.{ .{ .field = "ordered" }, .{ .index = i }, .{ .field = "default_layer" } }, "no such layer; the first is 0 and the rule has {d}", .{rule.layers.len});
        }
        if (try rules_module.refused(f.arena, rules)) |refusal| {
            // An empty sequence has no text to be found by: its rule's name has.
            const text = if (refusal.pattern.len > 0) refusal.pattern else refusal.rule;
            try f.at(text, "rule '{f}' has a pattern that is {s}", .{ shown(refusal.rule), complaint(refusal.cause) });
        }
        if (c.dependencies.len > 0 and !c.scan.manifests) {
            try f.add(&.{ .{ .field = "scan" }, .{ .field = "manifests" } }, "false, and the rules of `dependencies` are about manifests", .{});
        }
        for (rules.allowed, 0..) |allowance, i| if (!allowing(rules, allowance.rule)) {
            f.count += 1;
            const path = [_]Step{ .{ .field = "allowed" }, .{ .index = i }, .{ .field = "rule" } };
            try start(f.errors, f.name, try place.of(f.arena, f.source, &path), &path);
            try f.errors.print("no rule that takes allowances is named '{f}'; here stands ", .{shown(allowance.rule)});
            try writeAllowing(f.errors, rules);
        };
    }
    fn checked(f: *Faults, text: []const u8) error{ WriteFailed, OutOfMemory }!void {
        // Compiled as the run compiles it, so one the run takes is not refused here.
        var globs: rules_module.Globs = .{ .arena = f.arena };
        _ = globs.get(.path, text) catch |cause| switch (cause) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidPattern, error.PatternTooLong => |refusal| return f.at(text, "a pattern that is {s}", .{complaint(refusal)}),
        };
    }
};

fn complaint(cause: error{ InvalidPattern, PatternTooLong }) []const u8 {
    return switch (cause) {
        error.InvalidPattern => "not well formed: a `[` needs its `]`, a `\\` something after it, and a sequence its parts",
        error.PatternTooLong => "too long",
    };
}

/// Whether `name` is a rule that takes allowances.
fn allowing(rules: rules_module.Rules, name: []const u8) bool {
    inline for (rules_module.allowing) |list| {
        for (@field(rules, list)) |rule| if (std.mem.eql(u8, rule.name, name)) return true;
    }
    return false;
}
/// The names of the rules that take allowances, or that there are none.
fn writeAllowing(w: *Writer, rules: rules_module.Rules) Writer.Error!void {
    var first = true;
    inline for (rules_module.allowing) |list| {
        for (@field(rules, list)) |rule| {
            try w.writeAll(if (first) "one of " else ", ");
            first = false;
            try w.print("'{f}'", .{shown(rule.name)});
        }
    }
    try w.writeAll(if (first) "nothing: the file has no such rule\n" else "\n");
}

/// A string of the file's in a message, with no byte a terminal acts on.
fn shown(text: []const u8) std.ascii.HexEscape {
    return std.ascii.hexEscape(text, .lower);
}

/// The line for a file that does not read as a `Config`.
fn refuse(arena: Allocator, name: []const u8, source: []const u8, cause: strand.toml.ParseError(Config), diagnostics: *const strand.core.Diagnostics, w: *Writer) error{ WriteFailed, OutOfMemory }!void {
    const frames = diagnostics.path.frames();
    const path = try arena.alloc(Step, frames.len);
    for (frames, path) |*frame, *step| step.* = switch (frame.kind) {
        .field => .{ .field = try arena.dupe(u8, frame.name.view()) },
        .index => .{ .index = frame.index },
    };
    // What is wrong, and where to look for what is right.
    const Said = struct { what: []const u8, known: ?[]const Step = null };
    const said: Said = switch (cause) {
        error.UnknownField => .{ .what = "no such key", .known = path[0..path.len -| 1] },
        error.UnknownVariant => .{ .what = "no such value", .known = path },
        error.UnexpectedType, error.NumberOutOfRange, error.InexactNumber => .{ .what = "not a value this can be", .known = path },
        error.MissingField => .{ .what = "missing", .known = path },
        error.DuplicateField => .{ .what = "given twice" },
        error.InvalidUtf8 => .{ .what = "not UTF-8" },
        error.SyntaxError => .{ .what = "not TOML" },
        else => .{ .what = @errorName(cause) },
    };
    // A value has its place by the way to it, a key its value's; what the reader
    // could not make out has the place it stopped at.
    const at: ?gantry.Position = if (said.known != null)
        try place.of(arena, source, path)
    else if (diagnostics.line) |line|
        .{ .offset = diagnostics.offset, .line = line, .column = diagnostics.column orelse 1 }
    else
        null;
    try start(w, name, at, path);
    try w.writeAll(said.what);
    if (said.known) |known| {
        try w.writeAll("; here stands ");
        try possible(Config, known, w);
    }
    try w.writeByte('\n');
}

/// `name:line:column: path: `, as far as each is known.
fn start(w: *Writer, name: []const u8, at: ?gantry.Position, path: []const Step) Writer.Error!void {
    try w.print("{s}:", .{name});
    if (at) |p| try w.print("{d}:{d}:", .{ p.line, p.column });
    try w.writeByte(' ');
    for (path, 0..) |step, i| switch (step) {
        .field => |field| try w.print("{s}{f}", .{ if (i > 0) "." else "", shown(field) }),
        .index => |index| try w.print("[{d}]", .{index}),
    };
    if (path.len > 0) try w.writeAll(": ");
}

/// What may stand at `path` in a `T`, from the type itself. Past the last step the
/// type has, it is what may stand there.
fn possible(comptime T: type, path: []const Step, w: *Writer) Writer.Error!void {
    switch (@typeInfo(T)) {
        .optional => |optional| try possible(optional.child, path, w),
        .pointer => |pointer| {
            if (comptime T == []const u8) return w.writeAll("a string");
            if (path.len > 0) return possible(pointer.child, path[1..], w);
            try w.writeAll("an array, each ");
            try possible(pointer.child, path, w);
        },
        .@"struct" => |structure| {
            if (path.len > 0 and path[0] == .field) inline for (structure.field_names, structure.field_types) |field, Field| {
                if (std.mem.eql(u8, field, path[0].field)) return possible(Field, path[1..], w);
            };
            try w.writeAll("a table with ");
            try words(w, structure.field_names);
        },
        .@"enum" => |enumeration| {
            try w.writeAll("one of ");
            try words(w, enumeration.field_names);
        },
        .bool => try w.writeAll("true or false"),
        .int => try w.writeAll("a whole number, 0 or more"),
        else => @compileError("gantry.toml has no words for a " ++ @typeName(T)),
    }
}
fn words(w: *Writer, comptime names: []const [:0]const u8) Writer.Error!void {
    inline for (names, 0..) |name, i| try w.writeAll(if (i == 0) name else ", " ++ name);
}
