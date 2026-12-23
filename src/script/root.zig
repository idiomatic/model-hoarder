//! The download script: first each repository's index row and checksum
//! manifest; then per repository, a label, a `curl` line, and a check line,
//! each kind standing alone, so `grep '^curl'` or `grep -e '^command' -e '^sha256sum'` picks one. The `curl` line names each
//! part of the path once: braces make the repository and files URL globs, and
//! `-o '#1/#2'` joins them into the output path. The index lines keep a table
//! of the archive's repositories in its `README.md`. Others run the script, so
//! everything put in it is checked here, whatever the Hub or a batch said; the
//! format is in docs/download-script.md.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;

/// What curl shows while downloading.
pub const Progress = enum {
    /// curl's default meter: speed, time left, and bytes.
    meter,
    /// curl silent but for errors (`-sS`), and a line per file as it ends.
    quiet,
};

pub const Entry = struct {
    /// `OWNER/NAME`.
    repo: []const u8,
    /// The commit, lowercase hex.
    commit: [40]u8,
    /// The file's path in the repository; it goes to `OWNER/NAME/PATH`.
    file: []const u8,
    size: u64,
    /// Lowercase hex.
    sha256: [64]u8,
};

pub const Repo = struct {
    /// `OWNER/NAME`.
    id: []const u8,
    sha: [40]u8,
    files: usize,
    bytes: u64,
    gated: bool,
    /// What the index shows beyond its files, from `pick`.
    facts: Facts = @splat(null),
    /// Why it was picked, a comment above its download line; printable
    /// ASCII.
    note: ?[]const u8 = null,
};

pub const Header = struct {
    /// `http(s)://HOST[:PORT]`, which each URL starts with.
    endpoint: []const u8,
    version: []const u8,
    /// `YYYY-MM-DD`.
    date: []const u8,
    repos: []const Repo,
    /// Specs that failed, with why, written as comments.
    failures: []const []const u8 = &.{},
    /// The command that chose the repositories, as `pick --since 2026-07 ...`,
    /// then, for a batch, its lines, each as written; comments, printable
    /// ASCII.
    commands: []const []const u8 = &.{},
};

/// An index column from models.dev's benchmarks: entries named `name`
/// (ignoring case) at `version`, if given; the four reported for the most
/// models in December 2026, fixed so every script writes the same columns.
pub const Benchmark = struct {
    key: []const u8,
    header: []const u8,
    name: []const u8,
    version: ?[]const u8 = null,
};

pub const benchmarks = [_]Benchmark{
    .{ .key = "gpqa-diamond", .header = "GPQA", .name = "GPQA Diamond" },
    .{ .key = "swe-bench-verified", .header = "SWE-V", .name = "SWE-bench Verified" },
    .{ .key = "terminal-bench-2.1", .header = "TB 2.1", .name = "Terminal-Bench", .version = "2.1" },
    .{ .key = "hle", .header = "HLE", .name = "Humanity's Last Exam" },
};

/// What the index shows of a repository beyond its files, in its columns'
/// order.
pub const Fact = enum(u8) { format, quant, active, downloads, rank };

/// The facts' names: `Fact`'s, then each benchmark's key.
pub const fact_keys = blk: {
    const info = @typeInfo(Fact).@"enum";
    var keys: [info.field_names.len + benchmarks.len][]const u8 = undefined;
    for (info.field_names, info.field_values) |name, value| keys[value] = name;
    for (benchmarks, keys[info.field_names.len..]) |bm, *k| k.* = bm.key;
    break :blk keys;
};

/// Values by `fact_keys`' index; each passes `isFactValue`.
pub const Facts = [fact_keys.len]?[]const u8;

/// The longest fact value.
pub const max_fact_len = 16;

/// Whether `value` is safe in a table cell, an `awk -v`, and single quotes:
/// 1 to `max_fact_len` letters, digits, `._-#`, and inner spaces.
pub fn isFactValue(value: []const u8) bool {
    if (value.len == 0 or value.len > max_fact_len) return false;
    if (value[0] == ' ' or value[value.len - 1] == ' ') return false;
    for (value) |c| switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '.', '_', '-', '#', ' ' => {},
        else => return false,
    };
    return true;
}

