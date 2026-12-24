//! model-hoarder: the command line. `add` writes a download script for
//! repositories on Hugging Face, pinned to commits, with checksums;
//! `candidates` and `benchmarks` list models.dev's open-weight models;
//! `variants` lists their quantized versions on Hugging Face.

const std = @import("std");
const Io = std.Io;
const build_options = @import("build_options");
const spec = @import("spec");
const hub = @import("hub");
const script = @import("script");
const toml = @import("toml");
const catalog = @import("catalog");
const variants = @import("variants");
const pick = @import("pick");
const cache = @import("cache");

const usage =
    \\usage: model-hoarder add [--progress meter|quiet] [--parallel N]
    \\                         [--endpoint URL] [--token-file FILE]
    \\                         [--max-age HOURS] REPO...
    \\       model-hoarder pick (--memory BAND | --resident BAND)
    \\                          (--popular N | --best N)
    \\                          [--one-per-lab | --top-labs L]
    \\                          [--since DATE] [--before DATE] [--exclude LAB/MODEL]...
    \\                          [--takes MEDIA] [--outputs MEDIA]
    \\                          [--models-dev DIR] [--variant VARIANT] [--budget SIZE]
    \\                          [SCRIPT-OPTION...]
    \\       model-hoarder batch FILE [--variant VARIANT] [--budget SIZE] [SCRIPT-OPTION...]
    \\       model-hoarder candidates [--models-dev DIR] [--since DATE]
    \\       model-hoarder benchmarks [--models-dev DIR] [--since DATE]
    \\       model-hoarder variants [--list FILE] [--uploaders LIST] [--ram SIZE]
    \\                              [--endpoint URL] [--token-file FILE]
    \\                              [--max-age HOURS] [REPO...]
    \\       model-hoarder --help | --version
    \\
    \\SIZE is a number and GB or TB, as 12GB. BAND is [MIN..]MAX, as 12GB or
    \\32GB..128GB. SCRIPT-OPTION is one of add's options.
    \\REPO is OWNER/NAME[@REVISION][:PATTERN,...].
    \\See docs/cli.md in model-hoarder's source.
    \\
;

const default_endpoint = "https://huggingface.co";
/// The largest file outside Git LFS hashed here; the Hub keeps larger files in LFS.
const max_small_file = 64 << 20;
/// The most bytes of such files hashed for one repository, as each is
/// downloaded to be; a model's configs and tokenizer take a few MB.
const max_small_total = 256 << 20;
/// The most such files hashed for one repository, each its own request,
/// so a hostile listing can't prolong a run without end; a model has a few
/// dozen.
const max_small_files = 1000;
/// The longest URL glob the script may pass curl for one repository: Linux
/// refuses an argument over 128 KiB (`MAX_ARG_STRLEN`), and this leaves room
/// for a selection's label.
const max_glob_bytes = 120_000;

/// Options of `candidates` and `benchmarks`, which read models.dev.
const CatalogOptions = struct {
    models_dev: []const u8 = "vendor/models.dev",
    /// `YYYY-MM-DD` or `YYYY-MM`: only models released on or after it.
    since: ?[]const u8 = null,
};

/// Options of `variants`.
const VariantsOptions = struct {
    list: ?[]const u8 = null,
    endpoint: []const u8 = default_endpoint,
    token_file: ?[]const u8 = null,
    /// Seconds a cached answer not about a commit stays fresh.
    max_age: i64 = default_max_age,
    /// Asked besides each base's own owner.
    uploaders: []const []const u8 = &variants.default_uploaders,
    /// Usable RAM in bytes, for `fits`; batch 1's machine has 12 GB.
    ram: u64 = 12_000_000_000,
    repos: []const []const u8 = &.{},
};

/// The most uploaders `--uploaders` may name.
const max_uploaders = 32;

/// A `pick` line: which models, by its rule, and from where.
const PickOptions = struct {
    rule: pick.Rule,
    models_dev: []const u8 = "vendor/models.dev",
    /// `YYYY-MM-DD` or `YYYY-MM`: only models released on or after `since`
    /// and before `before` may be picked.
    since: ?[]const u8 = null,
    before: ?[]const u8 = null,
    /// `LAB/MODEL`s never picked.
    exclude: []const []const u8 = &.{},
    /// Media a model must take, and output, to be picked; any if empty.
    takes: catalog.Media = .empty,
    outputs: catalog.Media = .empty,
};

/// A command that writes a script: its own options and those it shares.
fn WithShared(comptime T: type) type {
    return struct { own: T, shared: Shared };
}

const Command = union(enum) {
    help,
    version,
    add: WithShared([]const []const u8),
    candidates: CatalogOptions,
    benchmarks: CatalogOptions,
    variants: VariantsOptions,
    pick: WithShared(PickOptions),
    /// The batch file's path.
    batch: WithShared([]const u8),
};

const Verb = enum { add, candidates, benchmarks, variants, pick, batch };

const PickFlag = enum { @"--memory", @"--resident", @"--popular", @"--best", @"--one-per-lab", @"--top-labs", @"--since", @"--before", @"--exclude", @"--models-dev", @"--takes", @"--outputs" };

/// Options `pick`, `add`, and `batch` share; `--variant` and `--budget`
/// aren't `add`'s.
const SharedFlag = enum { @"--progress", @"--parallel", @"--endpoint", @"--token-file", @"--max-age", @"--variant", @"--budget" };

/// Whether `text` is plain decimal digits, with a `.` and more digits if
/// `fraction`, as `std.fmt`'s parsers also take signs, `_`, exponents, hex,
/// and `inf`.
fn isDecimal(text: []const u8, fraction: enum { whole, fraction }) bool {
    const point = std.mem.indexOfScalar(u8, text, '.');
    if (point != null and fraction == .whole) return false;
    const whole = text[0 .. point orelse text.len];
    const part = if (point) |p| text[p + 1 ..] else "0";
    if (whole.len == 0 or part.len == 0) return false;
    for (whole) |c| if (!std.ascii.isDigit(c)) return false;
    for (part) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// A rule's count, 1 to `pick.max_count`.
fn count(value: []const u8) ParseError!usize {
    if (!isDecimal(value, .whole)) return error.InvalidCount;
    const n = std.fmt.parseInt(usize, value, 10) catch return error.InvalidCount;
    if (n < 1 or n > pick.max_count) return error.InvalidCount;
    return n;
}

/// The most models `--exclude` may name.
const max_excluded = 256;

/// Parses a shared option's value into `shared`.
fn parseShared(shared: *Shared, flag: SharedFlag, value: []const u8) ParseError!void {
    switch (flag) {
        .@"--progress" => shared.progress = std.meta.stringToEnum(script.Progress, value) orelse return error.InvalidProgress,
        .@"--parallel" => {
            if (!isDecimal(value, .whole)) return error.InvalidParallel;
            shared.parallel = std.fmt.parseInt(u16, value, 10) catch return error.InvalidParallel;
            if (shared.parallel < 1 or shared.parallel > script.max_parallel) return error.InvalidParallel;
        },
        .@"--endpoint" => {
            if (!script.isEndpoint(value)) return error.InvalidEndpoint;
            shared.endpoint = value;
        },
        .@"--token-file" => shared.token_file = value,
        .@"--max-age" => shared.max_age = try maxAge(value),
        .@"--budget" => shared.budget = try parseSize(value, error.InvalidBudget),
        .@"--variant" => shared.variant = pick.Kind.parse(value) orelse return error.InvalidVariant,
    }
}

/// `pick`'s options, and those it shares, into `shared`.
fn parsePick(arena: std.mem.Allocator, args: []const []const u8, shared: *Shared, culprit: *?[]const u8) ParseError!PickOptions {
    var options: PickOptions = .{ .rule = .{ .hi = 0, .by = .popular, .count = 0 } };
    var band: ?[]const u8 = null;
    var by: ?pick.By = null;
    var seen: std.EnumSet(PickFlag) = .empty;
    var seen_shared: std.EnumSet(SharedFlag) = .empty;
    var exclude: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        culprit.* = args[i];
        if (std.meta.stringToEnum(SharedFlag, args[i])) |flag| {
            if (seen_shared.contains(flag)) return error.RepeatedOption;
            seen_shared.insert(flag);
            i += 1;
            if (i == args.len) return error.MissingValue;
            culprit.* = args[i];
            try parseShared(shared, flag, args[i]);
            continue;
        }
        const flag = std.meta.stringToEnum(PickFlag, args[i]) orelse
            return if (std.mem.startsWith(u8, args[i], "-")) error.UnknownOption else error.ExtraArgument;
        if (seen.contains(flag) and flag != .@"--exclude") return error.RepeatedOption;
        seen.insert(flag);
        if (flag == .@"--one-per-lab") {
            if (options.rule.labs != .any) return error.InvalidLabs;
            options.rule.labs = .one_per_lab;
            continue;
        }
        i += 1;
        if (i == args.len) return error.MissingValue;
        const value = args[i];
        culprit.* = value;
        switch (flag) {
            .@"--memory", .@"--resident" => {
                if (band != null) return error.InvalidBand;
                band = value;
                options.rule.hold = if (flag == .@"--resident") .resident else .whole;
                const dots = std.mem.indexOf(u8, value, "..");
                options.rule.lo = if (dots) |d| try parseSize(value[0..d], error.InvalidBand) else 0;
                options.rule.hi = try parseSize(if (dots) |d| value[d + 2 ..] else value, error.InvalidBand);
                if (options.rule.lo >= options.rule.hi) return error.InvalidBand;
            },
            .@"--popular", .@"--best" => {
                if (by != null) return error.InvalidRanking;
                by = if (flag == .@"--popular") .popular else .best;
                options.rule.by = by.?;
                options.rule.count = try count(value);
            },
            .@"--top-labs" => {
                if (options.rule.labs != .any) return error.InvalidLabs;
                options.rule.labs = .{ .top_labs = try count(value) };
            },
            .@"--one-per-lab" => unreachable,
            .@"--models-dev" => options.models_dev = value,
            .@"--since" => {
                if (!catalog.isDate(value)) return error.InvalidDate;
                options.since = value;
            },
            .@"--before" => {
                if (!catalog.isDate(value)) return error.InvalidDate;
                options.before = value;
            },
            .@"--takes" => options.takes = catalog.parseMedia(value) orelse return error.InvalidMedia,
            .@"--outputs" => options.outputs = catalog.parseMedia(value) orelse return error.InvalidMedia,
            .@"--exclude" => {
                const slash = std.mem.indexOfScalar(u8, value, '/') orelse return error.InvalidExclude;
                if (!catalog.isId(value[0..slash]) or !catalog.isId(value[slash + 1 ..])) return error.InvalidExclude;
                if (exclude.items.len == max_excluded) return error.InvalidExclude;
                try exclude.append(arena, value);
            },
        }
    }
    culprit.* = null;
    if (band == null) return error.InvalidBand;
    if (by == null) return error.InvalidRanking;
    // Without `--variant`, MLX 4-bit whole, and GGUF Q4_K_M resident.
    options.rule.variant = if (options.rule.hold == .resident) .gguf_q4_k_m else .mlx_4bit;
    if (shared.variant) |v| {
        if (options.rule.hold == .resident and !v.isGguf()) return error.InvalidVariant;
        options.rule.variant = v;
    }
    options.exclude = exclude.items;
    return options;
}

/// `add`'s REPO arguments, and its options into `shared`.
fn parseAdd(arena: std.mem.Allocator, args: []const []const u8, shared: *Shared, culprit: *?[]const u8) ParseError![]const []const u8 {
    var seen: std.EnumSet(SharedFlag) = .empty;
    var specs: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        culprit.* = arg;
        if (arg.len < 2 or arg[0] != '-') {
            try specs.append(arena, arg);
            continue;
        }
        const flag = std.meta.stringToEnum(SharedFlag, arg) orelse return error.UnknownOption;
        if (flag == .@"--budget" or flag == .@"--variant") return error.UnknownOption;
        if (seen.contains(flag)) return error.RepeatedOption;
        seen.insert(flag);
        i += 1;
        if (i == args.len) return error.MissingValue;
        culprit.* = args[i];
        try parseShared(shared, flag, args[i]);
    }
    culprit.* = null;
    if (specs.items.len == 0) return error.NoRepos;
    return specs.items;
}

/// `batch FILE` and its shared options.
fn parseBatch(args: []const []const u8, shared: *Shared, culprit: *?[]const u8) ParseError![]const u8 {
    var seen: std.EnumSet(SharedFlag) = .empty;
    var file: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        culprit.* = arg;
        if (arg.len < 2 or arg[0] != '-') {
            if (file != null) return error.ExtraArgument;
            file = arg;
            continue;
        }
        const flag = std.meta.stringToEnum(SharedFlag, arg) orelse return error.UnknownOption;
        if (seen.contains(flag)) return error.RepeatedOption;
        seen.insert(flag);
        i += 1;
        if (i == args.len) return error.MissingValue;
        culprit.* = args[i];
        try parseShared(shared, flag, args[i]);
    }
    culprit.* = null;
    return file orelse error.NoBatch;
}

/// One batch line's command, without `model-hoarder`; the options lines
/// share belong to the batch, so they're refused.
fn parseJob(arena: std.mem.Allocator, words: []const []const u8, culprit: *?[]const u8) ParseError!Job {
    for (words[1..]) |w| if (std.meta.stringToEnum(SharedFlag, w) != null) {
        culprit.* = w;
        return error.BatchOption;
    };
    culprit.* = words[0];
    var ignored: Shared = .{};
    return switch (std.meta.stringToEnum(Verb, words[0]) orelse return error.NotInBatch) {
        .pick => .{ .pick = try parsePick(arena, words[1..], &ignored, culprit) },
        .add => .{ .add = try parseAdd(arena, words[1..], &ignored, culprit) },
        else => error.NotInBatch,
    };
}

/// The longest batch file read.
const max_batch_bytes = 64 << 10;
// A batch file too large is reported with TOML's limit; they're one size.
comptime {
    std.debug.assert(max_batch_bytes == toml.max_bytes);
}
/// The most words on a batch line.
const max_batch_words = 256;

/// Reads a batch file: a `pick` or `add` command a line, without
/// `model-hoarder`; blank lines and `#` comments skipped. Null after
/// reporting a malformed line.
fn readBatch(io: Io, arena: std.mem.Allocator, path: []const u8, stderr: *Io.Writer) !?struct { jobs: []Job, commands: []const []const u8 } {
    const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(max_batch_bytes)) catch |err| {
        try stderr.print("model-hoarder: can't read {f}: {s}\n", .{ Escaped{ .text = path }, failureMessage(err) });
        return null;
    };
    var jobs: std.ArrayList(Job) = .empty;
    var commands: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |raw| {
        n += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        var words: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeAny(u8, line, " \t");
        while (it.next()) |word| {
            try words.append(arena, word);
        }
        var culprit: ?[]const u8 = null;
        const job = (if (words.items.len > max_batch_words) error.TooManyWords else parseJob(arena, words.items, &culprit)) catch |err| {
            try stderr.print("model-hoarder: {f}, line {d}: {s}", .{ Escaped{ .text = path }, n, usageMessage(err) });
            if (culprit) |c| try stderr.print(": {f}", .{Escaped{ .text = c }});
            try stderr.writeByte('\n');
            return null;
        };
        try jobs.append(arena, job);
        try commands.append(arena, line);
    }
    return .{ .jobs = jobs.items, .commands = commands.items };
}

