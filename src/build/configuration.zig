//! Bounds validation around Zig 0.17's own serialized configuration types.
//! This is a version-specific adapter, not an external stable graph API.
const std = @import("std");
const C = std.Build.Configuration;
pub const LoadError = error{ MalformedConfiguration, ConfigurationBudget, OutOfMemory };

/// What `load` may take.
pub const Limits = struct {
    /// Words read of the configuration's entries. Null follows its size: 8 for each word it
    /// holds. `load` reads an entry once for each kind of entry it is taken as, and Zig's build
    /// writes one stretch of words as 6 kinds at most, the ones it keeps in one table to write
    /// equal entries once. So a build of any size loads, and lists laid over each other, whose
    /// reading grows with the square of their length, are refused.
    words: ?usize = null,

    const words_each = 8;
};

pub const LoadOptions = struct {
    limits: Limits = .{},
    /// Filled when `load` fails with `error.ConfigurationBudget`, and else left as it was.
    diagnostics: ?*LoadDiagnostics = null,
};

/// Why `load` refused a configuration as too much to read, for a caller to print: `{f}` completes
/// "the build's configuration takes".
pub const LoadDiagnostics = struct {
    /// The limit on words read.
    limit: usize = 0,
    /// Words read when the next entry would have passed it.
    read: usize = 0,
    /// Words the configuration holds.
    words: usize = 0,
    /// Steps the configuration holds.
    steps: usize = 0,
    /// The kinds of step that took the most of the words read, the most first.
    largest: [3]?StepKind = @splat(null),

    pub const StepKind = struct {
        tag: C.Step.Tag,
        /// Steps of the kind that were read.
        steps: usize,
        /// Words read for them. What several steps share counts for the first of them.
        words: usize,
    };

    pub fn format(d: LoadDiagnostics, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("more than {d} words to read (it holds {d}, in {d} step{s})", .{ d.limit, d.words, d.steps, if (d.steps == 1) "" else "s" });
        for (d.largest, 0..) |each, n| {
            const kind = each orelse break;
            try w.print("{s}{t} {d} step{s}, {d} words", .{ if (n == 0) "; most: " else "; ", kind.tag, kind.steps, if (kind.steps == 1) "" else "s", kind.words });
        }
    }
};
const RefKind = enum { module, imports, deps, package, path, target, query, environment, system_lib, c_file, c_files, rc_file, arg, config_value, strings };
const types = .{ C.Module, C.ImportTable, C.Deps, C.Package, C.LazyPath, C.ResolvedTarget, C.TargetQuery, C.EnvironMap, C.SystemLib, C.CSourceFile, C.CSourceFiles, C.RcSourceFile, C.Step.Run.Arg, C.Step.ConfigHeader.Value, struct { strings: C.Storage.LengthPrefixedList(C.String) } };
const Ref = struct { kind: RefKind, index: u32 };
/// The enums open to values they do not name that point nowhere. `Guard.value` refuses to compile
/// for any other it has no check for: such a value is an index or an offset, and one passed over
/// is read out of bounds by whoever follows it.
const pointless = .{
    // A size in units of 256 bytes.
    C.MaxRss,
    // The exponent of a power of two.
    C.Alignment,
    // A version's number.
    std.Target.Os.WindowsVersion,
};
const Guard = struct {
    a: std.mem.Allocator,
    /// What a decoded list is copied into, freed when the load ends: the guard reads each
    /// value out of the serialized words and keeps none of them.
    scratch: std.mem.Allocator,
    c: *const C,
    pending: std.ArrayList(Ref) = .empty,
    seen: std.AutoHashMapUnmanaged(u64, void) = .empty,
    depth: usize = 0,
    limit: usize,
    read: usize = 0,
    /// Where the string table's last zero is: a string that begins there or before it ends inside
    /// the table, and one after it does not.
    last_zero: ?usize,
    /// The kind of step being read, and what each kind has taken.
    under: ?C.Step.Tag = null,
    taken: std.EnumArray(C.Step.Tag, Taken) = .initFill(.{}),
    diagnostics: ?*LoadDiagnostics,

    const Taken = struct { steps: usize = 0, words: usize = 0 };

    /// The words the next entry reads, counted before they are.
    fn charge(g: *Guard, count: usize) error{ConfigurationBudget}!void {
        if (count > g.limit - g.read) return g.refused();
        g.read += count;
        if (g.under) |tag| g.taken.getPtr(tag).words += count;
    }
    fn refused(g: *Guard) error{ConfigurationBudget} {
        const d = g.diagnostics orelse return error.ConfigurationBudget;
        d.* = .{ .limit = g.limit, .read = g.read, .words = g.c.extra.len, .steps = g.c.steps.len };
        for (&d.largest) |*place| {
            var most: ?C.Step.Tag = null;
            for (std.enums.values(C.Step.Tag)) |tag| {
                if (g.taken.get(tag).words > if (most) |held| g.taken.get(held).words else 0) most = tag;
            }
            const tag = most orelse break;
            place.* = .{ .tag = tag, .steps = g.taken.get(tag).steps, .words = g.taken.get(tag).words };
            g.taken.getPtr(tag).words = 0;
        }
        return error.ConfigurationBudget;
    }
    fn span(g: *Guard, i: *usize, count: usize) LoadError![]const u32 {
        if (i.* > g.c.extra.len or count > g.c.extra.len - i.*) return error.MalformedConfiguration;
        try g.charge(count);
        const slice = g.c.extra[i.*..][0..count];
        i.* += count;
        return slice;
    }
    fn enqueue(g: *Guard, kind: RefKind, index: u32) LoadError!void {
        const key = (@as(u64, @backingInt(kind)) << 32) | index;
        const entry = try g.seen.getOrPut(g.a, key);
        if (!entry.found_existing) try g.pending.append(g.a, .{ .kind = kind, .index = index });
    }
    fn value(g: *Guard, comptime T: type, v: T) LoadError!void {
        if (T == C.Bytes) {
            if (v.index > g.c.string_bytes.len or v.len > g.c.string_bytes.len - v.index) return error.MalformedConfiguration;
            return;
        }
        if (T == C.String) {
            const last = g.last_zero orelse return error.MalformedConfiguration;
            if (@backingInt(v) > last) return error.MalformedConfiguration;
            return;
        }
        if (T == C.Step.Index) {
            if (@backingInt(v) >= g.c.steps.len) return error.MalformedConfiguration;
            return;
        }
        if (T == C.GeneratedFileIndex) {
            if (@backingInt(v) >= g.c.generated_files_len) return error.MalformedConfiguration;
            return;
        }
        if (T == C.StringList) return g.enqueue(.strings, @backingInt(v));
        // One of the directories it names, or the offset of a path's string.
        if (T == C.InstallDestDir) return if (std.enums.tagName(T, v) == null) g.value(C.String, @fromBackingInt(@backingInt(v)));
        if (T == C.OptionalString or T == C.OptionalStringList or T == C.OptionalGeneratedFileIndex or T == C.Package.OptionalIndex or T == C.LazyPath.OptionalIndex or T == C.ResolvedTarget.OptionalIndex or T == C.TargetQuery.OptionalIndex) {
            if (v.unwrap()) |some| try g.value(@TypeOf(some), some);
            return;
        }
        inline for (types, 0..) |S, kind| {
            if (S != types[types.len - 1] and T == S.Index) {
                if (T == C.Package.Index and v == .root) return;
                // The commonest values are named by the index itself.
                if (T == C.Step.ConfigHeader.Value.Index and std.enums.tagName(T, v) != null) return;
                return g.enqueue(@fromBackingInt(@intCast(kind)), @backingInt(v));
            }
        }
        switch (@typeInfo(T)) {
            .@"struct" => |info| {
                if (info.layout != .auto) inline for (info.field_names) |name| {
                    if (comptime std.mem.eql(u8, name, "_")) {
                        if (@field(v, name) != 0) return error.MalformedConfiguration;
                    }
                    try g.value(@TypeOf(@field(v, name)), @field(v, name));
                };
            },
            .@"enum" => |info| {
                if (comptime @hasDecl(T, "storage")) {
                    if (T.storage == .extended) {
                        const U = @typeInfo(@TypeOf(T.get)).@"fn".return_type.?;
                        var index: usize = @backingInt(v);
                        _ = try g.decode(U, &index);
                    }
                } else if (info.mode == .exhaustive) {
                    _ = std.enums.fromInt(T, @backingInt(v)) orelse return error.MalformedConfiguration;
                } else comptime {
                    for (pointless) |P| {
                        if (T == P) break;
                    } else @compileError("no check for the values of " ++ @typeName(T));
                }
            },
            .void, .bool, .int => {},
            else => @compileError("no check for the values of " ++ @typeName(T)),
        }
    }
    fn decode(g: *Guard, comptime T: type, i: *usize) LoadError!T {
        // Zig's entries nest two deep.
        if (g.depth >= 64) return error.MalformedConfiguration;
        g.depth += 1;
        defer g.depth -= 1;
        switch (@typeInfo(T)) {
            .@"struct" => |info| {
                // A field's storage reads the flags field its type names (`F.flags`) of the
                // struct it is in: Zig's configuration declares and writes the flags first, and
                // a field decoded before its flags would read them undefined.
                comptime for (info.field_types, 0..) |F, at| {
                    if (@typeInfo(F) != .@"struct" or !@hasDecl(F, "flags")) continue;
                    const flags_at = for (info.field_names, 0..) |name, n| {
                        if (std.mem.eql(u8, name, @tagName(F.flags))) break n;
                    } else @compileError(@typeName(T) ++ "." ++ info.field_names[at] ++ " reads flags it has no field for");
                    if (flags_at >= at) @compileError(@typeName(T) ++ "." ++ info.field_names[at] ++ " is decoded before the flags it reads");
                };
                var result: T = undefined;
                inline for (info.field_names, info.field_types) |name, F| @field(result, name) = try g.field(F, i, &result);
                return result;
            },
            .@"union" => |info| {
                const Tag = info.tag_type.?;
                // Read again, and counted, as the variant's own first word.
                if (i.* >= g.c.extra.len) return error.MalformedConfiguration;
                const raw = g.c.extra[i.*];
                // Only the tag is common across variants. Validate reserved
                // fields after decoding the selected variant's actual flags.
                const selected = std.enums.fromInt(Tag, @as(@Int(.unsigned, @bitSizeOf(Tag)), @truncate(raw))) orelse return error.MalformedConfiguration;
                return switch (selected) {
                    inline else => |tag| @unionInit(T, @tagName(tag), try g.decode(@FieldType(T, @tagName(tag)), i)),
                };
            },
            else => return error.MalformedConfiguration,
        }
    }
    fn field(g: *Guard, comptime T: type, i: *usize, parent: anytype) LoadError!T {
        const v: T = switch (@typeInfo(T)) {
            .void => {},
            .int => |info| switch (info.bits) {
                32 => (try g.span(i, 1))[0],
                64 => @bitCast((try g.span(i, 2))[0..2].*),
                else => @compileError("unsupported configuration integer"),
            },
            .@"enum" => |info| b: {
                const raw = (try g.span(i, 1))[0];
                if (raw > std.math.maxInt(info.tag_type)) return error.MalformedConfiguration;
                const backing: info.tag_type = @intCast(raw);
                break :b if (info.mode == .exhaustive) (std.enums.fromInt(T, backing) orelse return error.MalformedConfiguration) else @fromBackingInt(backing);
            },
            .@"struct" => |info| switch (info.layout) {
                .@"packed" => b: {
                    const words = try g.span(i, @sizeOf(T) / 4);
                    break :b @bitCast(if (@sizeOf(T) == 4) words[0] else words[0..2].*);
                },
                .@"extern" => b: {
                    const words = try g.span(i, @sizeOf(T) / 4);
                    break :b std.mem.bytesToValue(T, std.mem.sliceAsBytes(words));
                },
                .auto => if (T == std.Target.Cpu.Feature.Set) b: {
                    const words = try g.span(i, @sizeOf(T) / 4);
                    break :b std.mem.bytesToValue(T, std.mem.sliceAsBytes(words));
                } else try g.storage(T, i, parent),
            },
            else => @compileError("unsupported configuration field " ++ @typeName(T)),
        };
        try g.value(T, v);
        return v;
    }
    fn storage(g: *Guard, comptime T: type, i: *usize, parent: anytype) LoadError!T {
        switch (T.storage) {
            .flag_optional => return .{ .value = if (@field(@field(parent, @tagName(T.flags)), @tagName(T.flag))) try g.field(T.Value, i, parent) else null },
            .enum_optional => return .{ .value = if (@field(@field(parent, @tagName(T.flags)), @tagName(T.flag)) == T.tag) try g.field(T.Value, i, parent) else null },
            .flag_union => {
                const tag: T.Tag = @field(@field(parent, @tagName(T.flags)), @tagName(T.flag));
                return .{ .u = switch (tag) {
                    inline else => |t| @unionInit(T.Union, @tagName(t), try g.field(@FieldType(T.Union, @tagName(t)), i, parent)),
                } };
            },
            .length_prefixed_list, .flag_length_prefixed_list, .flag_list => {
                if (T.storage == .flag_length_prefixed_list and !@field(@field(parent, @tagName(T.flags)), @tagName(T.flag))) return .{ .slice = &.{} };
                const count: usize = if (T.storage == .flag_list) @field(@field(parent, @tagName(T.flags)), @tagName(T.flag)) else (try g.span(i, 1))[0];
                const words = try g.span(i, std.math.mul(usize, count, @sizeOf(T.Elem) / 4) catch return error.MalformedConfiguration);
                const per = @sizeOf(T.Elem) / 4;
                const slice = try g.scratch.alloc(T.Elem, count);
                for (slice, 0..) |*elem, n| {
                    elem.* = std.mem.bytesToValue(T.Elem, std.mem.sliceAsBytes(words[n * per ..][0..per]));
                    try g.value(T.Elem, elem.*);
                }
                return .{ .slice = slice };
            },
            .multi_list => {
                const count: usize = (try g.span(i, 1))[0];
                const names = @typeInfo(T.Elem).@"struct";
                const words = try g.span(i, std.math.mul(usize, count, names.field_names.len) catch return error.MalformedConfiguration);
                inline for (names.field_types, 0..) |F, n| for (words[n * count ..][0..count]) |raw| try g.value(F, @fromBackingInt(raw));
                var mal: std.MultiArrayList(T.Elem) = .empty;
                try mal.ensureTotalCapacity(g.scratch, count);
                for (0..count) |row| {
                    var elem: T.Elem = undefined;
                    inline for (names.field_names, names.field_types, 0..) |name, F, n| @field(elem, name) = @as(F, @fromBackingInt(words[n * count + row]));
                    mal.appendAssumeCapacity(elem);
                }
                return .{ .mal = mal };
            },
            .union_list => {
                if (!@field(@field(parent, @tagName(T.flags)), @tagName(T.flag))) return .{ .data = null, .len = 0 };
                const start = i.*;
                var count: usize = 0;
                while (true) {
                    const bits = count * @bitSizeOf(T.Meta);
                    const end = (bits + @bitSizeOf(T.Meta) + 31) / 32;
                    if (start > g.c.extra.len or end > g.c.extra.len - start) return error.MalformedConfiguration;
                    const raw = C.loadBits(u32, g.c.extra[start..][0..end], bits, T.MetaInt);
                    const tag = std.enums.fromInt(T.Tag, @as(@Int(.unsigned, @bitSizeOf(T.Tag)), @truncate(raw))) orelse return error.MalformedConfiguration;
                    _ = tag;
                    count += 1;
                    if (count > g.limit - g.read) return g.refused();
                    if (raw >> @bitSizeOf(T.Tag) != 0) break;
                }
                _ = try g.span(i, (count * @bitSizeOf(T.Meta) + 31) / 32);
                const words = try g.span(i, count);
                // The elements as a serialized list holds them: a pointer to the unions.
                const unions = try g.scratch.alloc(T.Union, count);
                for (words, unions, 0..) |raw, *each, n| {
                    const meta = C.loadBits(u32, g.c.extra[start..], n * @bitSizeOf(T.Meta), T.Meta);
                    switch (meta.tag) {
                        inline else => |tag| {
                            const payload: @FieldType(T.Union, @tagName(tag)) = @fromBackingInt(raw);
                            try g.value(@TypeOf(payload), payload);
                            each.* = @unionInit(T.Union, @tagName(tag), payload);
                        },
                    }
                }
                return .{ .data = unions.ptr, .len = count };
            },
            else => @compileError("unsupported configuration storage"),
        }
    }
    /// A step, and what it leads to that no step before it did.
    fn step(g: *Guard, s: C.Step) LoadError!void {
        const at = @backingInt(s.extended);
        if (at >= g.c.extra.len) return error.MalformedConfiguration;
        const tag = std.enums.fromInt(C.Step.Tag, @as(@Int(.unsigned, @bitSizeOf(C.Step.Tag)), @truncate(g.c.extra[at]))) orelse return error.MalformedConfiguration;
        g.under = tag;
        defer g.under = null;
        g.taken.getPtr(tag).steps += 1;
        try g.value(C.Step, s);
        try g.follow();
    }
    /// Every entry reached and not yet read.
    fn follow(g: *Guard) LoadError!void {
        while (g.pending.pop()) |ref| switch (ref.kind) {
            inline else => |kind| {
                var i: usize = ref.index;
                _ = try g.decode(types[@backingInt(kind)], &i);
            },
        };
    }
};

