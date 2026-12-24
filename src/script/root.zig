//! The download script: a prelude of shell functions, then the plan as data:
//! a `want` line per repository, its row in the archive's `README.md`; then a
//! `hoard` line per repository, its manifest below it, which downloads into
//! `.hoard/`, checks, and moves the repository into place. Others run the
//! script, so everything put in it is checked here, whatever the Hub or a
//! batch said; the format is in docs/download-script.md.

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
    /// For a selection of its files, as a GGUF quantization, the name of
    /// its folder's selection, `OWNER/NAME@LABEL`, so selections of one
    /// repository don't share a folder; `isLabel`.
    label: ?[]const u8 = null,
};

/// Whether `label` is safe after `@` in a folder's name, in a shell, a sed
/// address, and a Markdown link: 1 to 32 lowercase letters, digits, `_`,
/// and `-`.
pub fn isLabel(label: []const u8) bool {
    if (label.len == 0 or label.len > 32) return false;
    for (label) |c| switch (c) {
        'a'...'z', '0'...'9', '_', '-' => {},
        else => return false,
    };
    return true;
}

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
pub const Fact = enum(u8) { format, quant, io, active, downloads, rank };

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
/// 1 to `max_fact_len` bytes of letters, digits, `._-#`, inner spaces, and
/// `→` (U+2192), modalities' arrow, the one character outside ASCII.
pub fn isFactValue(value: []const u8) bool {
    if (value.len == 0 or value.len > max_fact_len) return false;
    if (value[0] == ' ' or value[value.len - 1] == ' ') return false;
    var i: usize = 0;
    while (i < value.len) : (i += 1) switch (value[i]) {
        'a'...'z', 'A'...'Z', '0'...'9', '.', '_', '-', '#', ' ' => {},
        0xe2 => {
            if (!std.mem.startsWith(u8, value[i..], "\u{2192}")) return false;
            i += 2;
        },
        else => return false,
    };
    return true;
}

/// Where curl reads the token for gated repositories: Hugging Face's own
/// token file, read by curl itself (8.3 or later) so the token never
/// appears in the script or on a command line.
pub const token_file = "${HF_HOME:-$HOME/.cache/huggingface}/token";

/// The script's first line: it's written by model-hoarder, so an edit is lost
/// when it's written again, and a reader or tool knows not to change it.
pub const notice = "# Code generated by model-hoarder. DO NOT EDIT.\n";

/// How to run the script, for someone who receives only the file.
const usage =
    \\# Run in the archive's root: sh SCRIPT; rerun to resume. Check: sha256sum -c */*.sha256 | grep -v ': OK$'
    \\
;

/// The index's header and separator rows, appended unless a line starts the
/// same, so a README holding the table doesn't get them twice; no single
/// quotes, as the script quotes them.
const columns = blk: {
    var head: []const u8 = "| Model | Variant | I/O | Size (GB) | Downloads | Rank |";
    var sep: []const u8 = "|---|---|---|--:|--:|--:|";
    for (benchmarks) |b| {
        head = head ++ " " ++ b.header ++ " |";
        sep = sep ++ "--:|";
    }
    if (std.mem.indexOfScalar(u8, head, '\'') != null) @compileError("a single quote in the index's header");
    break :blk "grep -sqF '| Model |' $rdme||echo '\n" ++ head ++ " Status |\n" ++ sep ++ "---|'>>$rdme\n";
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

/// Whether `id` is `OWNER/NAME`: a safe path of exactly two segments,
/// neither starting with `-` or `.`, so neither reads as an option to
/// `mkdir` or a hidden folder.
fn isRepoId(id: []const u8) bool {
    if (!isSafePath(id) or std.mem.count(u8, id, "/") != 1) return false;
    const slash = std.mem.indexOfScalar(u8, id, '/').?;
    for ([_]u8{ id[0], id[slash + 1] }) |c| if (c == '-' or c == '.') return false;
    return true;
}

/// Whether `url` is an endpoint: `https`, or `http` only on loopback, as a
/// token sent there would cross the network in the clear; then a host of
/// letters, digits, `.`, and `-`, so no `@` can name another host, and an
/// optional port; no path, so the Hub's paths follow it. Safe, so, inside
/// single quotes, outside curl's URL globs, and in a Markdown link.
pub fn isEndpoint(url: []const u8) bool {
    const rest = if (std.mem.startsWith(u8, url, "https://")) url[8..] else if (std.mem.startsWith(u8, url, "http://")) url[7..] else return false;
    const colon = std.mem.indexOfScalar(u8, rest, ':');
    const h = rest[0 .. colon orelse rest.len];
    if (h.len == 0 or h.len > 253) return false;
    for (h) |c| if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '-') return false;
    if (colon) |c| _ = std.fmt.parseInt(u16, rest[c + 1 ..], 10) catch return false;
    if (std.mem.startsWith(u8, url, "http://") and !std.mem.eql(u8, h, "127.0.0.1")) return false;
    return true;
}

