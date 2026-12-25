const std = @import("std");
const shakedown = @import("shakedown");
const build = @import("../build.zig");
const C = std.Build.Configuration;
const Header = std.zig.Server.Message.Header;

/// A configuration of one top-level step, as Zig 0.17's build writes it.
fn seed(a: std.mem.Allocator) ![]const u8 {
    var wip: C.Wip = .init(a);
    defer wip.deinit();
    const name = try wip.addString("test");
    const deps = try wip.addExtra(C.Deps, .{ .steps = .{ .slice = &.{} } });
    const extended = try wip.addExtraErased(C.Step.TopLevel, .{ .description = name });
    try wip.steps.append(a, .{ .name = name, .owner = .root, .deps = deps, .max_rss = .none, .extended = @fromBackingInt(extended) });
    var writer: std.Io.Writer.Allocating = .init(a);
    defer writer.deinit();
    wip.write(&writer.writer, .{ .default_step = @fromBackingInt(0), .generated_files_len = 0, .poisoned = false }) catch return error.OutOfMemory;
    return a.dupe(u8, writer.written());
}

/// The configuration `wip` holds, as Zig's build writes it: each entry of `extended` is a step's.
fn written(a: std.mem.Allocator, wip: *C.Wip, extended: []const u32) ![]const u8 {
    const name = try wip.addString("test");
    const deps = try wip.addExtra(C.Deps, .{ .steps = .{ .slice = &.{} } });
    for (extended) |each| try wip.steps.append(wip.gpa, .{ .name = name, .owner = .root, .deps = deps, .max_rss = .none, .extended = @fromBackingInt(each) });
    var writer: std.Io.Writer.Allocating = .init(a);
    try wip.write(&writer.writer, .{ .default_step = @fromBackingInt(0), .generated_files_len = 1, .poisoned = false });
    return writer.written();
}

fn allocate(gpa: std.mem.Allocator) !void {
    var no_resize = shakedown.alloc.NoResize.init(gpa);
    var arena = std.heap.ArenaAllocator.init(no_resize.allocator());
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try seed(a);
    const c = try build.load(a, bytes, .{});
    try std.testing.expectEqualStrings("test", c.steps[0].name.slice(&c));
}

test "build configuration bounds reserved bits and every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocate, .{});
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try seed(a);
    for (0..bytes.len) |length| try std.testing.expectError(error.MalformedConfiguration, build.load(a, bytes[0..length], .{}));
    var bad = try a.dupe(u8, bytes);
    const string_bytes_len = std.mem.bytesToValue(C.Header, bytes[0..@sizeOf(C.Header)]).string_bytes_len;
    const step = @sizeOf(C.Header) + string_bytes_len;
    // A compiler-produced string index cannot point outside the string table.
    @memset(bad[step..][0..4], 0xff);
    try std.testing.expectError(error.MalformedConfiguration, build.load(a, bad, .{}));
    @memcpy(bad, bytes);
    // TopLevel reserved flag bits must remain zero.
    bad[bad.len - 5] |= 0x80;
    try std.testing.expectError(error.MalformedConfiguration, build.load(a, bad, .{}));
}

/// A build of one config header step whose one value is at `index`, or is the string at `value`.
fn configHeader(a: std.mem.Allocator, index: C.Step.ConfigHeader.Value.Index, value: ?C.String) ![]const u8 {
    var wip: C.Wip = .init(a);
    const name = try wip.addString("NAME");
    const at = if (value) |string| try wip.addExtra(C.Step.ConfigHeader.Value, .{
        .flags = .{ .tag = .string, .small = 0 },
        .i64 = .{ .value = null },
        .u64 = .{ .value = null },
        .ident = .{ .value = null },
        .string = .{ .value = string },
    }) else index;
    const extended = try wip.addExtraErased(C.Step.ConfigHeader, .{
        .flags = .{ .template_file = false, .style = .blank, .input_size_limit = false, .include_guard = false },
        .template_file = .{ .value = null },
        .generated_dir = @fromBackingInt(0),
        .input_size_limit = .{ .value = null },
        .include_path = name,
        .include_guard = .{ .value = null },
        .values = .{ .slice = &.{.{ .key = name, .index = at }} },
    });
    return written(a, &wip, &.{extended});
}