/// Where curl reads the token for gated repositories: Hugging Face's own
/// token file, read by curl itself (8.3 or later) so the token never
/// appears in the script or on a command line.
pub const token_file = "$HOME/.cache/huggingface/token";

/// How to run the script, for someone who receives only the file.
const usage =
    \\# Run in the archive's root: sh SCRIPT. Needs sh, curl, grep, awk, and sha256sum or shasum.
    \\# Rerun to resume or finish; complete files are skipped. README.md lists the archive's repositories.
    \\# Check, here or on a copy: sha256sum -c */*.sha256 | grep -v ': OK$' (macOS before 15: shasum -a 256 -c); no output means all is well
    \\
;

/// How the index's header row starts, which finds the table; no quote,
/// backslash, or regular expression character but `|`, literal in `grep`'s
/// basic expressions.
const table_key = "| Model |";

/// The index's columns, as its header and separator rows; footnotes on the
/// headers explain them. "Model" carries none, as `table_key` finds the table.
const columns = blk: {
    var head: []const u8 = table_key ++ " Variant | Size (GB)[^ix-size] | Downloads[^ix-downloads] | Rank[^ix-rank] |";
    var sep: []const u8 = "|---|---|--:|--:|--:|";
    for (benchmarks) |b| {
        head = head ++ " " ++ b.header ++ "[^ix-benchmark] |";
        sep = sep ++ "--:|";
    }
    break :blk .{ head ++ " Status[^ix-status] |", sep ++ "---|" };
};

/// Written with the table when a script first adds it: a line above it, and
/// the headers' footnotes below it, after a blank line that ends the table.
/// No single quotes, as the script quotes them. After that, the file is the
/// user's: scripts change only the table's rows.
const before_table = [_][]const u8{
    "The table below is kept by the model-hoarder download scripts run in this folder: they add and update its rows, and leave the rest of this file alone. Each model links to the commit kept in OWNER/NAME/.",
    "",
};
const after_table = [_][]const u8{
    "",
    "[^ix-size]: On disk; for a mixture-of-experts model, the GB used per token follows in parentheses.",
    "[^ix-downloads]: Recent downloads of the model from its own Hugging Face repositories, not counting quantizations.",
    "[^ix-rank]: Its rank by score among models of its size: the band of memory it was picked for, by its upper bound, and its place there among the models with scores from the benchmarks models.dev lists.",
    "[^ix-benchmark]: GPQA Diamond, SWE-bench Verified, Terminal-Bench 2.1, and Humanity’s Last Exam (HLE), as models.dev reports them, in percent.",
    "[^ix-status]: Planned until a script has downloaded its files and checked them, then verified or failed, with the date.",
};