/// How long a cached answer not about a commit stays fresh: a day, so
/// re-running while adjusting costs no requests, and a periodic run is fresh.
const default_max_age = 24 * 3600;

/// `--max-age HOURS`, 0 or more, in seconds.
fn maxAge(value: []const u8) ParseError!i64 {
    if (!isDecimal(value, .fraction)) return error.InvalidMaxAge;
    const hours = std.fmt.parseFloat(f64, value) catch return error.InvalidMaxAge;
    if (!(hours >= 0 and hours <= 1_000_000)) return error.InvalidMaxAge;
    return @intFromFloat(hours * 3600);
}

/// The cache at `$XDG_CACHE_HOME/model-hoarder`, else
/// `~/.cache/model-hoarder`; none if neither can be opened, which costs
/// requests, not correctness.
fn openCache(io: Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, max_age: i64) ?cache.Cache {
    const base = environ.get("XDG_CACHE_HOME") orelse
        (std.fs.path.join(arena, &.{ environ.get("HOME") orelse return null, ".cache" }) catch return null);
    const path = std.fs.path.join(arena, &.{ base, "model-hoarder" }) catch return null;
    return cache.Cache.open(io, path, max_age) catch null;
}

/// Whether a release date is on or after `since` and before `before`, each
/// `YYYY-MM-DD` or `YYYY-MM`; as text, `2026-07` sorts before every day of
/// July, so `--before 2026-07` ends with June.
fn inWindow(date: []const u8, since: ?[]const u8, before: ?[]const u8) bool {
    if (since) |s| if (std.mem.order(u8, date, s) == .lt) return false;
    if (before) |b| if (std.mem.order(u8, date, b) != .lt) return false;
    return true;
}

/// A size with its unit, `12.5GB` or `5TB`, in bytes: a positive decimal, at
/// most a million of the unit, so a value says what it means wherever it
/// appears, a batch file included.
fn parseSize(value: []const u8, invalid: ParseError) ParseError!u64 {
    if (value.len < 3) return invalid;
    const unit: f64 = if (std.mem.endsWith(u8, value, "GB")) 1e9 else if (std.mem.endsWith(u8, value, "TB")) 1e12 else return invalid;
    if (!isDecimal(value[0 .. value.len - 2], .fraction)) return invalid;
    const n = std.fmt.parseFloat(f64, value[0 .. value.len - 2]) catch return invalid;
    if (!(n > 0 and n <= 1_000_000)) return invalid;
    return @intFromFloat(n * unit);
}

const VariantsFlag = enum { @"--list", @"--uploaders", @"--ram", @"--endpoint", @"--token-file", @"--max-age" };

fn parseVariants(arena: std.mem.Allocator, args: []const []const u8, culprit: *?[]const u8) ParseError!VariantsOptions {
    var options: VariantsOptions = .{};
    var seen: std.EnumSet(VariantsFlag) = .empty;
    var repos: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        culprit.* = args[i];
        if (args[i].len < 2 or args[i][0] != '-') {
            try repos.append(arena, args[i]);
            continue;
        }
        const flag = std.meta.stringToEnum(VariantsFlag, args[i]) orelse return error.UnknownOption;
        if (seen.contains(flag)) return error.RepeatedOption;
        seen.insert(flag);
        i += 1;
        if (i == args.len) return error.MissingValue;
        const value = args[i];
        culprit.* = value;
        switch (flag) {
            .@"--list" => options.list = value,
            .@"--endpoint" => {
                if (!script.isEndpoint(value)) return error.InvalidEndpoint;
                options.endpoint = value;
            },
            .@"--token-file" => options.token_file = value,
            .@"--max-age" => options.max_age = try maxAge(value),
            .@"--ram" => options.ram = try parseSize(value, error.InvalidRam),
            .@"--uploaders" => {
                var list: std.ArrayList([]const u8) = .empty;
                var it = std.mem.splitScalar(u8, value, ',');
                while (it.next()) |u| {
                    if (!spec.isName(u) or list.items.len == max_uploaders) return error.InvalidUploaders;
                    try list.append(arena, u);
                }
                options.uploaders = list.items;
            },
        }
    }
    culprit.* = null;
    if (repos.items.len == 0 and options.list == null) return error.NoRepos;
    options.repos = repos.items;
    return options;
}

const CatalogFlag = enum { @"--models-dev", @"--since" };

const ParseError = error{ MissingCommand, UnknownCommand, UnknownOption, MissingValue, InvalidProgress, InvalidEndpoint, InvalidDate, InvalidUploaders, InvalidRam, InvalidBudget, InvalidMaxAge, InvalidParallel, InvalidExclude, InvalidCount, InvalidBand, InvalidRanking, InvalidLabs, BatchOption, TooManyWords, NoBatch, NotInBatch, RepeatedOption, ExtraArgument, NoRepos, OutOfMemory, InvalidVariant, InvalidMedia };

/// Parses `args`; on an error, `culprit` is the argument at fault, if any.
fn parseArgs(arena: std.mem.Allocator, args: []const []const u8, culprit: *?[]const u8) ParseError!Command {
    culprit.* = null;
    for (args[@min(args.len, 1)..]) |arg| if (std.mem.eql(u8, arg, "--help")) return .help;
    if (args.len < 2) return error.MissingCommand;
    if (std.mem.eql(u8, args[1], "--version")) return .version;
    culprit.* = args[1];
    return switch (std.meta.stringToEnum(Verb, args[1]) orelse return error.UnknownCommand) {
        .add => s: {
            var shared: Shared = .{};
            const repos = try parseAdd(arena, args[2..], &shared, culprit);
            break :s .{ .add = .{ .own = repos, .shared = shared } };
        },
        .candidates => .{ .candidates = try parseCatalog(args[2..], culprit) },
        .benchmarks => .{ .benchmarks = try parseCatalog(args[2..], culprit) },
        .variants => .{ .variants = try parseVariants(arena, args[2..], culprit) },
        .pick => p: {
            var shared: Shared = .{};
            const options = try parsePick(arena, args[2..], &shared, culprit);
            break :p .{ .pick = .{ .own = options, .shared = shared } };
        },
        .batch => b: {
            var shared: Shared = .{};
            const file = try parseBatch(args[2..], &shared, culprit);
            break :b .{ .batch = .{ .own = file, .shared = shared } };
        },
    };
}

fn parseCatalog(args: []const []const u8, culprit: *?[]const u8) ParseError!CatalogOptions {
    var options: CatalogOptions = .{};
    var seen: std.EnumSet(CatalogFlag) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        culprit.* = args[i];
        const flag = std.meta.stringToEnum(CatalogFlag, args[i]) orelse
            return if (std.mem.startsWith(u8, args[i], "-")) error.UnknownOption else error.ExtraArgument;
        if (seen.contains(flag)) return error.RepeatedOption;
        seen.insert(flag);
        i += 1;
        if (i == args.len) return error.MissingValue;
        culprit.* = args[i];
        switch (flag) {
            .@"--models-dev" => options.models_dev = args[i],
            .@"--since" => {
                if (!catalog.isDate(args[i])) return error.InvalidDate;
                options.since = args[i];
            },
        }
    }
    culprit.* = null;
    return options;
}

/// `n` with commas between groups of three digits, as `100,000`.
fn countText(comptime n: u64) []const u8 {
    return comptime blk: {
        const digits = std.fmt.comptimePrint("{d}", .{n});
        var out: []const u8 = "";
        for (digits, 0..) |c, i| {
            if (i > 0 and (digits.len - i) % 3 == 0) out = out ++ ",";
            out = out ++ .{c};
        }
        break :blk out;
    };
}

/// `n` bytes in the largest binary unit that divides it, as `64 KiB`.
fn bytesText(comptime n: u64) []const u8 {
    return comptime if (n % (1 << 30) == 0)
        countText(n >> 30) ++ " GiB"
    else if (n % (1 << 20) == 0)
        countText(n >> 20) ++ " MiB"
    else if (n % (1 << 10) == 0)
        countText(n >> 10) ++ " KiB"
    else
        countText(n) ++ " bytes";
}

test "docs/cli.md gives the limits the code has" {
    const doc = @embedFile("cli.md");
    inline for (.{
        std.fmt.comptimePrint("a REPO up to {d} characters", .{spec.max_spec_len}),
        "a repository up to " ++ comptime countText(hub.max_files) ++ " files",
        "the Hub's listing up to " ++ comptime bytesText(hub.max_listing_bytes),
        "a file outside LFS up to " ++ comptime bytesText(max_small_file),
        "such files up to " ++ comptime countText(max_small_files) ++ ", and " ++ bytesText(max_small_total) ++ " in all",
        "names up to " ++ comptime countText(max_glob_bytes) ++ " characters",
        "a model file up to " ++ comptime bytesText(toml.max_bytes) ++ std.fmt.comptimePrint(", nested at most {d} deep", .{toml.max_depth}),
        "up to " ++ comptime countText(toml.max_keys) ++ " keys in a table",
        "up to " ++ comptime countText(max_model_files) ++ " model files, " ++ bytesText(max_models_dev_bytes) ++ " in all",
        "the file up to " ++ comptime bytesText(spec.max_list_bytes) ++ ", and up to " ++ countText(spec.max_specs) ++ " repositories",
        "one page, " ++ comptime countText(variants.max_listed) ++ " variants",
        "the list up to " ++ comptime bytesText(variants.max_list_bytes),
        std.fmt.comptimePrint("a base's {d} most downloaded", .{max_sized}),
        std.fmt.comptimePrint("up to {d}, asked besides the owner", .{max_uploaders}),
        std.fmt.comptimePrint("N 1 to {d}:", .{pick.max_count}),
        std.fmt.comptimePrint("up to {d} times", .{max_excluded}),
        std.fmt.comptimePrint("1 to {d}, 4 by default", .{script.max_parallel}),
        "up to " ++ comptime bytesText(max_batch_bytes) ++ std.fmt.comptimePrint(", and {d} words a line", .{max_batch_words}),
    }) |text| {
        if (std.mem.indexOf(u8, doc, text) == null) {
            std.debug.print("docs/cli.md lacks: {s}\n", .{text});
            return error.TestUnexpectedResult;
        }
    }
}

test "limits read as text" {
    try std.testing.expectEqualStrings("100,000", comptime countText(100_000));
    try std.testing.expectEqualStrings("1,000", comptime countText(1000));
    try std.testing.expectEqualStrings("64 KiB", comptime bytesText(64 << 10));
    try std.testing.expectEqualStrings("16 MiB", comptime bytesText(16 << 20));
}

/// A usage error in everyday words.
fn usageMessage(err: ParseError) []const u8 {
    return switch (err) {
        error.MissingCommand => "no command given",
        error.UnknownCommand => "unknown command",
        error.UnknownOption => "unknown option",
        error.MissingValue => "option needs a value",
        error.InvalidProgress => "--progress takes meter or quiet",
        error.InvalidEndpoint => "--endpoint takes https://HOST[:PORT], or http:// on 127.0.0.1, with no path",
        error.InvalidDate => "--since and --before take YYYY-MM-DD or YYYY-MM",
        error.InvalidMedia => "--takes and --outputs take one to four of T, I, A, and V, each once, as TI",
        error.InvalidUploaders => std.fmt.comptimePrint("--uploaders takes up to {d} Hugging Face names, comma-separated", .{max_uploaders}),
        error.InvalidRam => "--ram takes a size with its unit, as 12GB",
        error.InvalidBudget => "--budget takes a size with its unit, as 5TB",
        error.InvalidMaxAge => "--max-age takes hours, 0 or more, as 24",
        error.InvalidParallel => std.fmt.comptimePrint("--parallel takes 1 to {d}", .{script.max_parallel}),
        error.InvalidExclude => std.fmt.comptimePrint("--exclude takes LAB/MODEL, as models.dev names it, up to {d} times", .{max_excluded}),
        error.InvalidCount => std.fmt.comptimePrint("--popular, --best, and --top-labs take 1 to {d}", .{pick.max_count}),
        error.InvalidBand => "pick takes one band, --memory or --resident, as 12GB or 32GB..128GB",
        error.InvalidRanking => "pick takes one ranking, --popular N or --best N",
        error.InvalidLabs => "pick takes --one-per-lab or --top-labs L, not both",
        error.InvalidVariant => "--variant takes mlx-4bit, mlx-8bit, gguf-q4_k_m, gguf-q8_0, or original; --resident, only a GGUF one",
        error.BatchOption => "--progress, --parallel, --endpoint, --token-file, --max-age, --variant, and --budget go on the batch command, not its lines",
        error.TooManyWords => std.fmt.comptimePrint("more than {d} words on a line", .{max_batch_words}),
        error.NoBatch => "batch takes a FILE",
        error.NotInBatch => "a batch line is a pick or add command",
        error.ExtraArgument => "unexpected argument",
        error.RepeatedOption => "option given twice",
        error.NoRepos => "no repositories given",
        error.OutOfMemory => "out of memory",
    };
}

/// Untrusted text for a terminal: control characters, backslashes, and
/// bytes outside ASCII as `\xNN`.
const Escaped = struct {
    text: []const u8,
    pub fn format(self: Escaped, w: *Io.Writer) Io.Writer.Error!void {
        for (self.text) |c| {
            if (c < 0x20 or c > 0x7e or c == '\\') {
                try w.print("\\x{x:0>2}", .{c});
            } else try w.writeByte(c);
        }
    }
};

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;

    var stderr_buf: [1024]u8 = undefined;
    var stderr_writer: Io.File.Writer = .initStreaming(.stderr(), io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    const args = try init.minimal.args.toSlice(arena);
    var culprit: ?[]const u8 = null;
    const command = parseArgs(arena, args, &culprit) catch |err| {
        try stderr.print("model-hoarder: {s}", .{usageMessage(err)});
        if (culprit) |c| try stderr.print(": {f}", .{Escaped{ .text = c }});
        try stderr.print("\n{s}", .{usage});
        try stderr.flush();
        return 2;
    };
    switch (command) {
        .help => {
            try Io.File.stdout().writeStreamingAll(io, usage);
            return 0;
        },
        .version => {
            try Io.File.stdout().writeStreamingAll(io, "model-hoarder " ++ build_options.version ++ "\n");
            return 0;
        },
        .add, .pick, .batch => {
            const ok = writeCommand(io, init.gpa, arena, init.environ_map, command, args[1..], stderr) catch |err| {
                try stderr.print("model-hoarder: {s}\n", .{failureMessage(err)});
                try stderr.flush();
                return 1;
            };
            try stderr.flush();
            return if (ok) 0 else 1;
        },
        .variants => |options| {
            const ok = listVariants(io, init.gpa, arena, init.environ_map, options, stderr) catch |err| {
                try stderr.print("model-hoarder: {s}\n", .{failureMessage(err)});
                try stderr.flush();
                return 1;
            };
            try stderr.flush();
            return if (ok) 0 else 1;
        },
        .candidates, .benchmarks => |options| {
            const found = readCatalog(io, arena, options, stderr) catch |err| {
                try stderr.print("model-hoarder: can't read {f}: {s}\n", .{ Escaped{ .text = options.models_dev }, failureMessage(err) });
                try stderr.flush();
                return 1;
            };
            var out: Io.Writer.Allocating = .init(arena);
            switch (command) {
                .candidates => try catalog.writeCandidates(&out.writer, found.models),
                .benchmarks => try catalog.writeBenchmarks(&out.writer, found.models),
                else => unreachable,
            }
            try Io.File.stdout().writeStreamingAll(io, out.written());
            try stderr.flush();
            return if (found.failed == 0) 0 else 1;
        },
    }
}

