const std = @import("std");
const config_module = @import("config.zig");
const gantry = @import("gantry");
const place = @import("place.zig");
const shakedown = @import("shakedown");
const a = std.testing.allocator;
const eq = std.testing.expectEqual;
const strings = std.testing.expectEqualStrings;

/// `source` is refused with exactly `message`.
fn expectRefused(source: []const u8, message: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    var errors: std.Io.Writer.Allocating = .init(a);
    defer errors.deinit();
    try std.testing.expectError(error.InvalidConfig, config_module.read(arena.allocator(), "gantry.toml", source, &errors.writer));
    try strings(message, errors.written());
}

const whole =
    \\[files]
    \\include = ["src", "docs/**"]
    \\exclude = ["src/generated"]
    \\max_bytes = 1_000_000
    \\
    \\[scan]
    \\kinds = ["import", "test", "link"]
    \\strict_imports = true
    \\include_roots = ["include"]
    \\python_roots = ["", "lib"]
    \\go_target = { os = "linux", arch = "arm64", tags = ["prod"] }
    \\python_initializers = "explicit"
    \\python_star_reexports = false
    \\test_paths = ["**/*_test.zig"]
    \\
    \\[[scan.named_modules]]
    \\name = "core"
    \\path = "src/core/root.zig"
    \\
    \\[[ordered]]
    \\name = "layers"
    \\because = "core ships alone"
    \\severity = "warning"
    \\covers = "src/**"
    \\transitive = true
    \\
    \\[[ordered.layers]]
    \\name = "core"
    \\patterns = ["src/core/**"]
    \\
    \\[[ordered.layers]]
    \\name = "app"
    \\patterns = ["src/app/**", "src/main.zig"]
    \\
    \\[[forbidden]]
    \\name = "ui to db"
    \\from = "src/ui/**"
    \\to = "src/db/**"
    \\kind = "type_only"
    \\
    \\[[nothing_imports]]
    \\name = "entry"
    \\to = "**/main.zig"
    \\
    \\[[independent]]
    \\name = "features"
    \\groups = ["src/features/*"]
    \\
    \\[[references]]
    \\name = "watcher"
    \\target = "lookout"
    \\except_from = ["src/watch.zig"]
    \\
    \\[[required]]
    \\name = "readme"
    \\paths = ["README.md"]
    \\
    \\[[reachable]]
    \\name = "alive"
    \\entries = ["src/main.zig"]
    \\
    \\[[must_import]]
    \\name = "logs"
    \\from = "src/commands/*.zig"
    \\targets = ["log"]
    \\
    \\[[limits]]
    \\name = "shared"
    \\files = "src/shared/**"
    \\min_dependents = 2
    \\max_dependencies = 10
    \\
    \\[[dependencies]]
    \\name = "declared"
    \\unused = ["runtime", "development"]
    \\names = [{ import = "yaml", package = "PyYAML" }]
    \\
    \\[[tokens]]
    \\name = "locks"
    \\kind = "string"
    \\tokens = ["*.lock"]
    \\sequences = [[".", "lock", "("]]
    \\owners = ["src/lock.zig"]
    \\
    \\[[cycles]]
    \\name = "acyclic"
    \\kind = "import"
    \\
    \\[[allowed]]
    \\rule = "acyclic"
    \\from = "src/a.zig"
    \\because = "until a is split"
    \\
;

