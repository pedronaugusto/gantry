const std = @import("std");
const Cli = @import("cli.zig").Cli;
const ensign = @import("ensign");
const gantry = @import("gantry");
const runner = @import("run.zig");
const shakedown = @import("shakedown");
const a = std.testing.allocator;
const eq = std.testing.expectEqual;
const io = std.testing.io;
const strings = std.testing.expectEqualStrings;

/// A project in a directory of its own.
const Project = struct {
    tmp: std.testing.TmpDir,

    fn init(files: []const [2][]const u8) !Project {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        for (files) |file| {
            if (std.Io.Dir.path.dirname(file[0])) |dir| try tmp.dir.createDirPath(io, dir);
            try tmp.dir.writeFile(io, .{ .sub_path = file[0], .data = file[1] });
        }
        return .{ .tmp = tmp };
    }
    fn deinit(p: *Project) void {
        p.tmp.cleanup();
        p.* = undefined;
    }
    /// A run from the project's directory ends with `status` and writes `out` and
    /// `errors`.
    fn expect(p: *const Project, cli: Cli, status: u8, out: []const u8, errors: []const u8) !void {
        var written: std.Io.Writer.Allocating = .init(a);
        defer written.deinit();
        var complaints: std.Io.Writer.Allocating = .init(a);
        defer complaints.deinit();
        const got = try runner.run(a, io, p.tmp.dir, cli, &written.writer, &complaints.writer);
        try strings(errors, complaints.written());
        try strings(out, written.written());
        try eq(status, got);
    }
};

const rules =
    \\[[ordered]]
    \\name = "layers"
    \\because = "core ships alone"
    \\
    \\[[ordered.layers]]
    \\name = "core"
    \\patterns = ["core/**"]
    \\
    \\[[ordered.layers]]
    \\name = "app"
    \\patterns = ["app/**"]
    \\
    \\[[cycles]]
    \\name = "acyclic"
    \\severity = "warning"
    \\
;
const sources = [_][2][]const u8{
    .{ "gantry.toml", rules },
    .{ ".gitignore", "*.gen.py\n/out/\n" },
    .{ "app/main.py", "import core.store\n" },
    .{ "core/store.py", "x = 1\nimport app.main\n" },
    .{ "core/bad.gen.py", "import app.main\n" },
    .{ "out/core/late.py", "import app.main\n" },
};

test "a project of any language is checked by its gantry.toml, less what is ignored" {
    var project: Project = try .init(&sources);
    defer project.deinit();
    try project.expect(.{}, runner.found,
        \\core/store.py:2:1: error: core/store.py -> app/main.py goes up a layer [layers]
        \\    core ships alone
        \\app/main.py:1:1: warning: app/main.py -> core/store.py -> app/main.py is a cycle [acyclic]
        \\
    , "");
    try project.expect(.{ .format = .markdown }, runner.found,
        \\| Severity | Where | Finding | Rule |
        \\|---|---|---|---|
        \\| error | `core/store.py:2:1` | `core/store.py` -> `app/main.py` goes up a layer | `layers`: core ships alone |
        \\| warning | `app/main.py:1:1` | `app/main.py` -> `core/store.py` -> `app/main.py` is a cycle | `acyclic` |
        \\
    , "");
}

test "warnings alone end with 0, and a clean project writes nothing" {
    var project: Project = try .init(&.{
        .{ "gantry.toml", "[[forbidden]]\nname = \"no b\"\nto = \"b.py\"\nseverity = \"warning\"\n" },
        .{ "a.py", "import b\n" },
        .{ "b.py", "" },
    });
    defer project.deinit();
    try project.expect(.{}, runner.clean, "a.py:1:1: warning: a.py -> b.py is forbidden [no b]\n", "");
    try project.tmp.dir.writeFile(io, .{ .sub_path = "a.py", .data = "" });
    try project.expect(.{}, runner.clean, "", "");
}

test "a stale allowance is a finding at its line of the configuration" {
    var project: Project = try .init(&.{
        .{ "sub/gantry.toml", "[[cycles]]\nname = \"acyclic\"\n\n[[allowed]]\nrule = \"acyclic\"\nfrom = \"a.py\"\nbecause = \"until a is split\"\n" },
        .{ "sub/a.py", "" },
        .{ "outside.py", "" },
    });
    defer project.deinit();
    // The root is the configuration's own directory.
    try project.expect(.{ .config = "sub/gantry.toml" }, runner.found, "gantry.toml:4:3: error: the allowance from a.py to ** exempts nothing [acyclic]\n    until a is split\n", "");
}

test "include and exclude name files and directories" {
    const file = "[files]\ninclude = [\"src\"]\nexclude = [\"src/vendor\", \"**/skip.py\"]\n[[required]]\nname = \"seen\"\npaths = [\"src/a.py\", \"src/deep/b.py\", \"src/deep/skip.py\", \"src/vendor/c.py\", \"other.py\"]\n";
    var project: Project = try .init(&.{
        .{ "gantry.toml", file },
        .{ "src/a.py", "" },
        .{ "src/deep/b.py", "" },
        .{ "src/deep/skip.py", "" },
        .{ "src/vendor/c.py", "" },
        .{ "other.py", "" },
    });
    defer project.deinit();
    try project.expect(.{}, runner.found,
        \\src/deep/skip.py: error: src/deep/skip.py is required and missing [seen]
        \\src/vendor/c.py: error: src/vendor/c.py is required and missing [seen]
        \\other.py: error: other.py is required and missing [seen]
        \\
    , "");
}