/// Local corrections to models.dev's files, as `corrections/models/LAB/MODEL.toml`,
/// relative to the current folder, as `--models-dev`'s default is.
const corrections_dir = "corrections";

/// The most model files read from models.dev; it holds about 1,200.
const max_model_files = 100_000;
/// The most bytes of model files read in all; models.dev holds about 5 MB.
const max_models_dev_bytes = 64 << 20;

/// Reads every lab model file under `DIR/models/LAB/MODEL.toml`, returning
/// the open-weight models released on or after `since`, sorted, and how many
/// files couldn't be read, each reported on stderr.
fn readCatalog(io: Io, arena: std.mem.Allocator, options: CatalogOptions, stderr: *Io.Writer) !struct { models: []catalog.Model, failed: usize } {
    const root = try std.fs.path.join(arena, &.{ options.models_dev, "models" });
    var models_dir = Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return error.ModelsDevNotFound,
        else => return err,
    };
    defer models_dir.close(io);
    var models: std.ArrayList(catalog.Model) = .empty;
    var failed: usize = 0;
    var files: usize = 0;
    var bytes: usize = 0;
    // Each file is parsed here, then its model copied out, so a file costing
    // far more to parse than to keep costs that only once.
    var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch.deinit();
    var labs = models_dir.iterate();
    while (try labs.next(io)) |lab_entry| {
        if (lab_entry.kind != .directory) continue;
        if (!catalog.isId(lab_entry.name)) {
            try stderr.print("model-hoarder: skipped models/{f}: not a lab name\n", .{Escaped{ .text = lab_entry.name }});
            failed += 1;
            continue;
        }
        const lab = try arena.dupe(u8, lab_entry.name);
        var lab_dir = models_dir.openDir(io, lab, .{ .iterate = true }) catch |err| {
            try stderr.print("model-hoarder: skipped models/{s}: {s}\n", .{ lab, failureMessage(err) });
            failed += 1;
            continue;
        };
        defer lab_dir.close(io);
        var entries = lab_dir.iterate();
        while (true) {
            const e = entries.next(io) catch |err| {
                try stderr.print("model-hoarder: stopped reading models/{s}: {s}\n", .{ lab, failureMessage(err) });
                failed += 1;
                break;
            } orelse break;
            // Some file systems don't report kinds; `readRegularFile` checks.
            if ((e.kind != .file and e.kind != .unknown) or !std.mem.endsWith(u8, e.name, ".toml")) continue;
            if (!catalog.isId(e.name[0 .. e.name.len - ".toml".len])) {
                try stderr.print("model-hoarder: skipped models/{s}/{f}: not a model name\n", .{ lab, Escaped{ .text = e.name } });
                failed += 1;
                continue;
            }
            files += 1;
            if (files > max_model_files) return error.TooManyModelFiles;
            _ = scratch.reset(.retain_capacity);
            const s = scratch.allocator();
            const name = try s.dupe(u8, e.name);
            const id = name[0 .. name.len - ".toml".len];
            const text = readRegularFile(io, lab_dir, name, s, toml.max_bytes) catch |err| {
                try stderr.print("model-hoarder: skipped models/{s}/{s}: {s}\n", .{ lab, name, failureMessage(err) });
                failed += 1;
                continue;
            };
            bytes += text.len;
            if (bytes > max_models_dev_bytes) return error.ModelsDevTooLarge;
            var diag: toml.Diagnostic = .{};
            var m = catalog.readModel(s, lab, id, text, &diag) catch |err| {
                try stderr.print("model-hoarder: skipped models/{s}/{s}", .{ lab, name });
                if (diag.line > 0) try stderr.print(", line {d}", .{diag.line});
                try stderr.print(": {s}\n", .{failureMessage(err)});
                failed += 1;
                continue;
            };
            // A local correction, if any, over models.dev's file.
            const correction_path = try std.fs.path.join(s, &.{ corrections_dir, "models", lab, name });
            if (Io.Dir.cwd().readFileAlloc(io, correction_path, s, .limited(toml.max_bytes))) |fix| {
                diag = .{};
                catalog.applyCorrection(s, &m, fix, &diag) catch |err| {
                    try stderr.print("model-hoarder: skipped models/{s}/{s}: its correction", .{ lab, name });
                    if (diag.line > 0) try stderr.print(", line {d},", .{diag.line});
                    try stderr.print(" is {s}\n", .{switch (err) {
                        error.InvalidCorrection => "invalid: it may set only name, type, open_weights, release_date, and license",
                        else => failureMessage(err),
                    }});
                    failed += 1;
                    continue;
                };
            } else |err| switch (err) {
                error.FileNotFound => {},
                else => {
                    try stderr.print("model-hoarder: skipped models/{s}/{s}: can't read its correction: {s}\n", .{ lab, name, failureMessage(err) });
                    failed += 1;
                    continue;
                },
            }
            if (!m.open_weights) continue;
            if (!inWindow(m.release_date, options.since, null)) continue;
            try models.append(arena, try m.dupe(arena));
        }
    }
    std.mem.sort(catalog.Model, models.items, {}, catalog.lessThan);
    return .{ .models = models.items, .failed = failed };
}

/// A failure in everyday words.
fn failureMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.TokenReadableByOthers => "the token file is readable by other users, as Hugging Face's login tool may leave it; run chmod 600 on it",
        error.InvalidToken => "the token file doesn't hold a Hugging Face token",
        error.TokenNotFound => "no token file there",
        error.ListNotFound => "no list file there",
        error.ListTooLarge => "the list file is over " ++ comptime bytesText(spec.max_list_bytes),
        error.InvalidList => "the list file has an invalid line",
        error.NotRegularFile => "not a regular file: a link, FIFO, device, or folder",
        error.WriteFailed => "can't write the script to standard output",
        error.ModelsDevNotFound => "no models folder there; run git submodule update --init, or give --models-dev DIR",
        error.TooManyModelFiles => "more than " ++ comptime countText(max_model_files) ++ " model files",
        error.ModelsDevTooLarge => "models.dev's files total more than " ++ comptime bytesText(max_models_dev_bytes),
        error.StreamTooLong, error.TooLarge => "larger than " ++ comptime bytesText(toml.max_bytes),
        error.InvalidUtf8 => "not UTF-8",
        error.Unsupported => "TOML this parser doesn't support",
        error.Syntax => "invalid TOML",
        error.DuplicateKey => "a key given twice",
        error.TooDeep => std.fmt.comptimePrint("nested over {d} deep", .{toml.max_depth}),
        error.TooManyKeys => std.fmt.comptimePrint("over {d} keys in one table", .{toml.max_keys}),
        error.InvalidModel => "a field missing or of the wrong type",
        error.InvalidWeights => "a [[weights]] URL that isn't a Hugging Face repository",
        error.FileNotFound => "no such file or directory",
        error.AccessDenied, error.PermissionDenied => "permission denied",
        error.OutOfMemory => "out of memory",
        else => @errorName(err),
    };
}

/// What reading one repository found.
const Found = struct {
    repo: script.Repo,
    entries: []script.Entry,
    /// Files left out for names unsafe in a shell or on disk.
    skipped: usize,
};

const RepoError = error{
    NotFound,
    Gated,
    Forbidden,
    HttpStatus,
    Unreachable,
    TooLarge,
    InvalidListing,
    TooManyFiles,
    TooManySmallFiles,
    SmallFileTooLarge,
    SmallFilesTooLarge,
    GlobTooLong,
    SizeMismatch,
    RateLimited,
    TimedOut,
    OutOfMemory,
};

/// Any error in everyday words: a repository's, or another failure's.
fn anyMessage(err: anyerror) []const u8 {
    inline for (@typeInfo(RepoError).error_set.error_names.?) |name| {
        if (err == @field(anyerror, name)) return repoMessage(@field(RepoError, name));
    }
    return failureMessage(err);
}

fn repoMessage(err: RepoError) []const u8 {
    return switch (err) {
        error.NotFound => "not found, or private and not visible to your token",
        error.Gated => "gated: accept its terms on huggingface.co, and put your token in $HF_HOME/token, ~/.cache/huggingface/token, or --token-file",
        error.Forbidden => "your token can't read it; accept its terms on huggingface.co",
        error.HttpStatus => "the Hub answered with an unexpected status",
        error.Unreachable => "can't reach the Hub",
        error.TooLarge => "the Hub's answer is larger than expected",
        error.InvalidListing => "the Hub's listing is malformed",
        error.TooManyFiles => "it has over " ++ comptime countText(hub.max_files) ++ " files",
        error.TooManySmallFiles => "it has over " ++ comptime countText(max_small_files) ++ " files outside Git LFS",
        error.SmallFileTooLarge => "it has a file outside Git LFS over " ++ comptime bytesText(max_small_file),
        error.SmallFilesTooLarge => "its files outside Git LFS total over " ++ comptime bytesText(max_small_total),
        error.GlobTooLong => "its files' names total over " ++ comptime countText(max_glob_bytes) ++ " characters, too long for one curl argument on Linux; select fewer files",
        error.SizeMismatch => "a small file's size differs from its listing",
        error.RateLimited => "the Hub kept refusing for too many requests (HTTP 429)",
        error.TimedOut => std.fmt.comptimePrint("the Hub didn't answer in full within {d} seconds", .{Hub.default_timeout_seconds}),
        error.OutOfMemory => "out of memory",
    };
}

const Hub = struct {
    io: Io,
    client: *std.http.Client,
    endpoint: []const u8,
    /// `Bearer TOKEN`, or null for no token.
    authorization: ?[]const u8,
    user_agent: []const u8,
    /// Where to say the Hub is making us wait, if anywhere.
    notice: ?Status = null,
    /// Answers kept from earlier runs, if the cache folder could be opened.
    cache: ?cache.Cache = null,
    /// The longest one request may take, its answer read in full.
    timeout: Io.Duration = .fromSeconds(default_timeout_seconds),
    /// Seconds spent waiting out 429s so far this run, shared by its requests.
    waited: *u64,

    /// The most redirects followed for one request.
    const max_redirects = 5;
    /// How many times one request waits out a 429, and the longest wait:
    /// the Hub's window is 5 minutes.
    const max_waits = 10;
    const max_wait_seconds = 300;
    /// The most a run waits out 429s in all: twelve of the Hub's windows,
    /// room for a large batch, while a peer answering only 429 can't
    /// stretch a run without end.
    const max_total_wait_seconds = 3600;
    const default_timeout_seconds = 300;

    /// GETs `path` into `buf`, returning the body. Redirects are followed
    /// here, the token sent only while the scheme, host, and port stay the
    /// endpoint's: std.http.Client sends `headers.authorization` to any host
    /// (https://codeberg.org/ziglang/zig/issues/37829), and never sends
    /// `privileged_headers` at all (Zig 0.17.1).
    fn get(h: Hub, arena: std.mem.Allocator, path: []const u8, buf: []u8) RepoError![]u8 {
        const url = try std.fmt.allocPrint(arena, "{s}{s}", .{ h.endpoint, path });
        if (h.cache) |c| if (c.get(h.io, url, buf)) |hit| return hit;
        var uri = std.Uri.parse(url) catch return error.Unreachable;
        const origin = try originOf(arena, uri);
        var redirects: usize = 0;
        var waits: usize = 0;
        while (true) {
            const send_token = h.authorization != null and std.mem.eql(u8, origin, try originOf(arena, uri));
            const ex = try h.timed(arena, uri, send_token, buf);
            switch (ex.status) {
                .ok => {
                    if (h.cache) |c| c.put(h.io, url, ex.body);
                    return ex.body;
                },
                .too_many_requests => {
                    const seconds = std.math.clamp(ex.retry_after orelse 60, 1, max_wait_seconds);
                    if (waits == max_waits or h.waited.* + seconds > max_total_wait_seconds) return error.RateLimited;
                    waits += 1;
                    h.waited.* += seconds;
                    if (h.notice) |n| n.note("rate-limited by the Hub; waiting {d} s", .{seconds});
                    h.io.sleep(.fromMilliseconds(@intCast(seconds * 1000)), .awake) catch return error.RateLimited;
                },
                .unauthorized => return if (h.authorization == null) error.NotFound else error.Forbidden,
                .forbidden => return error.Forbidden,
                .not_found => return error.NotFound,
                else => {
                    if (ex.status.class() != .redirect) return error.HttpStatus;
                    if (redirects == max_redirects) return error.HttpStatus;
                    redirects += 1;
                    const location = ex.location orelse return error.HttpStatus;
                    // Room for the location and the path it may merge with.
                    var aux = try arena.alloc(u8, location.len + url.len + 1024);
                    @memcpy(aux[0..location.len], location);
                    const next = uri.resolveInPlace(location.len, &aux) catch return error.HttpStatus;
                    if (!mayRedirect(uri, next)) return error.HttpStatus;
                    uri = next;
                },
            }
        }
    }

    /// What one request got: its status, and the body of a 200, the
    /// location of a redirect, or the wait a 429 asks for.
    const Exchange = struct {
        status: std.http.Status,
        body: []u8 = &.{},
        location: ?[]const u8 = null,
        retry_after: ?u64 = null,
    };

    /// `exchange`, given at most `timeout` from its first byte sent to its
    /// last read, so a peer that stalls or answers without end can't hold a
    /// run forever; past it, the request is cancelled and the Hub counts as
    /// unreachable.
    fn timed(h: Hub, arena: std.mem.Allocator, uri: std.Uri, send_token: bool, buf: []u8) RepoError!Exchange {
        const Race = union(enum) { done: RepoError!Exchange, late: Io.Cancelable!void };
        var results: [2]Race = undefined;
        var race: Io.Select(Race) = .init(h.io, &results);
        defer race.cancelDiscard();
        race.concurrent(.late, Io.sleep, .{ h.io, h.timeout, .awake }) catch return error.Unreachable;
        race.concurrent(.done, exchange, .{ h, arena, uri, send_token, buf }) catch return error.Unreachable;
        return switch (race.await() catch return error.Unreachable) {
            .done => |result| result,
            .late => error.TimedOut,
        };
    }

    /// One request and its whole answer, a 200's body read into `buf`.
    fn exchange(h: Hub, arena: std.mem.Allocator, uri: std.Uri, send_token: bool, buf: []u8) RepoError!Exchange {
        var req = h.client.request(.GET, uri, .{
            .redirect_behavior = .unhandled,
            .headers = .{
                .user_agent = .{ .override = h.user_agent },
                .accept_encoding = .omit,
                .authorization = if (send_token) .{ .override = h.authorization.? } else .omit,
            },
        }) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.Unreachable,
        };
        defer req.deinit();
        req.sendBodiless() catch return error.Unreachable;
        var response = req.receiveHead(&.{}) catch return error.Unreachable;
        var ex: Exchange = .{ .status = response.head.status };
        if (ex.status == .ok) {
            var w: Io.Writer = .fixed(buf);
            var transfer: [64]u8 = undefined;
            _ = response.reader(&transfer).streamRemaining(&w) catch |err| return switch (err) {
                error.WriteFailed => error.TooLarge,
                error.ReadFailed => error.Unreachable,
            };
            ex.body = w.buffered();
            return ex;
        }
        if (response.head.location) |l| ex.location = try arena.dupe(u8, l);
        var headers = response.head.iterateHeaders();
        while (headers.next()) |header| if (std.ascii.eqlIgnoreCase(header.name, "retry-after")) {
            ex.retry_after = std.fmt.parseInt(u64, std.mem.trim(u8, header.value, " "), 10) catch null;
        };
        _ = response.reader(&.{}).discardRemaining() catch return error.Unreachable;
        return ex;
    }

    /// A client of `endpoint`, with the token if any, the cache if it
    /// opens, and `status` for notices.
    fn open(io: Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, client: *std.http.Client, waited: *u64, endpoint: []const u8, token: ?[]const u8, max_age: i64, status: Status) !Hub {
        return .{
            .waited = waited,
            .io = io,
            .client = client,
            .endpoint = endpoint,
            .authorization = if (token) |t| try std.fmt.allocPrint(arena, "Bearer {s}", .{t}) else null,
            .user_agent = "model-hoarder/" ++ build_options.version,
            .notice = status,
            .cache = openCache(io, arena, environ, max_age),
        };
    }

    /// Whether a redirect from `from` may be followed to `to`: to https,
    /// or from http (on loopback, as endpoints are) to http on the same
    /// host, so an answer can't be read or changed in transit.
    fn mayRedirect(from: std.Uri, to: std.Uri) bool {
        if (std.ascii.eqlIgnoreCase(to.scheme, "https")) return true;
        if (std.ascii.eqlIgnoreCase(from.scheme, "https")) return false;
        const a = from.host orelse return false;
        const b = to.host orelse return false;
        return std.ascii.eqlIgnoreCase(componentText(a), componentText(b));
    }

    fn componentText(c: std.Uri.Component) []const u8 {
        return switch (c) {
            .raw, .percent_encoded => |text| text,
        };
    }

    /// `scheme://host:port`, which decides where the token may go.
    fn originOf(arena: std.mem.Allocator, uri: std.Uri) error{OutOfMemory}![]const u8 {
        var out: Io.Writer.Allocating = .init(arena);
        uri.writeToStream(&out.writer, .{ .scheme = true, .authority = true }) catch return error.OutOfMemory;
        return out.written();
    }
};