test "every table reads into the library's own rules and options" {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    var errors: std.Io.Writer.Allocating = .init(a);
    defer errors.deinit();
    const loaded = config_module.read(arena.allocator(), "gantry.toml", whole, &errors.writer) catch |cause| {
        std.debug.print("{s}\n", .{errors.written()});
        return cause;
    };
    try strings("", errors.written());
    const rules = loaded.rules;
    // No list of rules was left empty.
    inline for (@typeInfo(gantry.rules.Rules).@"struct".field_names) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        try eq(1, @field(rules, name).len);
    }
    try strings("layers", rules.ordered[0].name);
    try eq(gantry.rules.Severity.warning, rules.ordered[0].severity);
    try strings("core ships alone", rules.ordered[0].because);
    try strings("src/**", rules.ordered[0].covers.?);
    try eq(2, rules.ordered[0].layers.len);
    try strings("src/main.zig", rules.ordered[0].layers[1].patterns[1]);
    try eq(gantry.Kind.type_only, rules.forbidden[0].kind.?);
    try eq(false, rules.forbidden[0].transitive);
    try strings("**/main.zig", rules.nothing_imports[0].to);
    try strings("src/watch.zig", rules.references[0].except_from[0]);
    try strings("log", rules.must_import[0].targets[0]);
    try eq(2, rules.limits[0].min_dependents);
    try eq(null, rules.limits[0].max_dependents);
    try eq(10, rules.limits[0].max_dependencies.?);
    try eq(gantry.Dependency.Scope.development, rules.dependencies[0].unused[1]);
    try strings("PyYAML", rules.dependencies[0].names[0].package);
    try eq(gantry.Token.Kind.string, rules.tokens[0].kind);
    try strings("lock", rules.tokens[0].sequences[0][1]);
    try strings("until a is split", rules.allowed[0].because);
    // The scan records what the token rules ask for.
    try eq(rules.tokens.ptr, loaded.options.tokens.ptr);
    try eq(3, loaded.options.kinds.len);
    try eq(gantry.Kind.@"test", loaded.options.kinds[1]);
    try eq(true, loaded.options.strict_imports);
    try eq(true, loaded.options.manifests);
    try strings("arm64", loaded.options.go_target.?.arch);
    try eq(gantry.PythonInitializers.explicit, loaded.options.python_initializers);
    try strings("src/core/root.zig", loaded.options.named_modules[0].path);
    try strings("**", loaded.options.named_modules[0].from);
    try eq(1_000_000, loaded.config.files.max_bytes);
}

test "an empty file is the library's defaults" {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    var errors: std.Io.Writer.Allocating = .init(a);
    defer errors.deinit();
    const loaded = try config_module.read(arena.allocator(), "gantry.toml", "", &errors.writer);
    const defaults: gantry.Options = .{};
    try eq(defaults.kinds.len, loaded.options.kinds.len);
    try eq(defaults.python_star_reexports, loaded.options.python_star_reexports);
    try strings("**", loaded.config.files.include[0]);
}

test "a mistake is named with its line, where it is and what may stand there" {
    try expectRefused("[[forbidden]]\nname = \"x\"\nsevrity = \"note\"\n", "gantry.toml:3:11: forbidden[0].sevrity: no such key; here stands a table with name, from, to, kind, transitive, because, severity\n");
    try expectRefused("[[forbidden]]\nname = \"x\"\nseverity = \"fatal\"\n", "gantry.toml:3:12: forbidden[0].severity: no such value; here stands one of note, warning, error\n");
    try expectRefused("[scan]\nmanifests = 1\n", "gantry.toml:2:13: scan.manifests: not a value this can be; here stands true or false\n");
    try expectRefused("[[limits]]\nname = \"x\"\nmin_dependents = -1\n", "gantry.toml:3:18: limits[0].min_dependents: not a value this can be; here stands a whole number, 0 or more\n");
    try expectRefused("[[cycles]]\nfiles = \"**\"\n", "gantry.toml:1:3: cycles[0].name: missing; here stands a string\n");
    // `nothing_imports` reads no `from`, and a token rule's kind is no sequence.
    try expectRefused("[[nothing_imports]]\nname = \"x\"\nfrom = \"a\"\n", "gantry.toml:3:8: nothing_imports[0].from: no such key; here stands a table with name, to, kind, because, severity\n");
    try expectRefused("[[tokens]]\nname = \"x\"\nkind = \"sequence\"\n", "gantry.toml:3:8: tokens[0].kind: no such value; here stands one of identifier, string\n");
}