/// Shell functions the index lines use, each one line so `grep '^ix'` keeps
/// them; each writes `README.md.tmp` and renames it over `README.md`.
/// `ixtable` adds the table's header, a line above it, and its footnotes if
/// no line starts with `table_key`, after the file's text, ended with a
/// newline if it lacks one (`awk 1`), or a title if the file is empty or
/// missing. Rows are the lines starting with `|` after the header and
/// separator; `ixadd` and `ixcheck` match only those. `ixadd OWNER/NAME
/// COMMIT ROW` replaces the repository's row where it stands, keeping its
/// status at the same commit, else `planned`; or inserts it before the first
/// row larger on disk. `ixcheck OWNER/NAME STATUS` sets the row's status from
/// the check's `grep -v ': OK$'`: `verified` for 1, as it printed nothing,
/// else `failed`. The check line calls it with `2>/dev/null`, so the check
/// runs alone silently.
const prelude = blk: {
    @setEvalBranchQuota(10_000);
    var lines: []const u8 = "";
    for (before_table ++ columns ++ after_table) |l| {
        if (std.mem.indexOfScalar(u8, l, '\'') != null) @compileError("a single quote in the index's notes");
        lines = lines ++ " '" ++ l ++ "'";
    }
    // In awk, `t` is 1 on the table's separator and 2 in its rows.
    break :blk
    \\command -v sha256sum >/dev/null || sha256sum() { shasum -a 256 "$@"; }
    \\ixtable() { grep -q '^
    ++ table_key ++
        \\' README.md 2>/dev/null && return; { if [ -s README.md ]; then awk 1 README.md; else echo '# Model archive'; fi; printf '%s\n' ''
    ++ lines ++ "; } > README.md.tmp && mv README.md.tmp README.md; }\n" ++
        \\ixadd() { ixtable; awk -v k="| [$1](" -v c="/tree/$2)" -v r="$3" 'function z(x, a) { split(x, a, "|"); return a[4] + 0 } FNR == 1 { t = 0 } index($0, "
    ++ table_key ++
        \\") == 1 { t = 1; if (NR > FNR) print; next } t == 1 { t = 2; if (NR > FNR) print; next } t == 2 && !/^\|/ { t = 0; if (NR > FNR && !e && !d) { print r " | planned |"; d = 1 } } NR == FNR { if (t == 2 && index($0, k) == 1) e = 1; next } t == 2 && index($0, k) == 1 { n = split($0, a, "|"); print r " |" (index($0, c) ? a[n - 1] : " planned ") "|"; next } t == 2 && !e && !d && z($0) > z(r) { print r " | planned |"; d = 1 } { print } END { if (t == 2 && !e && !d) print r " | planned |" }' README.md README.md > README.md.tmp && mv README.md.tmp README.md; }
        \\ixcheck() { [ -f README.md ] || return 0; if [ "$2" = 1 ]; then ixs=verified; else ixs=failed; fi; awk -v k="| [$1](" -v s=" $ixs $(date +%F) " 'index($0, "
    ++ table_key ++
        \\") == 1 { t = 1; print; next } t == 1 { t = 2; print; next } t == 2 && !/^\|/ { t = 0 } t == 2 && index($0, k) == 1 { n = split($0, a, "|"); a[n - 1] = s; o = ""; for (i = 1; i < n; i++) o = o a[i] "|"; $0 = o } { print }' README.md > README.md.tmp && mv README.md.tmp README.md; }
        \\
    ;
};

/// Whether `path` is safe as a relative path on the downloader's disk and
/// inside single quotes in a shell, a curl URL glob, and a `sha256sum -c`
/// line: segments of letters, digits, and `._+-=@`, none empty, `.`, or
/// `..`. A comma would split a glob into several URLs.
pub fn isSafePath(path: []const u8) bool {
    if (path.len == 0) return false;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return false;
        for (seg) |c| switch (c) {
            'a'...'z', 'A'...'Z', '0'...'9', '.', '_', '+', '-', '=', '@' => {},
            else => return false,
        };
    }
    return true;
}

/// Whether `id` is `OWNER/NAME`: a safe path of exactly two segments.
fn isRepoId(id: []const u8) bool {
    return isSafePath(id) and std.mem.count(u8, id, "/") == 1;
}

/// Whether `endpoint` is safe inside single quotes, outside curl's URL
/// globs, and in a Markdown link in a table: `http` or `https`, then
/// printable ASCII with no quote, backslash, space, glob character
/// (`{}[],`), `|`, parenthesis, or path.
pub fn isSafeEndpoint(endpoint: []const u8) bool {
    const rest = if (std.mem.startsWith(u8, endpoint, "https://")) endpoint[8..] else if (std.mem.startsWith(u8, endpoint, "http://")) endpoint[7..] else return false;
    if (rest.len == 0) return false;
    for (rest) |c| if (c <= ' ' or c > '~' or std.mem.indexOfScalar(u8, "'\"\\{}[],/|()", c) != null) return false;
    return true;
}

/// Whether `text` is safe on one comment line: printable ASCII.
fn isComment(text: []const u8) bool {
    for (text) |c| if (c < ' ' or c > '~') return false;
    return true;
}

fn isHex(text: []const u8) bool {
    for (text) |c| switch (c) {
        '0'...'9', 'a'...'f' => {},
        else => return false,
    };
    return true;
}

/// `bytes` in GB, one decimal: the one unit the script uses.
pub fn gb(bytes: u64) Gb {
    return .{ .bytes = bytes };
}

pub const Gb = struct {
    bytes: u64,
    /// Without the unit, as in a column whose header names it.
    bare: bool = false,
    pub fn format(self: Gb, w: *Io.Writer) Io.Writer.Error!void {
        const tenths = (self.bytes +| 50_000_000) / 100_000_000;
        try w.print("{d}.{d}{s}", .{ tenths / 10, tenths % 10, if (self.bare) "" else " GB" });
    }
};

pub const WriteError = Io.Writer.Error || error{UnsafeEntry};

/// The most transfers `parallel` may ask curl for at once.
pub const max_parallel = 64;

/// Writes the script. The endpoint must pass `isSafeEndpoint`, every
/// repository id `isRepoId`, every file `isSafePath`, and every fact
/// `isFactValue`; and entries must come grouped by repository, in
/// `header.repos`' order, each at its repository's commit. A call that
/// breaks one is a bug in the caller, and fails here with `UnsafeEntry`
/// before anything is written.
/// With `parallel` above 1, each repository's files are one `curl -Z` line,
/// fetched that many at a time; with 1, each file is its own `curl` line.
pub fn write(w: *Io.Writer, header: Header, entries: []const Entry, progress: Progress, parallel: u16) WriteError!void {
    if (!isSafeEndpoint(header.endpoint)) return error.UnsafeEntry;
    for (entries) |e| if (!isRepoId(e.repo) or !isSafePath(e.file) or !isHex(&e.commit) or !isHex(&e.sha256)) return error.UnsafeEntry;
    for (header.repos) |r| {
        if (!isRepoId(r.id) or !isHex(&r.sha)) return error.UnsafeEntry;
        if (r.note) |n| if (!isComment(n)) return error.UnsafeEntry;
        for (r.facts) |f| if (f) |v| if (!isFactValue(v)) return error.UnsafeEntry;
    }
    for (header.commands) |c| if (!isComment(c)) return error.UnsafeEntry;
    var consumed: usize = 0;
    for (header.repos) |r| _ = repoEntries(entries, &consumed, r);
    if (consumed != entries.len) return error.UnsafeEntry;
    var total: u64 = 0;
    for (entries) |e| total +|= e.size;
    try w.print("# model-hoarder {s}, {s}: {d} repositories, {d} files, {f}\n", .{ header.version, header.date, header.repos.len, entries.len, gb(total) });
    for (header.commands, 0..) |c, i| try w.print("{s}{s}\n", .{ if (i == 0) "# made by: model-hoarder " else "#   ", c });
    try w.writeAll(usage);
    for (header.failures) |f| try w.print("# failed: {s}\n", .{f});
    for (header.repos) |r| if (r.gated) {
        try w.print("# Gated repositories need curl 8.3 or later, your Hugging Face token in {s}, and their terms accepted on huggingface.co.\n", .{token_file});
        break;
    };
    try w.writeAll(prelude);
    try w.writeByte('\n');
    // First, each repository's row, and the manifest its files must match.
    var start: usize = 0;
    for (header.repos) |r| {
        const group = repoEntries(entries, &start, r);
        try writeRow(w, header.endpoint, r);
        if (group.len == 0) continue;
        try w.print("mkdir -p '{s}' && printf '%s\\n'", .{r.id[0..std.mem.indexOfScalar(u8, r.id, '/').?]});
        for (group) |e| try w.print(" '{s}  {s}/{s}'", .{ &e.sha256, e.repo, e.file });
        try w.print(" > '{s}.sha256'\n", .{r.id});
    }

    start = 0;
    for (header.repos) |r| {
        const group = repoEntries(entries, &start, r);
        if (group.len == 0) continue;
        try w.writeByte('\n');
        if (r.note) |n| try w.print("# {s}\n", .{n});
        try w.print("echo '{s}: {d} files, {f}{s}'\n", .{ r.id, r.files, gb(r.bytes), if (r.gated) ", gated" else "" });
        if (parallel <= 1) {
            for (group) |e| {
                try writeCurl(w, progress, r.gated, 1);
                try w.print(" -o '#1/#2' '{s}/{{{s}}}/resolve/{s}/{{{s}}}'\n", .{ header.endpoint, r.id, &r.sha, e.file });
            }
        } else {
            try writeCurl(w, progress, r.gated, parallel);
            try w.print(" -o '#1/#2' '{s}/{{{s}}}/resolve/{s}/{{", .{ header.endpoint, r.id, &r.sha });
            for (group, 0..) |e, i| try w.print("{s}{s}", .{ if (i > 0) "," else "", e.file });
            try w.writeAll("}'\n");
        }
        try w.print("sha256sum -c '{s}.sha256' 2>&1 | grep -v ': OK$'; ixcheck '{s}' $? 2>/dev/null\n", .{ r.id, r.id });
    }
}

/// The entries of `r`, from `start.*` on, moving `start.*` past them.
fn repoEntries(entries: []const Entry, start: *usize, r: Repo) []const Entry {
    var end = start.*;
    while (end < entries.len and std.mem.eql(u8, entries[end].repo, r.id) and std.mem.eql(u8, &entries[end].commit, &r.sha)) end += 1;
    defer start.* = end;
    return entries[start.*..end];
}

/// `ixadd OWNER/NAME COMMIT ROW`, ROW being the row's cells but its status.
fn writeRow(w: *Io.Writer, endpoint: []const u8, r: Repo) Io.Writer.Error!void {
    const f = r.facts;
    try w.print("ixadd '{s}' '{s}' '| [{s}]({s}/{s}/tree/{s}) | {s}{s}{s} | {f}", .{
        r.id,                                  &r.sha,                                                                                      r.id,                                 endpoint,                             r.id, &r.sha,
        f[@backingInt(Fact.format)] orelse "", if (f[@backingInt(Fact.format)] != null and f[@backingInt(Fact.quant)] != null) " " else "", f[@backingInt(Fact.quant)] orelse "", Gb{ .bytes = r.bytes, .bare = true },
    });
    if (f[@backingInt(Fact.active)]) |a| try w.print(" ({s})", .{a});
    for (f[@backingInt(Fact.downloads)..]) |v| try w.print(" | {s}", .{v orelse ""});
    try w.writeAll("'\n");
}

/// `curl` and its options, up to the output and URL.
fn writeCurl(w: *Io.Writer, progress: Progress, gated: bool, parallel: u16) Io.Writer.Error!void {
    try w.writeAll("curl");
    if (parallel > 1) try w.print(" -Z --parallel-max {d}", .{parallel});
    try w.writeAll(" -fL -C - --create-dirs");
    switch (progress) {
        .meter => {},
        .quiet => try w.writeAll(" -sS -w '%{response_code} %{filename_effective}\\n'"),
    }
    if (gated) try w.writeAll(" --variable \"tok@" ++ token_file ++ "\" --expand-header 'Authorization: Bearer {{tok:trim}}'");
}

const sample_commit = "71034c5d8bde858ff824298bdedc65515b97d2b9".*;
const sample_sha = "8111d5afb0715dbf5a31396d31432cb56370ba23f6650a035ea0fc8a20b4e500".*;

test "writes the script" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var facts: Facts = @splat(null);
    facts[@backingInt(Fact.format)] = "GGUF";
    facts[@backingInt(Fact.quant)] = "Q4_K_M";
    facts[@backingInt(Fact.active)] = "0.2";
    facts[@backingInt(Fact.rank)] = "12.5GB #2";
    facts[fact_keys.len - 1] = "41.2";
    const repos = [_]Repo{.{ .id = "o/n", .sha = sample_commit, .files = 2, .bytes = 1_250_000_000, .gated = true, .facts = facts }};
    const entries = [_]Entry{
        .{ .repo = "o/n", .commit = sample_commit, .file = "a.json", .size = 250_000_000, .sha256 = sample_sha },
        .{ .repo = "o/n", .commit = sample_commit, .file = "d/b.gguf", .size = 1_000_000_000, .sha256 = sample_sha },
    };
    try write(&out.writer, .{ .endpoint = "https://huggingface.co", .version = "0.0.0", .date = "2026-12-22", .repos = &repos, .failures = &.{"x/y: not found"} }, &entries, .meter, 4);
    try testing.expectEqualStrings(
        \\# model-hoarder 0.0.0, 2026-12-22: 1 repositories, 2 files, 1.3 GB
        \\# Run in the archive's root: sh SCRIPT. Needs sh, curl, grep, awk, and sha256sum or shasum.
        \\# Rerun to resume or finish; complete files are skipped. README.md lists the archive's repositories.
        \\# Check, here or on a copy: sha256sum -c */*.sha256 | grep -v ': OK$' (macOS before 15: shasum -a 256 -c); no output means all is well
        \\# failed: x/y: not found
        \\# Gated repositories need curl 8.3 or later, your Hugging Face token in $HOME/.cache/huggingface/token, and their terms accepted on huggingface.co.
        \\
    ++ prelude ++
        \\
        \\ixadd 'o/n' '71034c5d8bde858ff824298bdedc65515b97d2b9' '| [o/n](https://huggingface.co/o/n/tree/71034c5d8bde858ff824298bdedc65515b97d2b9) | GGUF Q4_K_M | 1.3 (0.2) |  | 12.5GB #2 |  |  |  | 41.2'
        \\mkdir -p 'o' && printf '%s\n' '8111d5afb0715dbf5a31396d31432cb56370ba23f6650a035ea0fc8a20b4e500  o/n/a.json' '8111d5afb0715dbf5a31396d31432cb56370ba23f6650a035ea0fc8a20b4e500  o/n/d/b.gguf' > 'o/n.sha256'
        \\
        \\echo 'o/n: 2 files, 1.3 GB, gated'
        \\curl -Z --parallel-max 4 -fL -C - --create-dirs --variable "tok@$HOME/.cache/huggingface/token" --expand-header 'Authorization: Bearer {{tok:trim}}' -o '#1/#2' 'https://huggingface.co/{o/n}/resolve/71034c5d8bde858ff824298bdedc65515b97d2b9/{a.json,d/b.gguf}'
        \\sha256sum -c 'o/n.sha256' 2>&1 | grep -v ': OK$'; ixcheck 'o/n' $? 2>/dev/null
        \\
    , out.written());
}

test "one curl line per file with parallel 1; quiet prints a line per file" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const repos = [_]Repo{.{ .id = "o/n", .sha = sample_commit, .files = 2, .bytes = 2, .gated = false }};
    const entries = [_]Entry{
        .{ .repo = "o/n", .commit = sample_commit, .file = "a", .size = 1, .sha256 = sample_sha },
        .{ .repo = "o/n", .commit = sample_commit, .file = "b", .size = 1, .sha256 = sample_sha },
    };
    try write(&out.writer, .{ .endpoint = "https://h", .version = "0", .date = "d", .repos = &repos }, &entries, .quiet, 1);
    const s = out.written();
    try testing.expect(std.mem.indexOf(u8, s, "\ncurl -fL -C - --create-dirs -sS -w '%{response_code} %{filename_effective}\\n' -o '#1/#2' 'https://h/{o/n}/resolve/71034c5d8bde858ff824298bdedc65515b97d2b9/{a}'\n") != null);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, s, "\ncurl "));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, s, "\nmkdir -p 'o' && printf "));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, s, "\nsha256sum -c 'o/n.sha256' 2>&1 | grep -v ': OK$'; ixcheck 'o/n' $? 2>/dev/null\n"));
}