/// Lists one repository and builds its entries: the files its patterns
/// select, and every file outside Git LFS, small files like the model card,
/// license, and config, which this hashes itself.
fn readRepo(h: Hub, arena: std.mem.Allocator, s: spec.Spec, listing_buf: []u8, small_buf: []u8, status: Status) RepoError!Found {
    const id = try std.fmt.allocPrint(arena, "{s}/{s}", .{ s.owner, s.name });
    status.show("{s}: listing", .{id});
    const body = try h.get(arena, try hub.listingPath(arena, s.owner, s.name, s.revision), listing_buf);
    const rev = try hub.parseRevision(arena, body);
    const gated = rev.gated != .open;
    if (gated and h.authorization == null) return error.Gated;
    var entries: std.ArrayList(script.Entry) = .empty;
    var found: Found = .{ .repo = .{ .id = id, .sha = rev.sha, .files = 0, .bytes = 0, .gated = gated }, .entries = &.{}, .skipped = 0 };
    var small: u64 = 0;
    var smalls: usize = 0;
    for (rev.files) |f| smalls += @intFromBool(f.sha256 == null);
    if (smalls > max_small_files) return error.TooManySmallFiles;
    for (rev.files) |f| {
        if (f.sha256 != null and !spec.selects(s.patterns, f.path)) continue;
        if (!script.isSafePath(f.path)) {
            found.skipped += 1;
            continue;
        }
        const remote = try hub.resolvePath(arena, s.owner, s.name, &rev.sha, f.path);
        const sha256 = f.sha256 orelse sha: {
            if (f.size > max_small_file) return error.SmallFileTooLarge;
            small += f.size;
            if (small > max_small_total) return error.SmallFilesTooLarge;
            status.show("{s}: hashing {s}", .{ id, f.path });
            // One buffer for them all, as each is needed only for its hash.
            const content = try h.get(arena, remote, small_buf[0..@intCast(f.size)]);
            if (content.len != f.size) return error.SizeMismatch;
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(content, &digest, .{});
            break :sha std.fmt.bytesToHex(digest, .lower);
        };
        try entries.append(arena, .{ .repo = id, .commit = rev.sha, .file = f.path, .size = f.size, .sha256 = sha256 });
        found.repo.files += 1;
        found.repo.bytes += f.size;
    }
    if (globBytes(h.endpoint, id, entries.items) > max_glob_bytes) return error.GlobTooLong;
    found.entries = entries.items;
    return found;
}

/// The length of the script's URL glob for a repository's files,
/// `ENDPOINT/OWNER/NAME/resolve/COMMIT/{FILE,...}`.
fn globBytes(endpoint: []const u8, id: []const u8, entries: []const script.Entry) usize {
    var n = endpoint.len + 1 + id.len + "/resolve/".len + 40 + "/{}".len;
    for (entries) |e| n += e.file.len + 1;
    return n;
}

test "a repository's URL glob counts every file's name" {
    const e: script.Entry = .{ .repo = "o/n", .commit = @splat('0'), .file = "abc", .size = 1, .sha256 = @splat('0') };
    try std.testing.expectEqual(@as(usize, "https://h/o/n/resolve/".len + 40 + "/{abc,abc}".len + 1), globBytes("https://h", "o/n", &.{ e, e }));
}

/// A transient status line on stderr, when it's a terminal.
const Status = struct {
    w: *Io.Writer,
    tty: bool,

    fn show(s: Status, comptime fmt: []const u8, args: anytype) void {
        if (!s.tty) return;
        s.w.print("\r\x1b[K" ++ fmt, args) catch return;
        s.w.flush() catch return;
    }

    /// A notice: shown as the status on a terminal, else as a line.
    fn note(s: Status, comptime fmt: []const u8, args: anytype) void {
        if (s.tty) return s.show(fmt, args);
        s.w.print("model-hoarder: " ++ fmt ++ "\n", args) catch return;
        s.w.flush() catch return;
    }

    fn clear(s: Status) void {
        if (!s.tty) return;
        s.w.writeAll("\r\x1b[K") catch return;
    }
};

/// Lists each base's variants from its owner and the uploaders, sizing the
/// MLX 4-bit ones; returns whether every base was read.
fn listVariants(io: Io, gpa: std.mem.Allocator, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, options: VariantsOptions, stderr: *Io.Writer) !bool {
    const specs = try readSpecs(io, arena, options.list, options.repos, stderr) orelse return false;
    for (specs) |s| if (s.patterns.len > 0 or !std.mem.eql(u8, s.revision, "main")) {
        try stderr.print("model-hoarder: {s}/{s}: variants takes OWNER/NAME, without @REVISION or patterns\n", .{ s.owner, s.name });
        return false;
    };

    const token = try readToken(io, arena, environ, options.token_file);
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    try client.initDefaultProxies(arena, environ);
    var waited: u64 = 0;
    const status: Status = .{ .w = stderr, .tty = Io.File.stderr().isTty(io) catch false };
    var h = try Hub.open(io, arena, environ, &client, &waited, options.endpoint, token, options.max_age, status);
    defer if (h.cache) |*c| c.close(io);
    const list_buf = try gpa.alloc(u8, variants.max_list_bytes);
    defer gpa.free(list_buf);
    const listing_buf = try gpa.alloc(u8, hub.max_listing_bytes);
    defer gpa.free(listing_buf);
    var out: Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll(variants.header);
    var failed: usize = 0;
    for (specs, 1..) |s, i| {
        const base = try std.fmt.allocPrint(arena, "{s}/{s}", .{ s.owner, s.name });
        status.show("[{d}/{d}] {s}", .{ i, specs.len, base });
        const found = baseVariants(h, arena, s, options.uploaders, list_buf, status) catch |err| {
            status.clear();
            try stderr.print("model-hoarder: {s}: {s}\n", .{ base, repoMessage(err) });
            failed += 1;
            continue;
        };
        sizeVariants(h, arena, s, found, .@"4bit", listing_buf, status) catch |err| {
            status.clear();
            try stderr.print("model-hoarder: {s}: {s}\n", .{ base, repoMessage(err) });
            failed += 1;
            continue;
        };
        status.show("{s}: reading its config", .{base});
        const base_shape = baseShape(h, arena, s, list_buf);
        status.clear();
        var mlx4: usize = 0;
        for (found) |v| mlx4 += @intFromBool(v.isMlx4());
        try stderr.print("model-hoarder: {s}: {d} variants, {d} MLX 4-bit; ", .{ base, found.len, mlx4 });
        if (base_shape) |sh| switch (sh) {
            .dense => try stderr.print("dense\n", .{}),
            .moe => |m| try stderr.print("{d} of {d} experts per token, {d:.0}% of weights\n", .{ m.per_token, m.experts, m.share * 100 }),
        } else try stderr.print("shape unknown, from its config and parameter total\n", .{});
        std.mem.sort(variants.Variant, found, {}, variants.lessThan);
        try variants.writeRows(&out.writer, base, found, base_shape, options.ram);
    }
    try Io.File.stdout().writeStreamingAll(io, out.written());
    return failed == 0;
}

/// A base's shape, from its parameter total and `config.json`, or null when
/// either can't be had or they don't fit together.
fn baseShape(h: Hub, arena: std.mem.Allocator, s: spec.Spec, buf: []u8) ?variants.shape.Shape {
    const st = baseShapeAndTotal(h, arena, s, buf) catch return null;
    return (st orelse return null).shape;
}

/// GGUF repositories tried for a quantization, most downloaded first.
const max_gguf_tries = 3;

/// A GGUF variant's quantization, as its files name it.
fn ggufQuant(kind: pick.Kind) []const u8 {
    return switch (kind) {
        .gguf_q8_0 => "Q8_0",
        else => "Q4_K_M",
    };
}

/// Looks up candidates' variants for `pick.select`: `fit` gives a
/// candidate's variant in `rule`'s band. A base's variants, shape, and
/// parameter total are asked once; a kind's variant, when a rule first
/// wants it.
const Evaluator = struct {
    h: Hub,
    arena: std.mem.Allocator,
    cands: []const pick.Candidate,
    /// By candidate.
    found: []Variants,
    list_buf: []u8,
    listing_buf: []u8,
    status: Status,
    stderr: *Io.Writer,
    /// The rule `fit` answers for.
    rule: pick.Rule = .{ .hi = 0, .by = .popular, .count = 0 },
    /// Models whose base was looked up.
    evaluated: usize = 0,
    /// Lookups that failed; a pick missing them isn't written.
    failed: usize = 0,

    const kind_count = std.enums.values(pick.Kind).len;

    /// A kind's variant, with, for a GGUF of a mixture-of-experts model, its
    /// split between experts and the rest.
    const Hit = struct { choice: pick.Choice, est: ?variants.shape.Estimate = null };

    const Base = struct {
        spec: spec.Spec,
        listed: []variants.Variant,
        sizing: Sizing,
        shape: ?variants.shape.Shape,
        total: ?u64,
    };

    const Variants = struct {
        base: ?Base = null,
        /// A lookup failed; the model is left out.
        broken: bool = false,
        hits: [kind_count]?Hit = @splat(null),
        done: [kind_count]bool = @splat(false),
    };

    fn fit(e: *Evaluator, i: usize) anyerror!?pick.Choice {
        const r = e.rule;
        const v = try e.kindOf(i, r.variant) orelse return null;
        switch (r.hold) {
            .whole => return if (v.choice.memory > r.lo and v.choice.memory <= r.hi) v.choice else null,
            .resident => {
                const est = v.est orelse return null;
                // Only models too big to hold whole in the band, as this GGUF
                // or the MLX of its bits.
                const mlx: pick.Kind = if (r.variant == .gguf_q8_0) .mlx_8bit else .mlx_4bit;
                if (try e.kindOf(i, mlx)) |m| if (m.choice.memory <= r.hi) return null;
                if (v.choice.size <= r.hi) return null;
                if (est.resident <= r.lo or est.resident > r.hi or est.per_token > pick.max_token_bytes) return null;
                var c = v.choice;
                c.memory = est.resident;
                return c;
            },
        }
    }

    /// Candidate `i`'s `kind` variant, looked up once; null if it has none,
    /// or after reporting a failed lookup.
    fn kindOf(e: *Evaluator, i: usize, kind: pick.Kind) !?Hit {
        const v = &e.found[i];
        const k = @backingInt(kind);
        if (v.broken) return null;
        if (v.done[k]) return v.hits[k];
        const got = e.find(i, kind) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => {
                e.status.clear();
                const m = e.cands[i].model;
                try e.stderr.print("model-hoarder: {s}/{s}: couldn't look up {s}: {s}\n", .{ m.lab, m.id, m.repos[0], anyMessage(err) });
                e.failed += 1;
                v.broken = true;
                return null;
            },
        };
        v.done[k] = true;
        v.hits[k] = got;
        return got;
    }

    fn base(e: *Evaluator, i: usize) !Base {
        if (e.found[i].base) |b| return b;
        e.evaluated += 1;
        const m = e.cands[i].model;
        const repo = m.repos[0];
        const slash = std.mem.indexOfScalar(u8, repo, '/').?;
        const s: spec.Spec = .{ .owner = repo[0..slash], .name = repo[slash + 1 ..] };
        e.status.show("[{d}] {s}/{s}: finding variants", .{ e.evaluated, m.lab, m.id });
        const vs = try baseVariants(e.h, e.arena, s, &variants.default_uploaders, e.list_buf, e.status);
        const st = try baseShapeAndTotal(e.h, e.arena, s, e.list_buf);
        const b: Base = .{
            .spec = s,
            .listed = vs,
            .sizing = .{ .shape = if (st) |x| x.shape else null, .total = if (st) |x| x.total else null, .named = variants.shape.namedActive(m.id) orelse variants.shape.namedActive(s.name) },
            .shape = if (st) |x| x.shape else null,
            .total = if (st) |x| x.total else null,
        };
        e.found[i].base = b;
        return b;
    }

    fn find(e: *Evaluator, i: usize, kind: pick.Kind) !?Hit {
        const b = try e.base(i);
        const m = e.cands[i].model;
        const least: u64 = if (b.total) |t| @intFromFloat(@as(f64, @floatFromInt(t)) * kind.bytesPerParam().least) else min_variant_bytes;
        switch (kind) {
            // The most downloaded whole MLX variant of its bits; every whole
            // one holds it.
            .mlx_4bit, .mlx_8bit => {
                const quant: variants.Quant = if (kind == .mlx_8bit) .@"8bit" else .@"4bit";
                try sizeVariants(e.h, e.arena, b.spec, b.listed, quant, e.listing_buf, e.status);
                var repos: std.ArrayList([]const u8) = .empty;
                var best: ?variants.Variant = null;
                for (b.listed) |v| if (v.format == .mlx and v.quant == quant and (v.size orelse 0) >= least) {
                    try repos.append(e.arena, v.repo);
                    if (best == null or v.downloads > best.?.downloads) best = v;
                };
                var c = mlxChoice(best orelse return null, b.sizing);
                c.kind = kind;
                c.equivalents = repos.items;
                return .{ .choice = c };
            },
            // A GGUF repository's files of the quantization, from the first of
            // the most downloaded to have them; any GGUF repository may hold
            // them, as an earlier line's files show.
            .gguf_q4_k_m, .gguf_q8_0 => {
                const quant = ggufQuant(kind);
                var ggufs: std.ArrayList(variants.Variant) = .empty;
                var repos: std.ArrayList([]const u8) = .empty;
                for (b.listed) |v| if (v.format == .gguf) {
                    try ggufs.append(e.arena, v);
                    try repos.append(e.arena, v.repo);
                };
                std.mem.sort(variants.Variant, ggufs.items, {}, moreDownloaded);
                var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
                defer scratch.deinit();
                for (ggufs.items[0..@min(max_gguf_tries, ggufs.items.len)]) |g| {
                    _ = scratch.reset(.retain_capacity);
                    const gs = std.mem.indexOfScalar(u8, g.repo, '/').?;
                    e.status.show("[{d}] {s}/{s}: sizing {s}", .{ e.evaluated, m.lab, m.id, g.repo });
                    const body = e.h.get(e.arena, try hub.listingPath(e.arena, g.repo[0..gs], g.repo[gs + 1 ..], "main"), e.listing_buf) catch |err| switch (err) {
                        error.NotFound, error.Forbidden => continue,
                        else => return err,
                    };
                    const rev = try hub.parseRevision(scratch.allocator(), body);
                    const q = try quantFiles(scratch.allocator(), rev.files, quant) orelse continue;
                    if (q.size < least) continue;
                    const patterns = try e.arena.alloc([]const u8, 1);
                    patterns[0] = try e.arena.dupe(u8, q.pattern);
                    return .{
                        .choice = .{ .spec = .{ .owner = g.repo[0..gs], .name = g.repo[gs + 1 ..], .patterns = patterns }, .kind = kind, .size = q.size, .memory = q.size, .active = b.sizing.active(q.size), .equivalents = repos.items },
                        .est = if (b.shape) |sh| if (sh == .moe) variants.shape.estimate(sh, q.size, q.size) else null else null,
                    };
                }
                return null;
            },
            // The base repository's files, as published; one gated to the
            // token has none.
            .original => {
                e.status.show("[{d}] {s}/{s}: sizing {s}/{s}", .{ e.evaluated, m.lab, m.id, b.spec.owner, b.spec.name });
                const body = e.h.get(e.arena, try hub.listingPath(e.arena, b.spec.owner, b.spec.name, "main"), e.listing_buf) catch |err| switch (err) {
                    error.NotFound, error.Forbidden => return null,
                    else => return err,
                };
                var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
                defer scratch.deinit();
                var total: u64 = 0;
                for ((try hub.parseRevision(scratch.allocator(), body)).files) |f| total +|= f.size;
                if (total < least) return null;
                return .{ .choice = .{ .spec = b.spec, .kind = .original, .size = total, .memory = total, .active = b.sizing.active(total) } };
            },
        }
    }
};