/// An endpoint's host, with its port.
fn host(endpoint: []const u8) []const u8 {
    return endpoint[std.mem.indexOf(u8, endpoint, "://").? + 3 ..];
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
    pub fn format(self: Gb, w: *Io.Writer) Io.Writer.Error!void {
        try w.print("{f} GB", .{GbNumber{ .bytes = self.bytes }});
    }
};

/// `bytes` in GB, one decimal, without the unit, as in a column whose header
/// names it.
pub const GbNumber = struct {
    bytes: u64,
    pub fn format(self: GbNumber, w: *Io.Writer) Io.Writer.Error!void {
        const tenths = (self.bytes +| 50_000_000) / 100_000_000;
        try w.print("{d}.{d}", .{ tenths / 10, tenths % 10 });
    }
};

pub const WriteError = Io.Writer.Error || error{UnsafeEntry};

/// The most transfers `parallel` may ask curl for at once.
pub const max_parallel = 64;

/// Writes the script. The endpoint must pass `isEndpoint`, every
/// repository id `isRepoId`, every file `isSafePath`, and every fact
/// `isFactValue`; and entries must come grouped by repository, in
/// `header.repos`' order, each at its repository's commit. A call that
/// breaks one is a bug in the caller, and fails here with `UnsafeEntry`
/// before anything is written. `hoard` fetches `parallel` files at a time.
pub fn write(w: *Io.Writer, header: Header, entries: []const Entry, progress: Progress, parallel: u16) WriteError!void {
    if (!isEndpoint(header.endpoint)) return error.UnsafeEntry;
    for (entries) |e| if (!isRepoId(e.repo) or !isSafePath(e.file) or !isHex(&e.commit) or !isHex(&e.sha256)) return error.UnsafeEntry;
    for (header.repos) |r| {
        if (!isRepoId(r.id) or !isHex(&r.sha)) return error.UnsafeEntry;
        if (r.note) |n| if (!isComment(n)) return error.UnsafeEntry;
        if (r.label) |l| if (!isLabel(l)) return error.UnsafeEntry;
        for (r.facts) |f| if (f) |v| if (!isFactValue(v)) return error.UnsafeEntry;
    }
    for (header.commands) |c| if (!isComment(c)) return error.UnsafeEntry;
    for (header.failures) |f| if (!isComment(f)) return error.UnsafeEntry;
    var consumed: usize = 0;
    for (header.repos) |r| _ = repoEntries(entries, &consumed, r);
    if (consumed != entries.len) return error.UnsafeEntry;
    var total: u64 = 0;
    for (entries) |e| total +|= e.size;
    var gated = false;
    for (header.repos) |r| gated = gated or r.gated;
    try w.writeAll(notice);
    try w.print("# model-hoarder {s}, {s}: {d} repositories, {d} files, {f}\n", .{ header.version, header.date, header.repos.len, entries.len, gb(total) });
    for (header.commands, 0..) |c, i| try w.print("{s}{s}{s}\n", .{ if (i == 0) "# " else "#   ", c, if (i == 0 and header.commands.len > 1) ":" else "" });
    try w.writeAll(usage);
    for (header.failures) |f| try w.print("# failed: {s}\n", .{f});
    if (gated) try w.print("# Gated repositories need curl 8.3 or later, your Hugging Face token in $HF_HOME/token, else ~/.cache/huggingface/token, and their terms accepted on {s}.\n", .{host(header.endpoint)});
    try writePrelude(w, header.endpoint, progress, parallel, gated);
    // The plan: first the index's rows, each under why it was picked.
    try w.writeAll("\n" ++ columns);
    var start: usize = 0;
    for (header.repos) |r| {
        _ = repoEntries(entries, &start, r);
        if (r.note) |n| try w.print("# {s}\n", .{n});
        try writeRow(w, r);
    }
    // Then each repository's download, its manifest below it.
    start = 0;
    for (header.repos) |r| {
        const group = repoEntries(entries, &start, r);
        if (group.len == 0) continue;
        try w.print("\nhoard '{f}' '{s}' <<'EOF'\n", .{ Folder{ .r = r }, &r.sha });
        for (group) |e| try w.print("{s}  {f}/{s}\n", .{ &e.sha256, Folder{ .r = r }, e.file });
        try w.writeAll("EOF\n");
    }
    try w.writeAll("\nexit ${failed-0}\n");
}