test "refuses unsafe paths, URLs, and facts" {
    for ([_][]const u8{ "", "/a", "a/", "a//b", "a/../b", "./a", "a/.", "a b", "a'b", "a\\b", "a\nb", "a$b", "a;b", "a\"b", "a`b", "é", "a,b", "a{b}", "a[1]", "a|b" }) |bad| {
        try testing.expect(!isSafePath(bad));
    }
    for ([_][]const u8{ "o/n/a.json", "o/n/UD-Q4_K_XL/x-00001-of-00002.gguf", "o/n/.gitattributes", "o/n/a+b=c@d" }) |good| {
        try testing.expect(isSafePath(good));
    }
    try testing.expect(isSafeEndpoint("https://huggingface.co"));
    try testing.expect(isSafeEndpoint("http://127.0.0.1:8080"));
    for ([_][]const u8{ "ftp://x", "https://", "https://x/", "https://x'", "https://a b", "https://{a,b}", "https://a|b", "https://a)b" }) |bad| try testing.expect(!isSafeEndpoint(bad));
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const entries = [_]Entry{.{ .repo = "o/n", .commit = sample_commit, .file = "'; rm -rf ~; '", .size = 1, .sha256 = sample_sha }};
    try testing.expectError(error.UnsafeEntry, write(&out.writer, .{ .endpoint = "https://h", .version = "0", .date = "d", .repos = &.{} }, &entries, .meter, 1));
    var facts: Facts = @splat(null);
    facts[0] = "a'b";
    const repos = [_]Repo{.{ .id = "o/n", .sha = sample_commit, .files = 0, .bytes = 0, .gated = false, .facts = facts }};
    try testing.expectError(error.UnsafeEntry, write(&out.writer, .{ .endpoint = "https://h", .version = "0", .date = "d", .repos = &repos }, &.{}, .meter, 1));
    try testing.expectEqual(@as(usize, 0), out.written().len);
}