test "a config header's value is one the configuration holds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]C.Step.ConfigHeader.Value.Index{ .int_0, .int_1, .bool_false, .bool_true, .undef, .defined }) |named| _ = try build.load(a, try configHeader(a, named, null), .{});
    const c = try build.load(a, try configHeader(a, .undef, @fromBackingInt(0)), .{});
    const pair = c.steps[0].extended.cast(&c, C.Step.ConfigHeader).?.values.slice[0];
    try std.testing.expectEqualStrings("NAME", pair.index.unpack(&c).string);
    try std.testing.expectError(error.MalformedConfiguration, build.load(a, try configHeader(a, @fromBackingInt(1 << 20), null), .{}));
    try std.testing.expectError(error.MalformedConfiguration, build.load(a, try configHeader(a, .undef, @fromBackingInt(1 << 20)), .{}));
}

/// A build of one step that installs a directory into `dest`, or into the path `sub_path`.
fn installDir(a: std.mem.Allocator, dest: C.InstallDestDir, sub_path: ?[]const u8) ![]const u8 {
    var wip: C.Wip = .init(a);
    const name = try wip.addString("share");
    const source = try wip.addExtraErased(C.LazyPath.SourcePath, .{ .owner = .root, .sub_path = name });
    const extended = try wip.addExtraErased(C.Step.InstallDir, .{
        .flags = .{ .dest_sub_path = false, .exclude_extensions = false, .include_extensions = false, .include_extensions_active = false, .blank_extensions = false },
        .source_dir = @fromBackingInt(source),
        .dest_dir = if (sub_path) |path| .initCustom(try wip.addString(path)) else dest,
        .dest_sub_path = .{ .value = null },
        .exclude_extensions = .{ .slice = &.{} },
        .include_extensions = .{ .slice = &.{} },
        .blank_extensions = .{ .slice = &.{} },
    });
    return written(a, &wip, &.{extended});
}

test "a directory to install into is a named one or a path the configuration holds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]C.InstallDestDir{ .none, .prefix, .lib, .bin, .header }) |named| _ = try build.load(a, try installDir(a, named, null), .{});
    const c = try build.load(a, try installDir(a, .none, "share/doc"), .{});
    try std.testing.expectEqualStrings("share/doc", c.steps[0].extended.cast(&c, C.Step.InstallDir).?.dest_dir.unpack().?.sub_path.slice(&c));
    try std.testing.expectError(error.MalformedConfiguration, build.load(a, try installDir(a, @fromBackingInt(1 << 20), null), .{}));
}

/// A build of `count` top-level steps, each depending on the `depth` steps from its own on.
fn wide(a: std.mem.Allocator, count: u32, depth: u32) ![]const u8 {
    var wip: C.Wip = .init(a);
    const name = try wip.addString("step");
    const dependencies = try a.alloc(C.Step.Index, depth);
    for (0..count) |at| {
        for (dependencies, at..) |*each, step| each.* = @fromBackingInt(@intCast(step % count));
        const deps = try wip.addDeduped(C.Deps, .{ .steps = .{ .slice = dependencies } });
        const extended = try wip.addExtraErased(C.Step.TopLevel, .{ .description = name });
        try wip.steps.append(a, .{ .name = name, .owner = .root, .deps = deps, .max_rss = .none, .extended = @fromBackingInt(extended) });
    }
    var writer: std.Io.Writer.Allocating = .init(a);
    try wip.write(&writer.writer, .{ .default_step = @fromBackingInt(0), .generated_files_len = 0, .poisoned = false });
    return writer.written();
}

/// A build of `count` steps whose dependencies are lists laid over each other: the list of each
/// step begins one word after the one before it and ends where that one does, so what is read
/// grows with the square of what is held.
fn overlaid(a: std.mem.Allocator, count: u32) ![]const u8 {
    var wip: C.Wip = .init(a);
    const name = try wip.addString("step");
    const extended = try wip.addExtraErased(C.Step.TopLevel, .{ .description = name });
    const lists: u32 = @intCast(wip.extra.items.len);
    for (0..count) |at| {
        // The length of its own list, and a dependency on the step of that number in those before.
        try wip.extra.append(a, @intCast(count - 1 - at));
        try wip.steps.append(a, .{ .name = name, .owner = .root, .deps = @fromBackingInt(@intCast(lists + at)), .max_rss = .none, .extended = @fromBackingInt(extended) });
    }
    var writer: std.Io.Writer.Allocating = .init(a);
    try wip.write(&writer.writer, .{ .default_step = @fromBackingInt(0), .generated_files_len = 0, .poisoned = false });
    return writer.written();
}

