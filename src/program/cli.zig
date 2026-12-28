//! The command line.
const ensign = @import("ensign");
const gantry = @import("gantry");
const program_options = @import("program_options");

/// What a run writes on standard output.
pub const Format = enum {
    /// A line for each finding.
    text,
    /// A table of the findings.
    markdown,
    /// The graph and the findings.
    json,
    /// The findings, for code scanning.
    sarif,
    /// The graph as Graphviz draws it, the findings in red.
    dot,
    /// The same for Mermaid.
    mermaid,

    pub fn draws(f: Format) bool {
        return f == .dot or f == .mermaid;
    }
};

pub const Cli = struct {
    config: []const u8 = "gantry.toml",
    format: Format = .text,
    uri_prefix: []const u8 = "",
    around: []const []const u8 = &.{},
    steps: u32 = 1,
    depth: ?u32 = null,
    cluster: gantry.report.Cluster = .none,

    pub const spec: ensign.Spec(@This()) = .{
        .name = "gantry",
        .version = program_options.version,
        .about = "Check how a project's files depend on each other",
        .description = "Reads gantry.toml and every file under its directory that no .gitignore leaves out, " ++
            "and reports what breaks the rules there. " ++
            "Exits with 0 when nothing does or only warnings and notes were found, 1 for an error, " ++
            "and 2 when the check could not be made: a mistake in the command line or the configuration, or a file that cannot be read.",
        .options = .{
            .config = .{ .short = 'c', .value_name = "FILE", .hint = .file, .help = "The configuration, whose directory is the root of every path" },
            .format = .{ .short = 'f', .help = "What to write" },
            .uri_prefix = .{ .value_name = "PATH/", .help = "For sarif: where the root is in the repository" },
            .around = .{ .value_name = "PATTERN", .section = "Drawings", .help = "Draw only the files that match and their neighbours; can be given again" },
            .steps = .{ .value_name = "N", .section = "Drawings", .help = "How many imports away a neighbour may be" },
            .depth = .{ .value_name = "N", .section = "Drawings", .help = "Draw directories of this depth in place of files" },
            .cluster = .{ .section = "Drawings", .help = "Draw a box around each directory, or each layer of the first ordered rule" },
        },
        .requires = &.{.{ .option = .steps, .needs = &.{.around} }},
        .examples = &.{
            .{ .command = "gantry", .help = "Check the project gantry.toml is about." },
            .{ .command = "gantry --format sarif > gantry.sarif", .help = "Write the findings for code scanning." },
            .{ .command = "gantry --format mermaid --around 'src/store/**'", .help = "Draw what touches the store." },
        },
    };

    /// What is wrong with options that do not go together, or null.
    pub fn misuse(cli: Cli) ?[]const u8 {
        if (!cli.format.draws()) {
            if (cli.around.len > 0) return "--around is for a drawing: --format dot or mermaid";
            if (cli.depth != null) return "--depth is for a drawing: --format dot or mermaid";
            if (cli.cluster != .none) return "--cluster is for a drawing: --format dot or mermaid";
        }
        if (cli.uri_prefix.len > 0 and cli.format != .sarif) return "--uri-prefix is for --format sarif";
        if (cli.depth != null and cli.cluster == .layer) return "--cluster layer draws files, and --depth directories";
        return null;
    }
};