test "refuses entries out of the repositories' order, and ids without one slash" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const header: Header = .{ .endpoint = "https://h", .version = "0", .date = "d", .repos = &.{
        .{ .id = "o/a", .sha = sample_commit, .files = 1, .bytes = 1, .gated = false },
        .{ .id = "o/b", .sha = sample_commit, .files = 1, .bytes = 1, .gated = false },
    } };
    const a: Entry = .{ .repo = "o/a", .commit = sample_commit, .file = "f", .size = 1, .sha256 = sample_sha };
    const b: Entry = .{ .repo = "o/b", .commit = sample_commit, .file = "f", .size = 1, .sha256 = sample_sha };
    try write(&out.writer, header, &.{ a, b }, .meter, 1);
    out.clearRetainingCapacity();
    try testing.expectError(error.UnsafeEntry, write(&out.writer, header, &.{ b, a }, .meter, 1));
    try testing.expectError(error.UnsafeEntry, write(&out.writer, header, &.{ a, b, a }, .meter, 1));
    var other = a;
    other.commit = "0e9e39f249a16976918f6564b8830bc894c89659".*;
    try testing.expectError(error.UnsafeEntry, write(&out.writer, header, &.{ other, b }, .meter, 1));
    for ([_][]const u8{ "o", "o/n/x" }) |id| {
        const repos = [_]Repo{.{ .id = id, .sha = sample_commit, .files = 0, .bytes = 0, .gated = false }};
        try testing.expectError(error.UnsafeEntry, write(&out.writer, .{ .endpoint = "https://h", .version = "0", .date = "d", .repos = &repos }, &.{}, .meter, 1));
    }
    try testing.expectEqual(@as(usize, 0), out.written().len);
}