test "a build of more than a million words loads, each of them read once" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try wide(a, 2000, 600);
    const c = try build.load(a, bytes, .{});
    try std.testing.expect(c.extra.len > 1_000_000);
    try std.testing.expectEqual(1999, @backingInt(c.steps[1999].deps.slice(&c)[0]));
    // One word fewer than it holds is refused, so none was read twice.
    _ = try build.load(a, bytes, .{ .limits = .{ .words = c.extra.len } });
    try std.testing.expectError(error.ConfigurationBudget, build.load(a, bytes, .{ .limits = .{ .words = c.extra.len - 1 } }));
}

test "lists laid over each other are refused once they cost 8 times what the configuration holds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]u32{ 100, 1000, 10_000 }) |count| {
        const bytes = try overlaid(a, count);
        var said: build.LoadDiagnostics = .{};
        try std.testing.expectError(error.ConfigurationBudget, build.load(a, bytes, .{ .diagnostics = &said }));
        try std.testing.expectEqual(count + 2, said.words);
        try std.testing.expectEqual(count, said.steps);
        try std.testing.expectEqual(8 * said.words, said.limit);
        try std.testing.expect(said.read <= said.limit);
        const most = said.largest[0].?;
        try std.testing.expectEqual(.top_level, most.tag);
        try std.testing.expectEqual(said.read, most.words);
        try std.testing.expectEqual(null, said.largest[1]);
    }
    // They are lists of steps the build has: a caller who allows what they cost has them.
    _ = try build.load(a, try overlaid(a, 100), .{ .limits = .{ .words = 100 * 100 } });
}

test "a refusal names the kinds of step that took the most words, the most first" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var wip: C.Wip = .init(a);
    const name = try wip.addString("step");
    const fail = try wip.addExtraErased(C.Step.Fail, .{ .msg = name });
    const top = try wip.addExtraErased(C.Step.TopLevel, .{ .description = name });
    const bytes = try written(a, &wip, &.{ top, fail, fail, top, top });
    var said: build.LoadDiagnostics = .{};
    // The step dependencies' one word and four steps of two words.
    try std.testing.expectError(error.ConfigurationBudget, build.load(a, bytes, .{ .limits = .{ .words = 9 }, .diagnostics = &said }));
    try std.testing.expectEqualDeep(build.LoadDiagnostics{ .limit = 9, .read = 9, .words = 5, .steps = 5, .largest = .{
        .{ .tag = .top_level, .steps = 3, .words = 5 },
        .{ .tag = .fail, .steps = 2, .words = 4 },
        null,
    } }, said);
    try std.testing.expectFmt("more than 9 words to read (it holds 5, in 5 steps); most: top_level 3 steps, 5 words; fail 2 steps, 4 words", "{f}", .{said});
    // Nothing read: there is no kind to name.
    try std.testing.expectError(error.ConfigurationBudget, build.load(a, bytes, .{ .limits = .{ .words = 0 }, .diagnostics = &said }));
    try std.testing.expectFmt("more than 0 words to read (it holds 5, in 5 steps)", "{f}", .{said});
    // Any other failure leaves the diagnostics as they were.
    const before = said;
    try std.testing.expectError(error.MalformedConfiguration, build.load(a, "bad", .{ .diagnostics = &said }));
    try std.testing.expectEqualDeep(before, said);
}