/// The least size of a variant counted as a whole model when its base's
/// parameter total is unknown, so a partial upload isn't taken for one.
const min_variant_bytes = 1_000_000_000;

fn moreDownloaded(_: void, a: variants.Variant, b: variants.Variant) bool {
    if (a.downloads != b.downloads) return a.downloads > b.downloads;
    return std.mem.order(u8, a.repo, b.repo) == .lt;
}

/// Whether `path` is a GGUF file of `quant`, as `Q4_K_M`.
fn isQuantFile(path: []const u8, quant: []const u8) bool {
    return std.mem.endsWith(u8, path, ".gguf") and std.mem.indexOf(u8, std.fs.path.basenamePosix(path), quant) != null;
}

/// A GGUF repository's `quant` model: of its files of that quantization,
/// grouped by name with any `-NNNNN-of-NNNNN` split suffix removed, the
/// largest group, as a draft head (`MTP/`) or an old copy (`Old_Support/`)
/// is smaller; a pattern for exactly its files, and their size.
fn quantFiles(arena: std.mem.Allocator, files: []const hub.File, quant: []const u8) !?struct { pattern: []const u8, size: u64 } {
    const Group = struct { key: []const u8, split: bool, size: u64 };
    var groups: std.ArrayList(Group) = .empty;
    for (files) |f| {
        // A `*` or `?` in a name would make its pattern match more files
        // than were sized.
        if (!isQuantFile(f.path, quant) or std.mem.indexOfAny(u8, f.path, "*?") != null) continue;
        const stem = f.path[0 .. f.path.len - ".gguf".len];
        const split = splitSuffix(stem);
        const key = stem[0 .. stem.len - split];
        for (groups.items) |*g| {
            if (g.split == (split > 0) and std.mem.eql(u8, g.key, key)) {
                g.size +|= f.size;
                break;
            }
        } else try groups.append(arena, .{ .key = key, .split = split > 0, .size = f.size });
    }
    if (groups.items.len == 0) return null;
    var best = groups.items[0];
    for (groups.items[1..]) |g| if (g.size > best.size) {
        best = g;
    };
    return .{ .pattern = try std.fmt.allocPrint(arena, "{s}{s}.gguf", .{ best.key, if (best.split) "-*-of-*" else "" }), .size = best.size };
}

/// The length of a `-NNNNN-of-NNNNN` suffix ending `stem`, or 0.
fn splitSuffix(stem: []const u8) usize {
    const n = "-00001-of-00002".len;
    if (stem.len < n) return 0;
    const s = stem[stem.len - n ..];
    for (s, "-00000-of-00000") |c, shape| {
        if (shape == '0') {
            if (!std.ascii.isDigit(c)) return 0;
        } else if (c != shape) return 0;
    }
    return n;
}

/// An MLX variant held whole in memory.
fn mlxChoice(v: variants.Variant, sizing: Sizing) pick.Choice {
    const size = v.size.?;
    var s = sizing;
    if (s.named == null) s.named = variants.shape.namedActive(v.repo);
    const slash = std.mem.indexOfScalar(u8, v.repo, '/').?;
    return .{ .spec = .{ .owner = v.repo[0..slash], .name = v.repo[slash + 1 ..] }, .size = size, .memory = size, .active = s.active(size) };
}

/// What sizes a model's variants: its base's shape and parameter total, and
/// the active parameters its name, its base's, or its variant's states.
const Sizing = struct {
    shape: ?variants.shape.Shape,
    total: ?u64,
    named: ?u64,

    /// The bytes a variant of `size` uses per token, for a mixture-of-experts
    /// model: the name's active parameters at the variant's bytes per
    /// parameter (a typical 4-bit one's if its base's total is unknown), else
    /// the config's estimate; null for a dense model.
    fn active(s: Sizing, size: u64) ?u64 {
        if (s.named) |n| {
            const t = s.total orelse return @intFromFloat(@as(f64, @floatFromInt(n)) * pick.peer_bytes_per_param);
            if (t > 0)
                return @intFromFloat(@as(f64, @floatFromInt(n)) * @as(f64, @floatFromInt(size)) / @as(f64, @floatFromInt(t)));
        }
        const sh = s.shape orelse return null;
        if (sh == .dense) return null;
        const est = variants.shape.estimate(sh, size, size);
        return est.resident + est.per_token;
    }
};

/// Runs `pick`, `add`, or `batch`: their jobs, then one script. `args`,
/// the command as given, goes in the script's header, and for `batch`, each
/// of its lines below it.
fn writeCommand(io: Io, gpa: std.mem.Allocator, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, command: Command, args: []const []const u8, stderr: *Io.Writer) !bool {
    switch (command) {
        .add => |c| return runJobs(io, gpa, arena, environ, c.shared, &.{.{ .add = c.own }}, &.{try commandLine(arena, args)}, stderr),
        .pick => |c| return runJobs(io, gpa, arena, environ, c.shared, &.{.{ .pick = c.own }}, &.{try commandLine(arena, args)}, stderr),
        .batch => |c| {
            const b = try readBatch(io, arena, c.own, stderr) orelse return false;
            const commands = try arena.alloc([]const u8, b.commands.len + 1);
            commands[0] = try commandLine(arena, args);
            for (commands[1..], b.commands) |*out, line| out.* = try commandLine(arena, &.{line});
            return runJobs(io, gpa, arena, environ, c.shared, b.jobs, commands, stderr);
        },
        else => unreachable,
    }
}

/// `args` joined by spaces, as a comment line can hold them: anything but
/// printable ASCII becomes `?`.
fn commandLine(arena: std.mem.Allocator, args: []const []const u8) ![]const u8 {
    const line = try std.mem.join(arena, " ", args);
    for (line) |*c| if (c.* < ' ' or c.* > '~') {
        c.* = '?';
    };
    return line;
}

/// A repository a job wants in the script, with what the index shows of it
/// and why it was picked.
const Wanted = struct {
    spec: spec.Spec,
    /// Bytes on disk, as `pick` sized them, for the budget; 0 for `add`'s.
    size: u64 = 0,
    facts: script.Facts = @splat(null),
    note: ?[]const u8 = null,
};

/// One line of a batch, or a `pick` or `add` command.
const Job = union(enum) {
    pick: PickOptions,
    /// `REPO` arguments.
    add: []const []const u8,
};

/// What `pick`, `add`, and `batch` share: where to ask, and how the
/// script downloads.
const Shared = struct {
    endpoint: []const u8 = default_endpoint,
    token_file: ?[]const u8 = null,
    /// Seconds a cached answer not about a commit stays fresh.
    max_age: i64 = default_max_age,
    progress: script.Progress = .meter,
    /// Transfers at once, per repository; 1 for a `curl` line per file.
    parallel: u16 = 4,
    /// The most the picks may total, in bytes; none by default.
    budget: ?u64 = null,
    /// The variant every rule takes; without it, each rule's default.
    variant: ?pick.Kind = null,
};

/// The Hub and buffers a run shares.
const Run = struct {
    io: Io,
    arena: std.mem.Allocator,
    stderr: *Io.Writer,
    h: Hub,
    status: Status,
    list_buf: []u8,
    listing_buf: []u8,
    /// Where small files are hashed, `max_small_file` bytes.
    small_buf: []u8,
    /// The candidates `pick` lines share.
    pool: ?Pool = null,
    /// Repositories earlier jobs want.
    taken: std.ArrayList(Taken) = .empty,
};

/// Runs `jobs` in order, each counting earlier jobs' picks as taken, and
/// writes one script of what they want to stdout; `commands`, the jobs as
/// given, go in its header. Nothing is written if a job fails.
fn runJobs(io: Io, gpa: std.mem.Allocator, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, shared: Shared, jobs: []const Job, commands: []const []const u8, stderr: *Io.Writer) !bool {
    const token = try readToken(io, arena, environ, shared.token_file);
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    try client.initDefaultProxies(arena, environ);
    const status: Status = .{ .w = stderr, .tty = Io.File.stderr().isTty(io) catch false };
    var waited: u64 = 0;
    var r: Run = .{
        .io = io,
        .arena = arena,
        .stderr = stderr,
        .h = try Hub.open(io, arena, environ, &client, &waited, shared.endpoint, token, shared.max_age, status),
        .status = status,
        .list_buf = try gpa.alloc(u8, variants.max_list_bytes),
        .listing_buf = try gpa.alloc(u8, hub.max_listing_bytes),
        .small_buf = try gpa.alloc(u8, max_small_file),
    };
    defer if (r.h.cache) |*c| c.close(io);
    defer gpa.free(r.list_buf);
    defer gpa.free(r.listing_buf);
    defer gpa.free(r.small_buf);

    var wanted: std.ArrayList(Wanted) = .empty;
    for (jobs) |job| {
        const got = switch (job) {
            .pick => |options| pj: {
                var o = options;
                if (shared.variant) |v| {
                    // A batch's variant applies to each line; only a GGUF's
                    // experts can stay in storage.
                    if (o.rule.hold == .resident and !v.isGguf()) {
                        try stderr.print("model-hoarder: {f}: takes nothing as {s}, as only a GGUF can be held resident\n", .{ Band{ .rule = o.rule }, v.name() });
                        break :pj &.{};
                    }
                    o.rule.variant = v;
                }
                break :pj try pickJob(&r, o) orelse return false;
            },
            .add => |args| try addJob(&r, args) orelse return false,
        };
        for (got) |w| try r.taken.append(arena, .{
            .repo = try std.fmt.allocPrint(arena, "{s}/{s}", .{ w.spec.owner, w.spec.name }),
            .files = if (w.spec.patterns.len > 0) w.spec.patterns else null,
        });
        try wanted.appendSlice(arena, got);
    }
    if (shared.budget) |budget| {
        var total: u64 = 0;
        for (wanted.items) |w| total +|= w.size;
        if (total > budget) {
            try stderr.print("model-hoarder: {f} picked, over the {f} budget; nothing written\n", .{ script.gb(total), script.gb(budget) });
            return false;
        }
    }
    return writeScriptOf(&r, shared, wanted.items, commands);
}

/// A repository an earlier job wants.
const Taken = struct {
    /// `OWNER/NAME`.
    repo: []const u8,
    /// Its patterns, as a GGUF quantization's files; null for all of it.
    files: ?[]const []const u8,
};

/// Whether an earlier job wants `choice`'s variant, in `chosen`, its
/// repository, or any of its equivalents, the same variant from another
/// uploader; another variant of the same model doesn't count, so lines are
/// independent but for repeats. A GGUF repository holds many quantizations,
/// so it counts only with a file of the one chosen.
fn isTaken(r: *const Run, choice: pick.Choice, chosen: []const u8) bool {
    for (choice.equivalents) |e| if (wants(r, e, choice.kind)) return true;
    return wants(r, chosen, choice.kind);
}

fn wants(r: *const Run, repo: []const u8, kind: pick.Kind) bool {
    for (r.taken.items) |a| {
        if (!std.ascii.eqlIgnoreCase(a.repo, repo)) continue;
        const files = a.files orelse return true;
        switch (kind) {
            .mlx_4bit, .mlx_8bit, .original => return true,
            .gguf_q4_k_m, .gguf_q8_0 => for (files) |f| if (isQuantFile(f, ggufQuant(kind))) return true,
        }
    }
    return false;
}

/// `add`'s repositories, with the format and quantization their names say.
fn addJob(r: *Run, args: []const []const u8) !?[]Wanted {
    var out: std.ArrayList(Wanted) = .empty;
    for (args) |text| {
        const s = spec.parse(r.arena, text) catch |err| {
            try r.stderr.print("model-hoarder: {f}: {s}\n", .{ Escaped{ .text = text }, specMessage(err) });
            return null;
        };
        var facts: script.Facts = @splat(null);
        const c = variants.classify(try std.fmt.allocPrint(r.arena, "{s}/{s}", .{ s.owner, s.name }), &.{});
        facts[@backingInt(script.Fact.format)] = switch (c.format) {
            .mlx => "MLX",
            .gguf => "GGUF",
            .weights => null,
        };
        facts[@backingInt(script.Fact.quant)] = quantName(c.quant);
        try out.append(r.arena, .{ .spec = s, .facts = facts });
    }
    return out.items;
}