test "formats GB" {
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("0.0 GB", try std.fmt.bufPrint(&buf, "{f}", .{gb(0)}));
    try testing.expectEqualStrings("0.0 GB", try std.fmt.bufPrint(&buf, "{f}", .{gb(49_999_999)}));
    try testing.expectEqualStrings("0.1 GB", try std.fmt.bufPrint(&buf, "{f}", .{gb(50_000_000)}));
    try testing.expectEqualStrings("15.9 GB", try std.fmt.bufPrint(&buf, "{f}", .{gb(15_920_000_000)}));
    try testing.expectEqualStrings("15.9", try std.fmt.bufPrint(&buf, "{f}", .{Gb{ .bytes = 15_920_000_000, .bare = true }}));
    try testing.expectEqualStrings("18446744073.7 GB", try std.fmt.bufPrint(&buf, "{f}", .{gb(std.math.maxInt(u64))}));
}

fn fuzzPath(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [256]u8 = undefined;
    const len = smith.slice(&buf);
    const path = buf[0..len];
    if (!isSafePath(path)) return;
    // Whatever passes can't leave the archive or the shell's quotes.
    try testing.expect(path[0] != '/');
    try testing.expect(std.mem.indexOfAny(u8, path, "'\\\"$`;&|<>(){}[]*?, \t\r\n") == null);
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| try testing.expect(seg.len > 0 and !std.mem.eql(u8, seg, "..") and !std.mem.eql(u8, seg, "."));
}

// Untrusted input: file paths from the Hub's listing.
test "fuzz: arbitrary paths" {
    try std.testing.fuzz({}, fuzzPath, .{ .corpus = &.{ "o/n/a.gguf", "o/n/../../x", "o/n/a'b", "o/n//a" } });
}

test "fact values safe in a cell and in quotes" {
    for ([_][]const u8{ "32GB #1", "12.5GB #10", "Q4_K_M", "0.5" }) |good| try std.testing.expect(isFactValue(good));
    for ([_][]const u8{ "", " 1", "1 ", "a|b", "a'b", "a\\b", "a\tb", "12345678901234567" }) |bad| try std.testing.expect(!isFactValue(bad));
}