/// The configuration `bytes` holds, on `a`: every index of an entry and offset of a string that it
/// reaches from its steps, options and dependencies leads inside it. The bytes are not kept. One
/// that takes more words to read than `Limits.words` allows is `error.ConfigurationBudget`, and
/// `LoadOptions.diagnostics` says what took them.
pub fn load(a: std.mem.Allocator, bytes: []const u8, options: LoadOptions) LoadError!C {
    if (bytes.len < @sizeOf(C.Header)) return error.MalformedConfiguration;
    const header = std.mem.bytesToValue(C.Header, bytes[0..@sizeOf(C.Header)]);
    var expected: usize = @sizeOf(C.Header);
    inline for (.{ .{ header.string_bytes_len, u8 }, .{ header.steps_len, C.Step }, .{ header.path_deps_len, C.PathDep }, .{ header.unlazy_deps_len, C.String }, .{ header.system_integrations_len, C.SystemIntegration }, .{ header.available_options_len, C.AvailableOption }, .{ header.search_prefixes_len, C.String }, .{ header.extra_len, u32 } }) |part| {
        expected = std.math.add(usize, expected, std.math.mul(usize, part[0], @sizeOf(part[1])) catch return error.MalformedConfiguration) catch return error.MalformedConfiguration;
    }
    if (expected != bytes.len or header.steps_len == 0 or @backingInt(header.default_step) >= header.steps_len or @as(u32, @bitCast(header.flags)) > 1) return error.MalformedConfiguration;
    var reader = std.Io.Reader.fixed(bytes);
    const c = C.load(a, &reader) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.MalformedConfiguration;
    var copies = std.heap.ArenaAllocator.init(a);
    defer copies.deinit();
    var g: Guard = .{
        .a = a,
        .scratch = copies.allocator(),
        .c = &c,
        .limit = options.limits.words orelse (c.extra.len *| Limits.words_each),
        .last_zero = std.mem.findScalarLast(u8, c.string_bytes, 0),
        .diagnostics = options.diagnostics,
    };
    defer g.pending.deinit(a);
    defer g.seen.deinit(a);
    for (c.steps) |step| try g.step(step);
    for (c.path_deps) |dep| try g.value(C.PathDep, dep);
    for (c.unlazy_deps) |s| try g.value(C.String, s);
    for (c.search_prefixes) |s| try g.value(C.String, s);
    for (c.available_options) |opt| try g.value(C.AvailableOption, opt);
    for (c.system_integrations) |opt| try g.value(C.SystemIntegration, opt);
    try g.follow();
    return c;
}