/// A quantization as the index shows it, `4-bit`; none when unknown.
fn quantName(q: variants.Quant) ?[]const u8 {
    return switch (q) {
        .@"2bit" => "2-bit",
        .@"3bit" => "3-bit",
        .@"4bit" => "4-bit",
        .@"5bit" => "5-bit",
        .@"6bit" => "6-bit",
        .@"8bit" => "8-bit",
        .mxfp4 => "MXFP4",
        .nvfp4 => "NVFP4",
        .mxfp8 => "MXFP8",
        .fp8 => "FP8",
        .awq => "AWQ",
        .gptq => "GPTQ",
        else => null,
    };
}

/// The candidates a run's `pick` lines share, from one models.dev folder:
/// every general model, with its popularity, and the lookups of its variants.
const Pool = struct {
    models_dev: []const u8,
    cands: []pick.Candidate,
    eval: Evaluator,
};

/// The pool for `models_dev`, read once a run; null after reporting that
/// some of its files couldn't be read, as their models would be missing.
fn poolFor(r: *Run, models_dev: []const u8) !?*Pool {
    if (r.pool) |*p| if (std.mem.eql(u8, p.models_dev, models_dev)) return p;
    const arena = r.arena;
    const found = try readCatalog(r.io, arena, .{ .models_dev = models_dev }, r.stderr);
    if (found.failed > 0) {
        try r.stderr.print("model-hoarder: couldn't read {d} of models.dev's files, so their models would be missing; nothing written\n", .{found.failed});
        return null;
    }
    var models: std.ArrayList(catalog.Model) = .empty;
    for (found.models) |m| if (m.repos.len > 0 and catalog.isGeneral(m)) try models.append(arena, m);
    // Popularity: each model's repositories' recent downloads; and its
    // base's parameter count, so a rule skips models too big for its band.
    const cands = try arena.alloc(pick.Candidate, models.items.len);
    var unread: usize = 0;
    for (models.items, cands, 1..) |m, *c, i| {
        r.status.show("[{d}/{d}] downloads of {s}/{s}", .{ i, models.items.len, m.lab, m.id });
        c.* = .{ .model = m, .popularity = 0 };
        for (m.repos, 0..) |repo, ri| {
            const body = r.h.get(arena, try std.fmt.allocPrint(arena, "/api/models/{s}?expand%5B%5D=downloads&expand%5B%5D=safetensors", .{repo}), r.list_buf) catch {
                unread += 1;
                continue;
            };
            const info = hub.parseInfo(arena, body) orelse continue;
            c.popularity +|= info.downloads orelse 0;
            if (ri == 0) c.params = info.params;
        }
    }
    r.status.clear();
    if (unread > 0) try r.stderr.print("model-hoarder: couldn't read the downloads of {d} repositories; counted as none\n", .{unread});
    const lookups = try arena.alloc(Evaluator.Variants, cands.len);
    @memset(lookups, .{});
    r.pool = .{ .models_dev = models_dev, .cands = cands, .eval = .{
        .h = r.h,
        .arena = arena,
        .cands = cands,
        .found = lookups,
        .list_buf = r.list_buf,
        .listing_buf = r.listing_buf,
        .status = r.status,
        .stderr = r.stderr,
    } };
    return &r.pool.?;
}

/// Applies a `pick` line's rule; the models it takes whose variant no
/// earlier line took are wanted, with their facts and
/// why. Null after reporting a failed lookup.
fn pickJob(r: *Run, options: PickOptions) !?[]Wanted {
    const arena = r.arena;
    const pool = try poolFor(r, options.models_dev) orelse return null;
    const cands = pool.cands;
    for (cands) |*c| c.eligible = inWindow(c.model.release_date, options.since, options.before) and !isExcluded(options.exclude, c.model) and hasMedia(options, c.model);
    const rule = options.rule;
    pool.eval.rule = rule;
    const peer_scores = try pick.peerScores(arena, cands, rule);
    const picks = try pick.select(arena, cands, rule, peer_scores, &pool.eval, Evaluator.fit);
    r.status.clear();
    if (pool.eval.failed > 0) {
        try r.stderr.print("model-hoarder: {d} lookups failed, so the picks would be missing models; nothing written\n", .{pool.eval.failed});
        return null;
    }

    // Picks whose variant an earlier line took, in any repository, fill the
    // rule's places but aren't wanted again; another variant of the same
    // model is.
    var out: std.ArrayList(Wanted) = .empty;
    var total: u64 = 0;
    var held: usize = 0;
    for (picks) |p| {
        const c = cands[p.candidate];
        const id = try std.fmt.allocPrint(arena, "{s}/{s}", .{ c.model.lab, c.model.id });
        const chosen = try std.fmt.allocPrint(arena, "{s}/{s}", .{ p.choice.spec.owner, p.choice.spec.name });
        if (isTaken(r, p.choice, chosen)) {
            held += 1;
            continue;
        }
        total += p.choice.size;
        var note: Io.Writer.Allocating = .init(arena);
        const w = &note.writer;
        try w.print("{f}, {s} #{d}{s}: {s}, needs {f}", .{ Band{ .rule = rule }, @tagName(rule.by), p.rank, if (rule.labs == .top_labs) " of its lab" else "", id, script.gb(p.choice.memory) });
        var facts = try factsOf(arena, p.choice, c, rule, pick.scoreRank(peer_scores, p.candidate));
        try keepFit(r.stderr, id, &facts);
        try out.append(arena, .{
            .spec = p.choice.spec,
            .size = p.choice.size,
            .facts = facts,
            .note = note.written(),
        });
    }
    var eligible: usize = 0;
    var scored: usize = 0;
    for (cands, peer_scores) |c, s| {
        eligible += @intFromBool(c.eligible);
        scored += @intFromBool(c.eligible and s != null);
    }
    try r.stderr.print("model-hoarder: {f}, {s} {d}: {d} candidates, {d} scored among their size, {d} looked up so far; {d} taken, {d} of them already, {f} new\n", .{ Band{ .rule = rule }, @tagName(rule.by), rule.count, eligible, scored, pool.eval.evaluated, picks.len, held, script.gb(total) });
    return out.items;
}

/// A size as options write it, in GB: `12.5GB`, `32GB`.
const SizeLabel = struct {
    bytes: u64,
    pub fn format(s: SizeLabel, w: *Io.Writer) Io.Writer.Error!void {
        try w.print("{d}GB", .{@as(f64, @floatFromInt(s.bytes)) / 1e9});
    }
};

/// A rule's band, as `up to 12.0 GB`, `32.0 to 128.0 GB`, or `resident up to
/// 12.0 GB`.
const Band = struct {
    rule: pick.Rule,
    pub fn format(b: Band, w: *Io.Writer) Io.Writer.Error!void {
        switch (b.rule.hold) {
            .whole => {},
            .resident => try w.writeAll("resident "),
        }
        if (b.rule.lo > 0) try w.print("{f} to {f}", .{ script.GbNumber{ .bytes = b.rule.lo }, script.gb(b.rule.hi) }) else try w.print("up to {f}", .{script.gb(b.rule.hi)});
    }
};

/// Whether a model takes and outputs every medium `--takes` and `--outputs`
/// name; one without `[modalities]` doesn't, unless neither is given.
fn hasMedia(options: PickOptions, m: catalog.Model) bool {
    if (options.takes.count() == 0 and options.outputs.count() == 0) return true;
    const x = m.modalities orelse return false;
    return options.takes.subsetOf(x.in) and options.outputs.subsetOf(x.out);
}

test "filters by media" {
    const t = std.testing;
    var m: catalog.Model = .{ .lab = "l", .id = "m", .name = "m", .open_weights = true, .release_date = "2026-07", .license = null, .repos = &.{}, .benchmarks = &.{} };
    try t.expect(hasMedia(.{ .rule = undefined }, m));
    try t.expect(!hasMedia(.{ .rule = undefined, .takes = .initOne(.image) }, m));
    m.modalities = .{ .in = .initMany(&.{ .text, .image }), .out = .initOne(.text) };
    try t.expect(hasMedia(.{ .rule = undefined, .takes = .initOne(.image), .outputs = .initOne(.text) }, m));
    try t.expect(!hasMedia(.{ .rule = undefined, .takes = .initOne(.audio) }, m));
    try t.expect(!hasMedia(.{ .rule = undefined, .outputs = .initOne(.image) }, m));
}

fn isExcluded(exclude: []const []const u8, m: catalog.Model) bool {
    for (exclude) |x| {
        const slash = std.mem.indexOfScalar(u8, x, '/') orelse continue;
        if (std.mem.eql(u8, x[0..slash], m.lab) and std.mem.eql(u8, x[slash + 1 ..], m.id)) return true;
    }
    return false;
}

/// Leaves out of `facts`, with a warning, any value the index can't hold, as
/// an absurd score from models.dev, so one bad value doesn't stop the script.
fn keepFit(stderr: *Io.Writer, id: []const u8, facts: *script.Facts) !void {
    for (facts, script.fact_keys) |*v, k| if (v.*) |x| if (!script.isFactValue(x)) {
        try stderr.print("model-hoarder: {s}: its {s}, {f}, left out of the index, as the index can't hold it\n", .{ id, k, Escaped{ .text = x } });
        v.* = null;
    };
}

/// What the archive's index shows of a pick; `rank`, its place by score
/// among the peers of `band`, a rule's.
fn factsOf(arena: std.mem.Allocator, choice: pick.Choice, c: pick.Candidate, band: pick.Rule, rank: ?usize) !script.Facts {
    var f: script.Facts = @splat(null);
    f[@backingInt(script.Fact.format)], f[@backingInt(script.Fact.quant)] = switch (choice.kind) {
        .mlx_4bit => .{ "MLX", "4-bit" },
        .mlx_8bit => .{ "MLX", "8-bit" },
        .gguf_q4_k_m, .gguf_q8_0 => .{ "GGUF", ggufQuant(choice.kind) },
        .original => .{ "Original", null },
    };
    if (c.model.modalities) |m| f[@backingInt(script.Fact.io)] = try std.fmt.allocPrint(arena, "{f}", .{m});
    if (choice.active) |a| f[@backingInt(script.Fact.active)] = try std.fmt.allocPrint(arena, "{f}", .{script.GbNumber{ .bytes = a }});
    f[@backingInt(script.Fact.downloads)] = try std.fmt.allocPrint(arena, "{d}", .{c.popularity});
    if (rank) |n| f[@backingInt(script.Fact.rank)] = try std.fmt.allocPrint(arena, "{f} #{d}", .{ SizeLabel{ .bytes = band.hi }, n });
    for (script.benchmarks, 0..) |b, bi| {
        var best: ?f64 = null;
        for (c.model.benchmarks) |e| {
            if (!std.ascii.eqlIgnoreCase(e.name, b.name)) continue;
            if (b.version) |v| if (!std.mem.eql(u8, e.version orelse "", v)) continue;
            const x = switch (e.score) {
                .number => |x| x,
                .text => continue,
            };
            if (std.math.isFinite(x) and (best == null or x > best.?)) best = x;
        }
        if (best) |x| f[script.fact_keys.len - script.benchmarks.len + bi] = try std.fmt.allocPrint(arena, "{d:.1}", .{x});
    }
    return f;
}

/// The label of a selection's folder, `OWNER/NAME@LABEL`: the first GGUF
/// quantization its patterns name, lowercase, as `q4_k_m` or `ud-q4_k_xl`
/// (a `Q` or `IQ` and a digit, with a `UD-` before, up to a character other
/// than a letter, digit, or `_`), else the first of `MXFP4`, `BF16`, `F16`,
/// or `F32`, else `sel-` and 8 hex digits of the patterns' SHA-256; then
/// `-mmproj` if a pattern names an image encoder, which a text-only
/// selection of the same quantization lacks.
fn selectionLabel(arena: std.mem.Allocator, patterns: []const []const u8) ![]const u8 {
    const base = try quantLabel(arena, patterns);
    for (patterns) |p| if (std.ascii.findIgnoreCase(p, "mmproj") != null) return std.fmt.allocPrint(arena, "{s}-mmproj", .{base});
    return base;
}

fn quantLabel(arena: std.mem.Allocator, patterns: []const []const u8) ![]const u8 {
    for (patterns) |p| {
        var i: usize = 0;
        while (i + 1 < p.len) : (i += 1) {
            const at_iq = std.ascii.toUpper(p[i]) == 'I' and i + 2 < p.len and std.ascii.toUpper(p[i + 1]) == 'Q' and std.ascii.isDigit(p[i + 2]);
            const at_q = std.ascii.toUpper(p[i]) == 'Q' and std.ascii.isDigit(p[i + 1]) and (i == 0 or !std.ascii.isAlphanumeric(p[i - 1]));
            if (!at_iq and !at_q) continue;
            if (at_iq and i > 0 and std.ascii.isAlphanumeric(p[i - 1])) continue;
            var start = i;
            if (start >= 3 and std.ascii.eqlIgnoreCase(p[start - 3 .. start], "UD-")) start -= 3;
            var end = i;
            while (end < p.len and (std.ascii.isAlphanumeric(p[end]) or p[end] == '_')) end += 1;
            return std.ascii.allocLowerString(arena, p[start..end]);
        }
    }
    for ([_][]const u8{ "MXFP4", "BF16", "F16", "F32" }) |q| for (patterns) |p| {
        if (std.ascii.findIgnoreCase(p, q) != null) return std.ascii.allocLowerString(arena, q);
    };
    var h: std.crypto.hash.sha2.Sha256 = .init(.{});
    for (patterns) |p| {
        h.update(p);
        h.update("\n");
    }
    const hex = std.fmt.bytesToHex(h.finalResult(), .lower);
    return std.fmt.allocPrint(arena, "sel-{s}", .{hex[0..8]});
}

/// Lists each wanted repository at its commit and writes the script.
fn writeScriptOf(r: *Run, shared: Shared, wanted: []const Wanted, commands: []const []const u8) !bool {
    var repos: std.ArrayList(script.Repo) = .empty;
    var entries: std.ArrayList(script.Entry) = .empty;
    var failures: std.ArrayList([]const u8) = .empty;
    var skipped: usize = 0;
    for (wanted, 1..) |w, i| {
        const s = w.spec;
        r.status.show("[{d}/{d}] {s}/{s}", .{ i, wanted.len, s.owner, s.name });
        const found = readRepo(r.h, r.arena, s, r.listing_buf, r.small_buf, r.status) catch |err| {
            r.status.clear();
            const message = try std.fmt.allocPrint(r.arena, "{s}/{s}: {s}", .{ s.owner, s.name, repoMessage(err) });
            try r.stderr.print("model-hoarder: {s}\n", .{message});
            try failures.append(r.arena, message);
            continue;
        };
        r.status.clear();
        try r.stderr.print("model-hoarder: {s} at {s}: {d} files, {f}\n", .{ found.repo.id, found.repo.sha[0..12], found.repo.files, script.gb(found.repo.bytes) });
        if (found.skipped > 0) {
            const message = try std.fmt.allocPrint(r.arena, "{s}: left out {d} files whose names are unsafe in a shell", .{ found.repo.id, found.skipped });
            try r.stderr.print("model-hoarder: {s}\n", .{message});
            try failures.append(r.arena, message);
            skipped += found.skipped;
        }
        var repo = found.repo;
        repo.facts = w.facts;
        repo.note = w.note;
        if (s.patterns.len > 0) repo.label = try selectionLabel(r.arena, s.patterns);
        try repos.append(r.arena, repo);
        try entries.appendSlice(r.arena, found.entries);
    }

    var out: Io.Writer.Allocating = .init(r.arena);
    try script.write(&out.writer, .{
        .endpoint = shared.endpoint,
        .version = build_options.version,
        .date = try today(r.io, r.arena),
        .commands = commands,
        .repos = repos.items,
        .failures = failures.items,
    }, entries.items, shared.progress, shared.parallel);
    try Io.File.stdout().writeStreamingAll(r.io, out.written());
    return failures.items.len == 0 and skipped == 0;
}