/// The entries of `r`, from `start.*` on, moving `start.*` past them.
fn repoEntries(entries: []const Entry, start: *usize, r: Repo) []const Entry {
    var end = start.*;
    while (end < entries.len and std.mem.eql(u8, entries[end].repo, r.id) and std.mem.eql(u8, &entries[end].commit, &r.sha)) end += 1;
    defer start.* = end;
    return entries[start.*..end];
}

/// A repository's folder: `OWNER/NAME`, or for a selection, `@LABEL` after.
const Folder = struct {
    r: Repo,
    pub fn format(self: Folder, w: *Io.Writer) Io.Writer.Error!void {
        try w.writeAll(self.r.id);
        if (self.r.label) |l| try w.print("@{s}", .{l});
    }
};

/// `want FOLDER COMMIT CELLS`: the repository's index row, but its link and
/// status, which `want` adds.
fn writeRow(w: *Io.Writer, r: Repo) Io.Writer.Error!void {
    const f = r.facts;
    try w.print("want '{f}' '{s}' '{s}{s}{s} | {s} | {f}", .{
        Folder{ .r = r },                      &r.sha,
        f[@backingInt(Fact.format)] orelse "", if (f[@backingInt(Fact.format)] != null and f[@backingInt(Fact.quant)] != null) " " else "",
        f[@backingInt(Fact.quant)] orelse "",  f[@backingInt(Fact.io)] orelse "",
        GbNumber{ .bytes = r.bytes },
    });
    if (f[@backingInt(Fact.active)]) |a| try w.print(" ({s})", .{a});
    for (f[@backingInt(Fact.downloads)..]) |v| try w.print(" | {s}", .{v orelse ""});
    try w.writeAll("'\n");
}