test "a check that could not be made ends with 2 and says why" {
    var project: Project = try .init(&.{
        .{ "bad.toml", "[[cycles]]\nnam = \"x\"\n" },
        .{ "small.toml", "[files]\nmax_bytes = 3\n" },
        .{ "strict.toml", "[scan]\nstrict_imports = true\n[files]\ninclude = [\"a.zig\"]\n" },
        .{ "plain.toml", "" },
        .{ "a.zig", "const b =\n    @import(name);\n" },
    });
    defer project.deinit();
    try project.expect(.{}, runner.failed, "", "gantry: gantry.toml is not here; --config names another\n");
    try project.expect(.{ .config = "bad.toml" }, runner.failed, "", "bad.toml:2:7: cycles[0].nam: no such key; here stands a table with name, files, kind, because, severity\n");
    try project.expect(.{ .config = "small.toml" }, runner.failed, "", "gantry: a.zig: larger than files.max_bytes\n");
    try project.expect(.{ .config = "strict.toml" }, runner.failed, "", "gantry: a.zig:2:5: UnsupportedImport\n");
    try project.expect(.{ .config = "plain.toml", .depth = 1 }, runner.failed, "", "gantry: --depth is for a drawing: --format dot or mermaid\n");
    try project.expect(.{ .config = "plain.toml", .format = .dot, .cluster = .layer }, runner.failed, "", "gantry: --cluster layer: plain.toml has no ordered rule\n");
    try project.expect(.{ .config = "plain.toml", .format = .dot, .around = &.{"none"} }, runner.failed, "", "gantry: --around: no file matches\n");
}

test "a file that is not what its name says spoils the run after the report" {
    var project: Project = try .init(&.{
        .{ "gantry.toml", "[[required]]\nname = \"readme\"\npaths = [\"README.md\"]\n" },
        .{ "package.json", "{" },
    });
    defer project.deinit();
    try project.expect(
        .{},
        runner.failed,
        "README.md: error: README.md is required and missing [readme]\n",
        "gantry: package.json: InvalidManifest; the check is not whole without it: mend it, or leave it out with files.exclude\n",
    );
}

/// What a run of `cli` in `project` writes.
fn output(project: *const Project, cli: Cli) ![]u8 {
    var written: std.Io.Writer.Allocating = .init(a);
    defer written.deinit();
    var errors: std.Io.Writer.Allocating = .init(a);
    defer errors.deinit();
    _ = try runner.run(a, io, project.tmp.dir, cli, &written.writer, &errors.writer);
    try strings("", errors.written());
    return written.toOwnedSlice();
}

test "drawings show the whole graph, a neighbourhood or directories" {
    var project: Project = try .init(&(sources ++ [_][2][]const u8{.{ "tools/gen.py", "import app.main\n" }}));
    defer project.deinit();
    const near = try output(&project, .{ .format = .mermaid, .around = &.{"core/*.py"} });
    defer a.free(near);
    try std.testing.expect(std.mem.find(u8, near, "core/store.py") != null);
    try std.testing.expect(std.mem.find(u8, near, "app/main.py") != null);
    try std.testing.expect(std.mem.find(u8, near, "tools/gen.py") == null);
    const directories = try output(&project, .{ .format = .dot, .depth = 1 });
    defer a.free(directories);
    try std.testing.expect(std.mem.find(u8, directories, "\"tools\" -> \"app\"") != null);
    try std.testing.expect(std.mem.find(u8, directories, "main.py") == null);
}

test "every format is the same bytes however the files came to be there" {
    var backwards = sources;
    std.mem.reverse([2][]const u8, &backwards);
    var one: Project = try .init(&sources);
    defer one.deinit();
    var other: Project = try .init(&backwards);
    defer other.deinit();
    for (std.enums.values(@FieldType(Cli, "format"))) |format| {
        const x = try output(&one, .{ .format = format });
        defer a.free(x);
        const y = try output(&other, .{ .format = format });
        defer a.free(y);
        try strings(x, y);
        try std.testing.expect(x.len > 0);
    }
}

test "the command line reads into a run, and its mistakes are ensign's" {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const args = [_][]const u8{ "--format", "dot", "--around", "src/**", "--around", "lib/**", "--steps", "2", "--cluster", "directory", "-c", "x.toml" };
    const cli = (try ensign.parse(Cli, arena.allocator(), &args, .{})).parsed;
    try eq(.dot, cli.format);
    try eq(2, cli.around.len);
    try eq(2, cli.steps);
    try eq(gantry.report.Cluster.directory, cli.cluster);
    try strings("x.toml", cli.config);
    try eq(null, cli.misuse());
    // Steps from nothing are a mistake, and so is a format there is not.
    for ([_][]const []const u8{ &.{ "--steps", "2" }, &.{ "--format", "svg" }, &.{"extra"} }) |bad| {
        if (ensign.parse(Cli, arena.allocator(), bad, .{})) |_| return error.TestUnexpectedResult else |_| {}
    }
}

fn runAll(gpa: std.mem.Allocator, dir: std.Io.Dir) !void {
    var written: std.Io.Writer.Allocating = .init(gpa);
    defer written.deinit();
    var errors: std.Io.Writer.Allocating = .init(gpa);
    defer errors.deinit();
    _ = runner.run(gpa, io, dir, .{}, &written.writer, &errors.writer) catch |cause| switch (cause) {
        // A writer that grows says so by failing to write.
        error.WriteFailed => return error.OutOfMemory,
        else => |other| return other,
    };
}
test "a run that memory runs out in ends with it and leaks nothing" {
    var project: Project = try .init(&sources);
    defer project.deinit();
    var backing: shakedown.alloc.NoResize = .init(a);
    try std.testing.checkAllAllocationFailures(backing.allocator(), runAll, .{project.tmp.dir});
}