test "a pattern, an allowance and a table that cannot hold are named where they are written" {
    try expectRefused(
        \\[[ordered]]
        \\name = "layers"
        \\layers = [
        \\  { name = "core", patterns = ["src/core/**", "src/["] },
        \\]
        \\
    , "gantry.toml:4:47: ordered[0].layers[0].patterns[1]: rule 'layers' has a pattern that is not well formed: a `[` needs its `]`, a `\\` something after it, and a sequence its parts\n");
    // A sequence with nothing in it is named by its rule.
    try expectRefused("[[tokens]]\nname = \"calls\"\nsequences = [[]]\n", "gantry.toml:2:8: tokens[0].name: rule 'calls' has a pattern that is not well formed: a `[` needs its `]`, a `\\` something after it, and a sequence its parts\n");
    try expectRefused("[files]\nexclude = [\"a\", \"[\"]\n", "gantry.toml:2:17: files.exclude[1]: a pattern that is not well formed: a `[` needs its `]`, a `\\` something after it, and a sequence its parts\n");
    try expectRefused(
        \\[[cycles]]
        \\name = "acyclic"
        \\
        \\[[required]]
        \\name = "readme"
        \\paths = []
        \\
        \\[[allowed]]
        \\rule = "readme"
        \\
        \\[[allowed]]
        \\rule = "acyclc"
        \\
    ,
        \\gantry.toml:9:8: allowed[0].rule: no rule that takes allowances is named 'readme'; here stands one of 'acyclic'
        \\gantry.toml:12:8: allowed[1].rule: no rule that takes allowances is named 'acyclc'; here stands one of 'acyclic'
        \\
    );
    const layered = "[[ordered]]\nname = \"layers\"\nlayers = [{ name = \"core\", patterns = [\"core/**\"] }, { name = \"app\", patterns = [\"app/**\"] }]\n";
    try expectRefused(layered ++ "default_layer = 2\n", "gantry.toml:4:17: ordered[0].default_layer: no such layer; the first is 0 and the rule has 2\n");
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    var errors: std.Io.Writer.Allocating = .init(a);
    defer errors.deinit();
    const last = try config_module.read(arena.allocator(), "gantry.toml", layered ++ "default_layer = 1\n", &errors.writer);
    try eq(1, last.rules.ordered[0].default_layer);
    try expectRefused("[scan]\nmanifests = false\n[[dependencies]]\nname = \"d\"\n", "gantry.toml:2:13: scan.manifests: false, and the rules of `dependencies` are about manifests\n");
}

test "a pattern the run takes is not refused for its length" {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    var errors: std.Io.Writer.Allocating = .init(a);
    defer errors.deinit();
    const long: [2000]u8 = @splat('a');
    const source = try arena.allocator().print("[files]\nexclude = [\"{s}\"]\n", .{&long});
    const loaded = try config_module.read(arena.allocator(), "gantry.toml", source, &errors.writer);
    try eq(long.len, loaded.config.files.exclude[0].len);
}

test "a value's place is found by the way to it, in tables written in any form" {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const source = "a = [1, [2, \"x\"]]\n[t]\nk = { deep = true }\n[[r]]\nn = 1\n[[r]]\nn = 2\n";
    const cases = [_]struct { path: []const place.Step, line: usize, column: usize }{
        .{ .path = &.{ .{ .field = "a" }, .{ .index = 1 }, .{ .index = 1 } }, .line = 1, .column = 13 },
        .{ .path = &.{ .{ .field = "t" }, .{ .field = "k" }, .{ .field = "deep" } }, .line = 3, .column = 14 },
        .{ .path = &.{ .{ .field = "r" }, .{ .index = 1 }, .{ .field = "n" } }, .line = 7, .column = 5 },
        // What is not there is at what would hold it.
        .{ .path = &.{ .{ .field = "a" }, .{ .index = 9 } }, .line = 1, .column = 5 },
    };
    for (cases) |case| {
        const at = (try place.of(arena.allocator(), source, case.path)).?;
        try eq(case.line, at.line);
        try eq(case.column, at.column);
    }
    try eq(null, try place.of(arena.allocator(), source, &.{.{ .field = "zz" }}));
    try eq(null, try place.of(arena.allocator(), "not toml", &.{.{ .field = "a" }}));
}

/// Any text either loads or is refused with a message and nothing else.
fn anyText(_: void, case: *shakedown.Case) anyerror!void {
    const text = try shakedown.gen.string(case.source, case.gpa, .{ .kind = .bytes, .max_len = 200 });
    case.note("text: {any}", .{text});
    var arena: std.heap.ArenaAllocator = .init(case.gpa);
    defer arena.deinit();
    var errors: std.Io.Writer.Allocating = .init(case.gpa);
    defer errors.deinit();
    if (config_module.read(arena.allocator(), "gantry.toml", text, &errors.writer)) |_| {
        try eq(0, errors.written().len);
    } else |cause| {
        if (cause != error.InvalidConfig) return cause;
        try std.testing.expect(std.mem.startsWith(u8, errors.written(), "gantry.toml:"));
        try std.testing.expect(std.mem.endsWith(u8, errors.written(), "\n"));
    }
}
test "check: any bytes are a configuration or a mistake with a message" {
    try shakedown.check(a, {}, anyText, .{});
}

fn loadAll(gpa: std.mem.Allocator) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var buffer: [64]u8 = undefined;
    var errors: std.Io.Writer = .fixed(&buffer);
    _ = try config_module.read(arena.allocator(), "gantry.toml", whole, &errors);
}
test "memory running out while reading is OutOfMemory and leaks nothing" {
    var backing: shakedown.alloc.NoResize = .init(a);
    try std.testing.checkAllAllocationFailures(backing.allocator(), loadAll, .{});
}