/// A base's parameter total, and its shape if its config fits the total;
/// null if the Hub gives no total, or the base is missing or gated to the
/// token. Failed requests pass up, so a failed lookup isn't taken for a
/// model of unknown size or shape.
fn baseShapeAndTotal(h: Hub, arena: std.mem.Allocator, s: spec.Spec, buf: []u8) RepoError!?struct { shape: ?variants.shape.Shape, total: u64 } {
    const info = h.get(arena, try std.fmt.allocPrint(arena, "/api/models/{s}/{s}?expand%5B%5D=safetensors", .{ s.owner, s.name }), buf) catch |err| return switch (err) {
        error.NotFound, error.Forbidden => null,
        else => err,
    };
    const total = (hub.parseInfo(arena, info) orelse return null).params orelse return null;
    const config = h.get(arena, try std.fmt.allocPrint(arena, "/{s}/{s}/resolve/main/config.json", .{ s.owner, s.name }), buf) catch |err| return switch (err) {
        error.NotFound, error.Forbidden => .{ .shape = null, .total = total },
        else => err,
    };
    return .{ .shape = variants.shape.parse(arena, config, total), .total = total };
}

/// The most MLX variants of one quantization sized per base, most
/// downloaded first, so a base with many costs a bounded number of listings;
/// a few are usual.
const max_sized = 10;

/// One base's variants: asks its owner, then each uploader not yet asked.
fn baseVariants(h: Hub, arena: std.mem.Allocator, s: spec.Spec, uploaders: []const []const u8, list_buf: []u8, status: Status) RepoError![]variants.Variant {
    var asked: std.ArrayList([]const u8) = .empty;
    try asked.append(arena, s.owner);
    for (uploaders) |u| {
        for (asked.items) |a| {
            if (std.ascii.eqlIgnoreCase(a, u)) break;
        } else try asked.append(arena, u);
    }
    var all: std.ArrayList(variants.Variant) = .empty;
    for (asked.items) |u| {
        status.show("{s}/{s}: asking {s}", .{ s.owner, s.name, u });
        const path = try std.fmt.allocPrint(arena, "/api/models?filter=base_model:quantized:{s}/{s}&author={s}&limit=1000&expand%5B%5D=downloads&expand%5B%5D=likes&expand%5B%5D=tags", .{ s.owner, s.name, u });
        const body = try h.get(arena, path, list_buf);
        try all.appendSlice(arena, variants.parseList(arena, body, u) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.InvalidList => error.InvalidListing,
            error.TooMany => error.TooManyFiles,
        });
    }
    return all.items;
}

/// Sizes `vs`' most downloaded MLX variants of `quant`, at most `max_sized`,
/// those not yet sized; each listing is parsed apart, as only its total is
/// kept.
fn sizeVariants(h: Hub, arena: std.mem.Allocator, s: spec.Spec, vs: []variants.Variant, quant: variants.Quant, listing_buf: []u8, status: Status) RepoError!void {
    var mlx: std.ArrayList(*variants.Variant) = .empty;
    for (vs) |*v| if (v.format == .mlx and v.quant == quant) try mlx.append(arena, v);
    std.mem.sort(*variants.Variant, mlx.items, {}, struct {
        fn f(_: void, a: *variants.Variant, b: *variants.Variant) bool {
            return moreDownloaded({}, a.*, b.*);
        }
    }.f);
    var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch.deinit();
    for (mlx.items[0..@min(max_sized, mlx.items.len)]) |v| {
        if (v.size != null) continue;
        _ = scratch.reset(.retain_capacity);
        status.show("{s}/{s}: sizing {s}", .{ s.owner, s.name, v.repo });
        const slash = std.mem.indexOfScalar(u8, v.repo, '/').?;
        const body = try h.get(arena, try hub.listingPath(arena, v.repo[0..slash], v.repo[slash + 1 ..], "main"), listing_buf);
        var total: u64 = 0;
        for ((try hub.parseRevision(scratch.allocator(), body)).files) |f| total +|= f.size;
        v.size = total;
    }
}

/// `variants`' bases, from `--list` and the arguments, or null after
/// reporting a malformed one.
fn readSpecs(io: Io, arena: std.mem.Allocator, list: ?[]const u8, args: []const []const u8, stderr: *Io.Writer) !?[]spec.Spec {
    var specs: std.ArrayList(spec.Spec) = .empty;
    if (list) |path| {
        const text = readList(io, arena, path) catch |err| {
            try stderr.print("model-hoarder: can't read {f}\n", .{Escaped{ .text = path }});
            return err;
        };
        var diag: spec.Diagnostic = .{};
        const listed = spec.parseList(arena, text, &diag) catch |err| {
            try stderr.print("model-hoarder: {f}, line {d}: {s}\n", .{ Escaped{ .text = path }, diag.line, specMessage(err) });
            return error.InvalidList;
        };
        try specs.appendSlice(arena, listed);
    }
    for (args) |text| {
        try specs.append(arena, spec.parse(arena, text) catch |err| {
            try stderr.print("model-hoarder: {f}: {s}\n", .{ Escaped{ .text = text }, specMessage(err) });
            return null;
        });
    }
    return specs.items;
}

fn specMessage(err: spec.ListError) []const u8 {
    return switch (err) {
        error.TooLong => std.fmt.comptimePrint("longer than {d} characters", .{spec.max_spec_len}),
        error.MissingSlash => "not OWNER/NAME",
        error.InvalidOwner => "the owner isn't a Hugging Face name",
        error.InvalidName => "the name isn't a Hugging Face name",
        error.InvalidRevision => "the revision isn't a branch, tag, or commit name",
        error.EmptyPattern => "an empty pattern",
        error.InvalidPattern => "a pattern with a control character or non-ASCII byte",
        error.TooManyPatterns => std.fmt.comptimePrint("more than {d} patterns", .{spec.max_patterns}),
        error.TooManySpecs => "more than " ++ comptime countText(spec.max_specs) ++ " repositories",
        error.TooLarge => "over " ++ comptime bytesText(spec.max_list_bytes),
        error.OutOfMemory => "out of memory",
    };
}

fn readList(io: Io, arena: std.mem.Allocator, path: []const u8) ![]u8 {
    if (std.mem.eql(u8, path, "-")) {
        var buf: [4096]u8 = undefined;
        var r = Io.File.stdin().readerStreaming(io, &buf);
        return r.interface.allocRemaining(arena, .limited(spec.max_list_bytes)) catch |err| switch (err) {
            error.StreamTooLong => error.ListTooLarge,
            else => err,
        };
    }
    return Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(spec.max_list_bytes)) catch |err| switch (err) {
        error.FileNotFound => error.ListNotFound,
        error.StreamTooLong => error.ListTooLarge,
        else => err,
    };
}

/// Opens `sub_path` for reading if it's a regular file, not a link, FIFO,
/// device, or folder: checked before opening, so a FIFO can't block the
/// open; opened without following a link, so one swapped in since fails;
/// and checked again once open, by inode.
fn openRegularFile(io: Io, dir: Io.Dir, sub_path: []const u8) !Io.File {
    const before = try dir.statFile(io, sub_path, .{ .follow_symlinks = false });
    if (before.kind != .file) return error.NotRegularFile;
    const file = dir.openFile(io, sub_path, .{ .follow_symlinks = false, .allow_directory = false }) catch |err| switch (err) {
        error.SymLinkLoop => return error.NotRegularFile,
        else => return err,
    };
    errdefer file.close(io);
    const after = try file.stat(io);
    if (after.kind != .file or after.inode != before.inode) return error.NotRegularFile;
    return file;
}

/// Reads all of a regular file, `openRegularFile`, up to `limit` bytes.
fn readRegularFile(io: Io, dir: Io.Dir, sub_path: []const u8, gpa: std.mem.Allocator, limit: usize) ![]u8 {
    const file = try openRegularFile(io, dir, sub_path);
    defer file.close(io);
    var buf: [4096]u8 = undefined;
    var r = file.reader(io, &buf);
    return r.interface.allocRemaining(gpa, .limited(limit)) catch |err| switch (err) {
        error.ReadFailed => return r.err.?,
        else => |e| return e,
    };
}

/// The token from `--token-file`, else `$HF_HOME/token`, else
/// `~/.cache/huggingface/token`, as Hugging Face's own tools keep it; none
/// if the default file is absent, or neither `HF_HOME` nor `HOME` is set. A file others can read is refused.
fn readToken(io: Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, explicit: ?[]const u8) !?[]const u8 {
    const path = explicit orelse if (environ.get("HF_HOME")) |home|
        try std.fs.path.join(arena, &.{ home, "token" })
    else
        try std.fs.path.join(arena, &.{ environ.get("HOME") orelse return null, ".cache", "huggingface", "token" });
    const file = openRegularFile(io, Io.Dir.cwd(), path) catch |err| switch (err) {
        error.FileNotFound => return if (explicit == null) null else error.TokenNotFound,
        else => return err,
    };
    defer file.close(io);
    if (@TypeOf(Io.File.Permissions.default_file).has_executable_bit) {
        if ((try file.stat(io)).permissions.toMode() & 0o077 != 0) return error.TokenReadableByOthers;
    }
    var buf: [256]u8 = undefined;
    var r = file.reader(io, &buf);
    const text = r.interface.allocRemaining(arena, .limited(256)) catch return error.InvalidToken;
    const token = std.mem.trim(u8, text, " \t\r\n");
    if (token.len == 0) return error.InvalidToken;
    for (token) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return error.InvalidToken;
    return token;
}

/// Today's date, UTC, as `YYYY-MM-DD`.
fn today(io: Io, arena: std.mem.Allocator) ![]const u8 {
    const secs: u64 = @intCast(@max(0, Io.Clock.real.now(io).toSeconds()));
    const day = (std.time.epoch.EpochSeconds{ .secs = secs }).getEpochDay();
    const year_day = day.calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    return std.fmt.allocPrint(arena, "{d:0>4}-{d:0>2}-{d:0>2}", .{ year_day.year, month_day.month.numeric(), @as(u8, month_day.day_index) + 1 });
}

test "numbers are plain decimals" {
    const t = std.testing;
    for ([_][]const u8{ "1e3GB", "1_000GB", "0x1p3GB", "+5GB", "infGB", ".5GB", "5.GB", "GB" }) |bad| try t.expectError(error.InvalidRam, parseSize(bad, error.InvalidRam));
    try t.expectEqual(@as(u64, 12_500_000_000), try parseSize("12.5GB", error.InvalidRam));
    for ([_][]const u8{ "1e3", "1_0", "0x10", "-1", "+1", "nan" }) |bad| try t.expectError(error.InvalidMaxAge, maxAge(bad));
    try t.expectEqual(@as(i64, 5400), try maxAge("1.5"));
    for ([_][]const u8{ "1_0", "+1", "1.0" }) |bad| try t.expectError(error.InvalidCount, count(bad));
    // A size's edges: above 0, at most a million of the unit.
    for ([_][]const u8{ "0GB", "0.0TB", "1000000.1GB", "12gb", "12 GB", "12" }) |bad| try t.expectError(error.InvalidRam, parseSize(bad, error.InvalidRam));
    try t.expectEqual(@as(u64, 1_000_000_000_000_000_000), try parseSize("1000000TB", error.InvalidRam));
}

test "parses arguments" {
    const t = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var culprit: ?[]const u8 = null;
    const parse = struct {
        fn f(a: std.mem.Allocator, args: []const []const u8, c: *?[]const u8) ParseError!Command {
            return parseArgs(a, args, c);
        }
    }.f;
    try t.expectEqual(Command.help, try parse(arena, &.{ "model-hoarder", "--help" }, &culprit));
    try t.expectEqual(Command.help, try parse(arena, &.{ "model-hoarder", "add", "--help" }, &culprit));
    try t.expectEqual(Command.version, try parse(arena, &.{ "model-hoarder", "--version" }, &culprit));
    try t.expectError(error.MissingCommand, parse(arena, &.{"model-hoarder"}, &culprit));
    try t.expectError(error.UnknownCommand, parse(arena, &.{ "model-hoarder", "get" }, &culprit));
    try t.expectError(error.NoRepos, parse(arena, &.{ "model-hoarder", "add" }, &culprit));
    try t.expectError(error.MissingValue, parse(arena, &.{ "model-hoarder", "add", "--progress" }, &culprit));
    try t.expectError(error.InvalidProgress, parse(arena, &.{ "model-hoarder", "add", "--progress", "dots", "a/b" }, &culprit));
    try t.expectEqualStrings("dots", culprit.?);
    try t.expectError(error.RepeatedOption, parse(arena, &.{ "model-hoarder", "add", "--parallel", "2", "--parallel", "3", "a/b" }, &culprit));
    try t.expectError(error.UnknownOption, parse(arena, &.{ "model-hoarder", "add", "--list", "x" }, &culprit));
    try t.expectError(error.UnknownOption, parse(arena, &.{ "model-hoarder", "add", "--budget", "1TB", "a/b" }, &culprit));
    try t.expectError(error.UnknownOption, parse(arena, &.{ "model-hoarder", "pick", "--archive", "x" }, &culprit));
    try t.expectError(error.UnknownOption, parse(arena, &.{ "model-hoarder", "add", "--variant", "mlx-8bit", "a/b" }, &culprit));
    try t.expectError(error.InvalidVariant, parse(arena, &.{ "model-hoarder", "pick", "--memory", "12GB", "--popular", "1", "--variant", "mlx-4" }, &culprit));
    try t.expectError(error.InvalidVariant, parse(arena, &.{ "model-hoarder", "pick", "--variant", "mlx-8bit", "--resident", "12GB", "--popular", "1" }, &culprit));
    try t.expectEqual(pick.Kind.gguf_q4_k_m, (try parse(arena, &.{ "model-hoarder", "pick", "--resident", "12GB", "--popular", "1" }, &culprit)).pick.own.rule.variant);
    try t.expectEqual(pick.Kind.original, (try parse(arena, &.{ "model-hoarder", "pick", "--memory", "12GB", "--popular", "1", "--variant", "original" }, &culprit)).pick.own.rule.variant);
    try t.expectError(error.InvalidEndpoint, parse(arena, &.{ "model-hoarder", "add", "--endpoint", "https://h/x", "a/b" }, &culprit));
    try t.expectError(error.InvalidExclude, parse(arena, &.{ "model-hoarder", "pick", "--exclude", "nolab" }, &culprit));
    for ([_][]const u8{ "0", "x", "101", "" }) |bad| try t.expectError(error.InvalidCount, parse(arena, &.{ "model-hoarder", "pick", "--memory", "12.5GB", "--popular", bad }, &culprit));
    for ([_][]const []const u8{
        &.{ "--popular", "3" },
        &.{ "--memory", "32GB..12.5GB", "--popular", "3" },
        &.{ "--memory", "x", "--popular", "3" },
        &.{ "--memory", "12.5", "--popular", "3" },
        &.{ "--memory", "12.5PB", "--popular", "3" },
        &.{ "--memory", "12.5GB", "--resident", "12.5GB", "--popular", "3" },
    }) |args| try t.expectError(error.InvalidBand, parse(arena, try std.mem.concat(arena, []const u8, &.{ &.{ "model-hoarder", "pick" }, args }), &culprit));
    try t.expectError(error.InvalidRanking, parse(arena, &.{ "model-hoarder", "pick", "--memory", "12.5GB" }, &culprit));
    try t.expectError(error.InvalidRanking, parse(arena, &.{ "model-hoarder", "pick", "--memory", "12.5GB", "--popular", "3", "--best", "3" }, &culprit));
    try t.expectError(error.InvalidLabs, parse(arena, &.{ "model-hoarder", "pick", "--memory", "12.5GB", "--popular", "3", "--one-per-lab", "--top-labs", "2" }, &culprit));
    try t.expectError(error.NoBatch, parse(arena, &.{ "model-hoarder", "batch" }, &culprit));
    try t.expectError(error.ExtraArgument, parse(arena, &.{ "model-hoarder", "batch", "a", "b" }, &culprit));

    const o = (try parse(arena, &.{ "model-hoarder", "add", "a/b", "--progress", "quiet", "c/d:*.gguf", "--endpoint", "http://127.0.0.1:8080" }, &culprit)).add;
    try t.expectEqual(script.Progress.quiet, o.shared.progress);
    try t.expectEqualStrings("http://127.0.0.1:8080", o.shared.endpoint);
    try t.expectEqual(@as(usize, 2), o.own.len);
    try t.expectEqualStrings("c/d:*.gguf", o.own[1]);

    const p = (try parse(arena, &.{ "model-hoarder", "pick", "--resident", "12.5GB..32GB", "--best", "5", "--top-labs", "20", "--exclude", "a/b", "--exclude", "c/d", "--budget", "1.5TB" }, &culprit)).pick;
    try t.expectEqual(pick.Rule{ .lo = 12_500_000_000, .hi = 32_000_000_000, .hold = .resident, .variant = .gguf_q4_k_m, .by = .best, .count = 5, .labs = .{ .top_labs = 20 } }, p.own.rule);
    try t.expectEqual(@as(usize, 2), p.own.exclude.len);
    try t.expectEqual(@as(?u64, 1_500_000_000_000), p.shared.budget);
    // A batch's lines leave the shared options to the batch command.
    try t.expectError(error.BatchOption, parseJob(arena, &.{ "pick", "--memory", "12.5GB", "--popular", "3", "--budget", "1TB" }, &culprit));
    try t.expectError(error.BatchOption, parseJob(arena, &.{ "add", "--progress", "quiet", "a/b" }, &culprit));
    try t.expectError(error.BatchOption, parseJob(arena, &.{ "pick", "--memory", "12GB", "--popular", "1", "--variant", "mlx-8bit" }, &culprit));
    try t.expectError(error.NotInBatch, parseJob(arena, &.{ "set", "--memory", "12.5GB" }, &culprit));
    try t.expectEqual(@as(usize, 1), (try parseJob(arena, &.{ "add", "a/b@main" }, &culprit)).add.len);
    try t.expectEqual(pick.Labs.one_per_lab, (try parseJob(arena, &.{ "pick", "--memory", "32GB", "--popular", "3", "--one-per-lab" }, &culprit)).pick.rule.labs);
}