test "a string ends inside the string table, however long it is and whatever follows the last one" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const long = try a.alloc(u8, 100_000);
    @memset(long, 'a');
    var wip: C.Wip = .init(a);
    const name = try wip.addString(long);
    const extended = try wip.addExtraErased(C.Step.TopLevel, .{ .description = name });
    _ = try written(a, &wip, &.{extended});
    // Bytes the build holds are not ended by a zero.
    const bytes = try wip.addBytes("tail");
    const c = try build.load(a, try written(a, &wip, &.{}), .{});
    try std.testing.expectEqualStrings(long, c.steps[0].extended.cast(&c, C.Step.TopLevel).?.description.slice(&c));
    wip.steps.items[0].name = @fromBackingInt(bytes.index - 1);
    _ = try build.load(a, try written(a, &wip, &.{}), .{});
    wip.steps.items[0].name = @fromBackingInt(bytes.index);
    try std.testing.expectError(error.MalformedConfiguration, build.load(a, try written(a, &wip, &.{}), .{}));
}

test "a build of more than a million generated files loads" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try a.dupe(u8, try seed(a));
    std.mem.writeInt(u32, bytes[@offsetOf(C.Header, "generated_files_len")..][0..4], 1_000_001, @import("builtin").target.cpu.arch.endian());
    try std.testing.expectEqual(1_000_001, (try build.load(a, bytes, .{})).generated_files_len);
}

fn frame(out: *std.Io.Writer, tag: std.zig.Server.Message.Tag, body: []const u8) !void {
    try out.writeStruct(Header{ .tag = tag, .bytes_len = @intCast(body.len) }, .little);
    try out.writeAll(body);
}

fn handshake(out: *std.Io.Writer) !void {
    var body: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer body.deinit();
    try body.writer.writeStruct(std.zig.Server.Message.Handshake{ .version = std.zig.Server.build_system_version, .flags = .{ .file_system_watch_supported = false } }, .little);
    try frame(out, .bsp_handshake, body.written());
}

test "a build's protocol output names its configuration after a handshake, and nothing else passes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var good: std.Io.Writer.Allocating = .init(a);
    try handshake(&good.writer);
    try frame(&good.writer, .bsp_configuration, "/cache/c/configuration");
    var reader: std.Io.Reader = .fixed(good.written());
    try std.testing.expectEqualStrings("/cache/c/configuration", try build.notification(a, &reader));
    var failed: std.Io.Writer.Allocating = .init(a);
    try handshake(&failed.writer);
    try frame(&failed.writer, .bsp_configuration_failed, "");
    reader = .fixed(failed.written());
    try std.testing.expectError(error.BuildConfigurationFailed, build.notification(a, &reader));
    var unshaken: std.Io.Writer.Allocating = .init(a);
    try frame(&unshaken.writer, .bsp_configuration, "/cache/c/configuration");
    reader = .fixed(unshaken.written());
    try std.testing.expectError(error.MalformedConfigurationPath, build.notification(a, &reader));
    var silent: std.Io.Writer.Allocating = .init(a);
    try handshake(&silent.writer);
    reader = .fixed(silent.written());
    try std.testing.expectError(error.MissingBuildConfiguration, build.notification(a, &reader));
}

test "a frame longer than the reader's buffer is read all the same" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const long: [300]u8 = @splat('c');
    const errors: [8192]u8 = @splat(0);
    var buffer: [64]u8 = undefined;
    for ([_]usize{ 0, 1, buffer.len }) |capacity| {
        var good: std.Io.Writer.Allocating = .init(a);
        try handshake(&good.writer);
        try frame(&good.writer, .bsp_configuration, &long);
        var whole: std.Io.Reader = .fixed(good.written());
        var reader = whole.limited(.unlimited, buffer[0..capacity]);
        try std.testing.expectEqualStrings(&long, try build.notification(a, &reader.interface));
        var failed: std.Io.Writer.Allocating = .init(a);
        try handshake(&failed.writer);
        try frame(&failed.writer, .bsp_configuration_failed, &errors);
        whole = .fixed(failed.written());
        reader = whole.limited(.unlimited, buffer[0..capacity]);
        try std.testing.expectError(error.BuildConfigurationFailed, build.notification(a, &reader.interface));
    }
}

fn notify(gpa: std.mem.Allocator, output: []const u8, want: anyerror) !void {
    var reader: std.Io.Reader = .fixed(output);
    if (build.notification(gpa, &reader)) |path| {
        gpa.free(path);
        return error.TestExpectedError;
    } else |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        try std.testing.expectEqual(want, err);
    }
}