/// The prelude, four lines. `hub` is the endpoint; `rdme`, the index's
/// file; `h`, where downloads are staged. `want OWNER/NAME COMMIT CELLS`
/// appends the repository's row, linked at COMMIT, `wanted`, to `README.md`
/// unless a line holds COMMIT. `hoard OWNER/NAME COMMIT`, its manifest on
/// stdin, kept in `n`: skips a repository whose manifest in place is the
/// same; else removes a staged copy whose manifest differs, stages `n` as
/// `$h/OWNER/NAME.sha256`, fetches the files it lists into `$h/`, with one
/// `curl -Z` (the repository and files URL globs, which `-o '#1/#2'` joins
/// into the output path), checks them against it, printing only what isn't
/// OK, and on success marks the row `verified` and replaces the folder and
/// its manifest in place; a repository that doesn't get there sets
/// `failed`, the exit status, to 1. With a gated repository in the script,
/// curl reads the downloader's token for every request.
fn writePrelude(w: *Io.Writer, endpoint: []const u8, progress: Progress, parallel: u16, gated: bool) Io.Writer.Error!void {
    try w.print(
        \\hub={s} rdme=README.md h=.hoard
        \\want(){{ grep -sqF "[$1](" $rdme||echo "| [$1]($hub/${{1%@*}}/tree/$2) | $3 | wanted |">>$rdme;}}
        \\hoard(){{ n=$(cat);echo "$n"|cmp -s - $1.sha256&&return;echo $1;echo "$n"|cmp -s - $h/$1.sha256||rm -rf $h/$1;mkdir -p ${{1%/*}} $h/${{1%/*}};echo "$n">$h/$1.sha256;(cd $h&&curl -qfLZ --parallel-max {d} -C - --create-dirs
    , .{ endpoint, @max(parallel, 1) });
    switch (progress) {
        .meter => {},
        .quiet => try w.writeAll(" -sS -w '%{response_code} %{filename_effective}\\n'"),
    }
    if (gated) try w.writeAll(" --variable \"tok@" ++ token_file ++ "\" --expand-header 'Authorization: Bearer {{tok:trim}}'");
    try w.print(
        \\ -o"$1/#1" "$hub/${{1%@*}}/resolve/$2/{{$(sed "s|.*  $1/||" $1.sha256|paste -sd, -)}}"&&! sha256sum -c $1.sha256 2>&1|grep -v ': OK$')&&sed -i~ "\|\[$1]|s/wanted |$/verified |/" $rdme&&rm -rf $1 $rdme~&&mv $h/$1 $1&&mv $h/$1.sha256 $1.sha256||failed=1;}}
        \\mkdir -p $h
        \\
    , .{});
}

const sample_commit = "71034c5d8bde858ff824298bdedc65515b97d2b9".*;
const sample_sha = "8111d5afb0715dbf5a31396d31432cb56370ba23f6650a035ea0fc8a20b4e500".*;

test "writes the script" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var facts: Facts = @splat(null);
    facts[@backingInt(Fact.format)] = "GGUF";
    facts[@backingInt(Fact.quant)] = "Q4_K_M";
    facts[@backingInt(Fact.io)] = "TI\u{2192}T";
    facts[@backingInt(Fact.active)] = "0.2";
    facts[@backingInt(Fact.rank)] = "12.5GB #2";
    facts[fact_keys.len - 1] = "41.2";
    const repos = [_]Repo{.{ .id = "o/n", .sha = sample_commit, .files = 2, .bytes = 1_250_000_000, .gated = true, .facts = facts, .note = "popular #1" }};
    const entries = [_]Entry{
        .{ .repo = "o/n", .commit = sample_commit, .file = "a.json", .size = 250_000_000, .sha256 = sample_sha },
        .{ .repo = "o/n", .commit = sample_commit, .file = "d/b.gguf", .size = 1_000_000_000, .sha256 = sample_sha },
    };
    try write(&out.writer, .{ .endpoint = "https://huggingface.co", .version = "0.0.0", .date = "2026-12-22", .repos = &repos, .failures = &.{"x/y: not found"} }, &entries, .meter, 4);
    try testing.expectEqualStrings(
        \\# Code generated by model-hoarder. DO NOT EDIT.
        \\# model-hoarder 0.0.0, 2026-12-22: 1 repositories, 2 files, 1.3 GB
        \\# Run in the archive's root: sh SCRIPT; rerun to resume. Check: sha256sum -c */*.sha256 | grep -v ': OK$'
        \\# failed: x/y: not found
        \\# Gated repositories need curl 8.3 or later, your Hugging Face token in $HF_HOME/token, else ~/.cache/huggingface/token, and their terms accepted on huggingface.co.
        \\hub=https://huggingface.co rdme=README.md h=.hoard
        \\want(){ grep -sqF "[$1](" $rdme||echo "| [$1]($hub/${1%@*}/tree/$2) | $3 | wanted |">>$rdme;}
        \\hoard(){ n=$(cat);echo "$n"|cmp -s - $1.sha256&&return;echo $1;echo "$n"|cmp -s - $h/$1.sha256||rm -rf $h/$1;mkdir -p ${1%/*} $h/${1%/*};echo "$n">$h/$1.sha256;(cd $h&&curl -qfLZ --parallel-max 4 -C - --create-dirs --variable "tok@${HF_HOME:-$HOME/.cache/huggingface}/token" --expand-header 'Authorization: Bearer {{tok:trim}}' -o"$1/#1" "$hub/${1%@*}/resolve/$2/{$(sed "s|.*  $1/||" $1.sha256|paste -sd, -)}"&&! sha256sum -c $1.sha256 2>&1|grep -v ': OK$')&&sed -i~ "\|\[$1]|s/wanted |$/verified |/" $rdme&&rm -rf $1 $rdme~&&mv $h/$1 $1&&mv $h/$1.sha256 $1.sha256||failed=1;}
        \\mkdir -p $h
        \\
        \\grep -sqF '| Model |' $rdme||echo '
        \\| Model | Variant | I/O | Size (GB) | Downloads | Rank | GPQA | SWE-V | TB 2.1 | HLE | Status |
        \\|---|---|---|--:|--:|--:|--:|--:|--:|--:|---|'>>$rdme
        \\# popular #1
        \\want 'o/n' '71034c5d8bde858ff824298bdedc65515b97d2b9' 'GGUF Q4_K_M | TI→T | 1.3 (0.2) |  | 12.5GB #2 |  |  |  | 41.2'
        \\
        \\hoard 'o/n' '71034c5d8bde858ff824298bdedc65515b97d2b9' <<'EOF'
        \\8111d5afb0715dbf5a31396d31432cb56370ba23f6650a035ea0fc8a20b4e500  o/n/a.json
        \\8111d5afb0715dbf5a31396d31432cb56370ba23f6650a035ea0fc8a20b4e500  o/n/d/b.gguf
        \\EOF
        \\
        \\exit ${failed-0}
        \\
    , out.written());
}

test "the preamble fits 625 characters; quiet prints a line per file; public scripts read no token" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try writePrelude(&out.writer, "https://huggingface.co", .meter, 4, false);
    try testing.expect(out.written().len <= 625);
    out.clearRetainingCapacity();
    const repos = [_]Repo{.{ .id = "o/n", .sha = sample_commit, .files = 1, .bytes = 1, .gated = false }};
    const entries = [_]Entry{.{ .repo = "o/n", .commit = sample_commit, .file = "a", .size = 1, .sha256 = sample_sha }};
    try write(&out.writer, .{ .endpoint = "https://h", .version = "0", .date = "d", .repos = &repos }, &entries, .quiet, 1);
    const s = out.written();
    try testing.expect(std.mem.indexOf(u8, s, "\nhub=https://h rdme=README.md h=.hoard\n") != null);
    try testing.expect(std.mem.indexOf(u8, s, "curl -qfLZ --parallel-max 1 -C - --create-dirs -sS -w '%{response_code} %{filename_effective}\\n' -o\"$1/#1\" \"$hub/${1%@*}/resolve") != null);
    try testing.expect(std.mem.indexOf(u8, s, "tok@") == null);
}

test "refuses unsafe paths, URLs, and facts" {
    for ([_][]const u8{ "", "/a", "a/", "a//b", "a/../b", "./a", "a/.", "a b", "a'b", "a\\b", "a\nb", "a$b", "a;b", "a\"b", "a`b", "é", "a,b", "a{b}", "a[1]", "a|b" }) |bad| {
        try testing.expect(!isSafePath(bad));
    }
    for ([_][]const u8{ "o/n/a.json", "o/n/UD-Q4_K_XL/x-00001-of-00002.gguf", "o/n/.gitattributes", "o/n/a+b=c@d" }) |good| {
        try testing.expect(isSafePath(good));
    }
    for ([_][]const u8{ "https://huggingface.co", "https://hf-mirror.com:8443", "http://127.0.0.1:8080" }) |good| try testing.expect(isEndpoint(good));
    for ([_][]const u8{ "", "huggingface.co", "ftp://x", "https://", "https://x/", "https://x'", "https://a b", "https://{a,b}", "https://a|b", "https://a)b", "https://h:x", "https://h:70000", "https://huggingface.co@evil.example", "http://huggingface.co", "http://127.0.0.2", "http://localhost:1" }) |bad| try testing.expect(!isEndpoint(bad));
    for ([_][]const u8{ "o/n", "o.x/n-1" }) |good| try testing.expect(isRepoId(good));
    for ([_][]const u8{ "-o/n", "o/-n", ".o/n", "o/.n", "o", "o/n/x" }) |bad| try testing.expect(!isRepoId(bad));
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
    try testing.expectEqualStrings("15.9", try std.fmt.bufPrint(&buf, "{f}", .{GbNumber{ .bytes = 15_920_000_000 }}));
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
    for ([_][]const u8{ "32GB #1", "12.5GB #10", "Q4_K_M", "0.5", "TI\u{2192}T", "T\u{2192}" }) |good| try std.testing.expect(isFactValue(good));
    for ([_][]const u8{ "", " 1", "1 ", "a|b", "a'b", "a\\b", "a\tb", "12345678901234567", "T->T", "T\u{2193}T", "T\xe2", "T\xe2\x86" }) |bad| try std.testing.expect(!isFactValue(bad));
}