test "a GGUF's quantization is its largest group of files" {
    const t = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const f = struct {
        fn f(path: []const u8, size: u64) hub.File {
            return .{ .path = path, .size = size, .sha256 = null };
        }
    }.f;
    // A name with a wildcard is passed over, as its pattern would match more.
    try t.expectEqual(null, try quantFiles(arena, &.{f("*-Q4_K_M.gguf", 99)}, "Q4_K_M"));
    // A split model beside a draft head, an old copy, another quantization, and a layout.
    const split = try quantFiles(arena, &.{
        f("M-Q4_K_M/M-Q4_K_M-00001-of-00002.gguf", 50),
        f("M-Q4_K_M/M-Q4_K_M-00002-of-00002.gguf", 40),
        f("MTP/mtp-M-Q4_K_M.gguf", 5),
        f("Old_Support/M-Q4_K_M.gguf_file", 90),
        f("M-Q8_0.gguf", 200),
        f("layouts/M-Q4_K_M.layout.json", 1),
    }, "Q4_K_M");
    try t.expectEqualStrings("M-Q4_K_M/M-Q4_K_M-*-of-*.gguf", split.?.pattern);
    try t.expectEqual(@as(u64, 90), split.?.size);
    const one = try quantFiles(arena, &.{ f("M-Q4_K_M.gguf", 10), f("M-UD-Q4_K_M.gguf", 9) }, "Q4_K_M");
    try t.expectEqualStrings("M-Q4_K_M.gguf", one.?.pattern);
    try t.expectEqual(@as(?@TypeOf(one.?), null), try quantFiles(arena, &.{f("M-Q8_0.gguf", 1)}, "Q4_K_M"));
    // Another quantization, by its name.
    const q8 = try quantFiles(arena, &.{ f("M-Q4_K_M.gguf", 10), f("M-Q8_0.gguf", 20) }, "Q8_0");
    try t.expectEqualStrings("M-Q8_0.gguf", q8.?.pattern);
    try t.expectEqual(@as(u64, 20), q8.?.size);
}

test "a variant an earlier line took is taken; another variant of the model isn't" {
    const t = std.testing;
    var r: Run = undefined;
    r.taken = .empty;
    defer r.taken.deinit(t.allocator);
    try r.taken.append(t.allocator, .{ .repo = "u/m-GGUF", .files = &.{"M-Q4_K_M.gguf"} });
    try r.taken.append(t.allocator, .{ .repo = "u/q8-GGUF", .files = &.{"M-Q8_0.gguf"} });
    const gguf: pick.Choice = .{ .spec = .{ .owner = "u", .name = "m-GGUF" }, .kind = .gguf_q4_k_m, .size = 1, .memory = 1 };
    const mlx: pick.Choice = .{ .spec = .{ .owner = "mlx", .name = "m-4bit" }, .kind = .mlx_4bit, .size = 1, .memory = 1, .equivalents = &.{"lms/m-MLX-4bit"} };
    try t.expect(isTaken(&r, gguf, "U/M-gguf"));
    try t.expect(!isTaken(&r, mlx, "mlx/m-4bit"));
    // A GGUF repository counts only with the quantization chosen.
    try t.expect(!isTaken(&r, gguf, "u/q8-GGUF"));
    // The same variant from another uploader is taken.
    try r.taken.append(t.allocator, .{ .repo = "LMS/m-mlx-4bit", .files = null });
    try t.expect(isTaken(&r, mlx, "mlx/m-4bit"));
}

test "resident takes only models too big to hold whole, in either format" {
    const t = std.testing;
    const gb = 1_000_000_000;
    var found = [_]Evaluator.Variants{.{}};
    var e: Evaluator = .{
        .h = undefined,
        .arena = t.allocator,
        .cands = &.{},
        .found = &found,
        .list_buf = &.{},
        .listing_buf = &.{},
        .status = undefined,
        .stderr = undefined,
        .rule = .{ .hi = 12 * gb, .hold = .resident, .variant = .gguf_q4_k_m, .by = .popular, .count = 1 },
    };
    const set = struct {
        fn f(v: *Evaluator.Variants, kind: pick.Kind, hit: ?Evaluator.Hit) void {
            v.done[@backingInt(kind)] = true;
            v.hits[@backingInt(kind)] = hit;
        }
    }.f;
    const est: variants.shape.Estimate = .{ .resident = 4 * gb, .per_token = 100_000_000, .fit = undefined };
    const gguf: pick.Choice = .{ .spec = .{ .owner = "u", .name = "m-GGUF" }, .kind = .gguf_q4_k_m, .size = 10 * gb, .memory = 10 * gb };
    // A GGUF of 10 GB, with no MLX variant, fits whole in 12 GB.
    set(&found[0], .mlx_4bit, null);
    set(&found[0], .gguf_q4_k_m, .{ .choice = gguf, .est = est });
    try t.expectEqual(@as(?pick.Choice, null), try e.fit(0));
    // Whole, it's taken.
    e.rule.hold = .whole;
    try t.expectEqual(@as(u64, 10 * gb), (try e.fit(0)).?.memory);
    e.rule.hold = .resident;
    // At 20 GB it doesn't fit, so its 4 GB resident part is taken.
    var big = gguf;
    big.size = 20 * gb;
    set(&found[0], .gguf_q4_k_m, .{ .choice = big, .est = est });
    try t.expectEqual(@as(u64, 4 * gb), (try e.fit(0)).?.memory);
    // Unless the MLX of its bits fits whole.
    set(&found[0], .mlx_4bit, .{ .choice = .{ .spec = .{ .owner = "mlx", .name = "m-4bit" }, .size = 11 * gb, .memory = 11 * gb } });
    try t.expectEqual(@as(?pick.Choice, null), try e.fit(0));
    // A dense model's GGUF has no split, so it's never resident.
    set(&found[0], .mlx_4bit, null);
    set(&found[0], .gguf_q4_k_m, .{ .choice = big });
    try t.expectEqual(@as(?pick.Choice, null), try e.fit(0));
    // Q8_0 is weighed against the MLX 8-bit, not the 4-bit.
    e.rule.variant = .gguf_q8_0;
    var q8 = big;
    q8.kind = .gguf_q8_0;
    set(&found[0], .gguf_q8_0, .{ .choice = q8, .est = est });
    set(&found[0], .mlx_4bit, .{ .choice = .{ .spec = .{ .owner = "mlx", .name = "m-4bit" }, .size = 11 * gb, .memory = 11 * gb } });
    set(&found[0], .mlx_8bit, null);
    try t.expectEqual(@as(u64, 4 * gb), (try e.fit(0)).?.memory);
}

test "a selection's folder is labeled by its quantization" {
    const t = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]struct { []const []const u8, []const u8 }{
        .{ &.{"M-Q4_K_M/M-Q4_K_M-*-of-*.gguf"}, "q4_k_m" },
        .{ &.{ "UD-Q4_K_XL/*", "mmproj-BF16.gguf" }, "ud-q4_k_xl-mmproj" },
        .{ &.{"Qwen3-Coder-Next-Q4_K_M.gguf"}, "q4_k_m" },
        .{ &.{"Hy4-flash-Q4_K_M-0000?-of-00002.gguf"}, "q4_k_m" },
        .{ &.{"M-IQ2_XXS.gguf"}, "iq2_xxs" },
        .{ &.{"M-Q8_0.gguf"}, "q8_0" },
        .{ &.{"gpt-oss-120b-MXFP4-*.gguf"}, "mxfp4" },
    }) |c| try t.expectEqualStrings(c[1], try selectionLabel(arena, c[0]));
    const other = try selectionLabel(arena, &.{"weights/*.safetensors"});
    try t.expect(std.mem.startsWith(u8, other, "sel-") and script.isLabel(other));
}

test "sizes as options write them" {
    var buf: [32]u8 = undefined;
    for ([_]struct { u64, []const u8 }{ .{ 12_500_000_000, "12.5GB" }, .{ 32_000_000_000, "32GB" }, .{ 512_000_000_000, "512GB" } }) |c|
        try std.testing.expectEqualStrings(c[1], try std.fmt.bufPrint(&buf, "{f}", .{SizeLabel{ .bytes = c[0] }}));
}

test "a request past its deadline is abandoned" {
    const t = std.testing;
    const io = t.io;
    // A peer that takes the connection and never answers.
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    var arena_state: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var client: std.http.Client = .{ .allocator = t.allocator, .io = io };
    defer client.deinit();
    var waited: u64 = 0;
    const h: Hub = .{
        .io = io,
        .client = &client,
        .endpoint = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{server.socket.address.getPort()}),
        .authorization = null,
        .user_agent = "test",
        .timeout = .fromMilliseconds(200),
        .waited = &waited,
    };
    var buf: [64]u8 = undefined;
    try t.expectError(error.TimedOut, h.get(arena, "/stalls", &buf));
}

test "redirects never leave https" {
    const t = std.testing;
    const https = try std.Uri.parse("https://huggingface.co/a");
    try t.expect(Hub.mayRedirect(https, try std.Uri.parse("https://cdn.example/b")));
    try t.expect(!Hub.mayRedirect(https, try std.Uri.parse("http://cdn.example/b")));
    try t.expect(Hub.mayRedirect(try std.Uri.parse("http://127.0.0.1:1/a"), try std.Uri.parse("http://127.0.0.1:2/b")));
    try t.expect(!Hub.mayRedirect(try std.Uri.parse("http://127.0.0.1:1/a"), try std.Uri.parse("http://cdn.example/b")));
    try t.expect(Hub.mayRedirect(try std.Uri.parse("http://127.0.0.1:1/a"), try std.Uri.parse("https://cdn.example/b")));
}

test "a run's waits for 429s have a budget" {
    const t = std.testing;
    const io = t.io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    // A peer that answers 429, asking for a second's wait.
    const Peer = struct {
        fn serve(s: *Io.net.Server, sio: Io) Io.Cancelable!void {
            const stream = s.accept(sio) catch return;
            defer stream.close(sio);
            var recv: [4096]u8 = undefined;
            var send: [4096]u8 = undefined;
            var reader = stream.reader(sio, &recv);
            var writer = stream.writer(sio, &send);
            var http: std.http.Server = .init(&reader.interface, &writer.interface);
            var req = http.receiveHead() catch return;
            req.respond("", .{ .status = .too_many_requests, .extra_headers = &.{.{ .name = "retry-after", .value = "1" }} }) catch return;
        }
    };
    var group: Io.Group = .init;
    defer group.cancel(io);
    try group.concurrent(io, Peer.serve, .{ &server, io });
    var arena_state: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var client: std.http.Client = .{ .allocator = t.allocator, .io = io };
    defer client.deinit();
    // The run's budget is spent, so the 429 ends the request at once.
    var waited: u64 = Hub.max_total_wait_seconds;
    const h: Hub = .{
        .io = io,
        .client = &client,
        .endpoint = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{server.socket.address.getPort()}),
        .authorization = null,
        .user_agent = "test",
        .waited = &waited,
    };
    var buf: [64]u8 = undefined;
    try t.expectError(error.RateLimited, h.get(arena, "/busy", &buf));
    try t.expectEqual(Hub.max_total_wait_seconds, waited);
}

test "a value the index can't hold is left out, not the script" {
    const t = std.testing;
    var facts: script.Facts = @splat(null);
    facts[@backingInt(script.Fact.downloads)] = "11258999068426240";
    facts[@backingInt(script.Fact.quant)] = "4-bit";
    var err: Io.Writer.Allocating = .init(t.allocator);
    defer err.deinit();
    try keepFit(&err.writer, "lab/m", &facts);
    try t.expectEqual(@as(?[]const u8, null), facts[@backingInt(script.Fact.downloads)]);
    try t.expectEqualStrings("4-bit", facts[@backingInt(script.Fact.quant)].?);
    try t.expectEqualStrings("model-hoarder: lab/m: its downloads, 11258999068426240, left out of the index, as the index can't hold it\n", err.written());
}