test "a configuration path is released when what follows it fails" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var twice: std.Io.Writer.Allocating = .init(arena.allocator());
    try handshake(&twice.writer);
    try frame(&twice.writer, .bsp_configuration, "/cache/c/configuration");
    try frame(&twice.writer, .bsp_configuration, "/cache/c/configuration");
    try std.testing.checkAllAllocationFailures(std.testing.allocator, notify, .{ twice.written(), error.MalformedConfigurationPath });
    var zero: std.Io.Writer.Allocating = .init(arena.allocator());
    try handshake(&zero.writer);
    try frame(&zero.writer, .bsp_configuration, "/cache\x00c");
    try std.testing.checkAllAllocationFailures(std.testing.allocator, notify, .{ zero.written(), error.MalformedConfigurationPath });
}

test "build protocol distinguishes compiler messages and rejects truncated unknown version and oversized frames" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var bytes: std.Io.Writer.Allocating = .init(arena.allocator());
    try bytes.writer.writeStruct(Header{ .tag = .bsp_handshake, .bytes_len = 8 }, .little);
    try bytes.writer.writeStruct(std.zig.Server.Message.Handshake{ .version = 1, .flags = .{ .file_system_watch_supported = false } }, .little);
    try bytes.writer.writeStruct(Header{ .tag = .bsp_configuration, .bytes_len = 4 }, .little);
    try bytes.writer.writeAll("path");
    var reader = std.Io.Reader.fixed(bytes.written());
    try std.testing.expectEqualStrings("path", try build.notification(arena.allocator(), &reader));
    for (0..bytes.written().len) |length| {
        reader = std.Io.Reader.fixed(bytes.written()[0..length]);
        if (build.notification(arena.allocator(), &reader)) |_| return error.AcceptedTruncation else |_| {}
    }
    var bad = try arena.allocator().dupe(u8, bytes.written());
    bad[8] = 2;
    reader = std.Io.Reader.fixed(bad);
    try std.testing.expectError(error.UnsupportedBuildProtocol, build.notification(arena.allocator(), &reader));
    bad[8] = 1;
    bad[0..4].* = .{ 0, 0, 0, 0 };
    reader = std.Io.Reader.fixed(bad);
    try std.testing.expectError(error.UnexpectedBuildProtocolMessage, build.notification(arena.allocator(), &reader));
    bad[4..8].* = .{ 0xff, 0xff, 0xff, 0xff };
    reader = std.Io.Reader.fixed(bad);
    try std.testing.expectError(error.ProtocolFrameTooLong, build.notification(arena.allocator(), &reader));
    try std.testing.expectError(error.MalformedConfiguration, build.load(arena.allocator(), "bad", .{}));
}

test "a module of the checked package reached through a second package is named as the repository's" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("src/root.zig", try build.packagePath(a, "/work/pkg/.zig-cache/bay/../..", "/work/pkg", "src/root.zig"));
    try std.testing.expectEqualStrings("src/root.zig", try build.packagePath(a, "/work/pkg", "/work/pkg/.zig-cache/bay/../..", "src/root.zig"));
    try std.testing.expectEqualStrings("/work/zig-pkg/dep/src/root.zig", try build.packagePath(a, "/work/pkg", "/work/zig-pkg/dep", "src/root.zig"));
}

test "bounded protocol and configuration fuzzer" {
    try shakedown.check(std.testing.allocator, {}, struct {
        fn one(_: void, case: *shakedown.Case) !void {
            const s = case.source;
            const a = case.gpa;
            var bytes: [256]u8 = undefined;
            const input = bytes[0..shakedown.gen.intRange(s, usize, 0, bytes.len)];
            s.bytes(input);
            var reader = std.Io.Reader.fixed(input);
            _ = build.notification(a, &reader) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => {},
            };
            const seeded = try seed(a);
            const mutated = try a.dupe(u8, seeded);
            const position = shakedown.gen.intRange(s, usize, 0, mutated.len - 1);
            mutated[position] = shakedown.gen.int(s, u8);
            _ = build.load(a, mutated, .{}) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => {},
            };
        }
    }.one, .{});
}

test "the protocol reader takes the shortest inputs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "", "seed", "\x00\xff" }) |input| {
        var reader = std.Io.Reader.fixed(input);
        _ = build.notification(arena.allocator(), &reader) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => {},
        };
    }
}
