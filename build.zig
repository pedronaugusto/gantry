const std = @import("std");
const zon = @import("build.zig.zon");

/// What a project that depends on gantry builds: the `gantry` module and its library.
/// Built by itself, as an installer builds it, gantry installs its program too.
/// A library takes no option that changes what a consumer compiles: two dependents asking for two argument sets would make two instances of
/// gantry, and Zig refuses one file in two modules. The tests, example, checks and gate
/// are `dev`'s.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const aegis = b.dependency("aegis", .{ .target = target, .optimize = optimize }).module("aegis");
    // Path rules use sweep; semantic scalar domains use aegis; Markdown link
    // labels fold by xenoglyph.
    const sweep = b.dependency("sweep", .{ .target = target, .optimize = optimize }).module("sweep");
    const xenoglyph = b.dependency("xenoglyph", .{ .target = target, .optimize = optimize }).module("xenoglyph");
    const root = b.addModule("gantry", .{ .root_source_file = b.path("src/gantry.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "sweep", .module = sweep }, .{ .name = "aegis", .module = aegis }, .{ .name = "xenoglyph", .module = xenoglyph } } });
    b.installArtifact(b.addLibrary(.{ .name = "gantry", .root_module = root }));
    if (b.isRoot()) b.installArtifact(b.addExecutable(.{ .name = "gantry", .root_module = programModule(b, root, "src/program.zig") orelse return }));
}

/// The `gantry` program of the instance `dep`, for its target and in its mode, for a
/// build that runs it. ensign and strand are lazy dependencies the library never
/// asks for: null until they are fetched, when Zig fetches them and runs the build
/// again.
///
///     const gantry = b.dependency("gantry", .{ .target = target, .optimize = optimize });
///     const check = b.addRunArtifact(@import("gantry").program(gantry) orelse return);
pub fn program(dep: *std.Build.Dependency) ?*std.Build.Step.Compile {
    const d = dep.builder;
    return d.addExecutable(.{ .name = "gantry", .root_module = programModule(d, dep.module("gantry"), "src/program.zig") orelse return null });
}

/// The program's sources from `source`, over the library's module `library`.
fn programModule(b: *std.Build, library: *std.Build.Module, source: []const u8) ?*std.Build.Module {
    const target = library.resolved_target.?;
    const optimize = library.optimize.?;
    // Both are asked for before either is missed, so one more run has them all.
    const ensign = b.dependencyLazy("ensign", .{ .target = target, .optimize = optimize }) catch null;
    const strand = b.dependencyLazy("strand", .{ .target = target, .optimize = optimize }) catch null;
    const options = b.addOptions();
    options.addOption([]const u8, "version", zon.version);
    return b.createModule(.{ .root_source_file = b.path(source), .target = target, .optimize = optimize, .imports = &.{
        .{ .name = "gantry", .module = library },
        .{ .name = "sweep", .module = b.dependency("sweep", .{ .target = target, .optimize = optimize }).module("sweep") },
        .{ .name = "ensign", .module = (ensign orelse return null).module("ensign") },
        .{ .name = "strand", .module = (strand orelse return null).module("strand") },
        .{ .name = "program_options", .module = options.createModule() },
    } });
}

/// gantry's development: its tests, example, checks and benchmarks under
/// preflight's gate. Run through bay.
pub fn dev(b: *std.Build, tools: type) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_filter = b.option([]const u8, "test-filter", "Select tests by name");
    const package = b.dependency("gantry", .{ .target = target, .optimize = optimize });
    const p = package.builder;
    const module = package.module("gantry");
    const library = package.artifact("gantry");
    const aegis_package = p.dependency("aegis", .{ .target = target, .optimize = optimize });
    const filters = if (test_filter) |filter| &.{filter} else &.{};
    // The tests are the module's own, so they reach its files.
    // The schema the SARIF goldens are held to, which the tests embed.
    module.addAnonymousImport("sarif_schema", .{ .root_source_file = p.path("ci/sarif-schema-2.1.0.json") });
    const tests = b.addTest(.{ .name = "gantry-tests", .filters = filters, .root_module = module });
    const domains = b.step("check-domains", "Reject raw counts and mixed diagnostic domains");
    for ([_][]const u8{ "raw_count", "mixed_offset" }) |name| {
        const negative = b.addObject(.{ .name = name, .root_module = b.createModule(.{ .root_source_file = p.path(b.fmt("ci/domains/{s}.zig", .{name})), .target = target, .optimize = optimize, .imports = &.{.{ .name = "gantry", .module = module }} }) });
        negative.expect_errors = .{ .contains = if (std.mem.eql(u8, name, "raw_count")) "error: expected type 'units.Count(types.ReferenceCountTag,usize)', found 'usize'" else "error: expected type '?id.Identity(types.ByteOffsetTag,usize,false)', found 'units.Count(types.ReferenceCountTag,usize)'" };
        domains.dependOn(&negative.step);
    }
    const test_step = b.step("test", "Run the tests and example");
    test_step.dependOn(domains);
    test_step.dependOn(&b.addRunArtifact(tests).step);
    // The benchmarks' inputs keep their bytes, so a change to them is seen
    // before it moves a measurement.
    const fixtures = b.addTest(.{ .name = "bench-fixtures", .filters = filters, .root_module = b.createModule(.{ .root_source_file = p.path("bench/fixtures.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "aegis", .module = aegis_package.module("aegis") }} }) });
    test_step.dependOn(&b.addRunArtifact(fixtures).step);
    const check = b.step("check", "Compile the tests, library and example without running them");
    check.dependOn(&tests.step);
    check.dependOn(&fixtures.step);
    check.dependOn(&library.step);
    const example = b.addExecutable(.{
        .name = "usage",
        .root_module = b.createModule(.{ .root_source_file = p.path("examples/usage.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "gantry", .module = module }} }),
    });
    const examples = b.step("examples", "Build and run the usage example");
    examples.dependOn(&b.addRunArtifact(example).step);
    test_step.dependOn(examples);
    check.dependOn(&example.step);
    b.getInstallStep().dependOn(&tests.step);
    b.getInstallStep().dependOn(&example.step);
    // The test doubles are shakedown's.
    const shakedown_package = b.dependency("shakedown", .{ .target = target, .optimize = optimize });
    const shakedown = shakedown_package.module("shakedown");
    module.addImport("shakedown", shakedown);
    fixtures.root_module.addImport("shakedown", shakedown);
    // The program, and its tests over the library as a consumer has it.
    const executable = program(package) orelse return;
    const program_tests = b.addTest(.{ .name = "gantry-program-tests", .filters = filters, .root_module = programModule(p, module, "src/program/tests.zig") orelse return });
    program_tests.root_module.addImport("shakedown", shakedown);
    test_step.dependOn(&b.addRunArtifact(program_tests).step);
    check.dependOn(&program_tests.step);
    check.dependOn(&executable.step);
    b.getInstallStep().dependOn(&b.addInstallArtifact(executable, .{}).step);
    // A project that depends on gantry by path, with no packages to
    // fetch: the build a consumer gets.
    tools.preflight.addConsumerCheck(b, p, .{ .package = "gantry", .program = p.path("ci/consumer.zig"), .modules = &.{"gantry"} });
    tools.preflight.addCi(b, p, .{
        .tests = test_step,
        // The nightly tier fuzzes the properties and runs the suite under
        // ThreadSanitizer.
        .hardened = .{ .fuzz_step = "test", .tsan_step = "test" },
        .bench = .{
            .programs = &.{
                .{ .name = "scan", .source = "bench/scan.zig" },
                .{ .name = "ops", .source = "bench/ops.zig" },
                // Writes the fixtures trials reads; times nothing.
                .{ .name = "fixtures", .source = "bench/fixtures.zig", .timed = false },
            },
            .imports = tools.preflight.Bench.importsFrom(benchImports),
            .target = target,
            .optimize = optimize,
        },
    });
}

/// gantry and aegis in the mode a benchmark builds in:
/// an imported module keeps its own mode, so a ReleaseFast benchmark over the
/// Debug module would time the Debug module. `b` is the development build.
fn benchImports(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) []const std.Build.Module.Import {
    const p = b.dependency("gantry", .{ .target = target, .optimize = optimize }).builder;
    const sweep = p.dependency("sweep", .{ .target = target, .optimize = optimize }).module("sweep");
    const aegis = p.dependency("aegis", .{ .target = target, .optimize = optimize }).module("aegis");
    const xenoglyph = p.dependency("xenoglyph", .{ .target = target, .optimize = optimize }).module("xenoglyph");
    const root = b.createModule(.{ .root_source_file = p.path("src/gantry.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "sweep", .module = sweep }, .{ .name = "aegis", .module = aegis }, .{ .name = "xenoglyph", .module = xenoglyph } } });
    return b.allocator.dupe(std.Build.Module.Import, &.{
        .{ .name = "gantry", .module = root },
        .{ .name = "aegis", .module = aegis },
    }) catch @panic("OOM");
}
