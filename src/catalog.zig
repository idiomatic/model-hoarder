//! models.dev's lab model files (`models/LAB/MODEL.toml`, schema 2): reading
//! one into a `Model`, and writing models and their benchmark entries as
//! tab-separated tables. The files are untrusted, so every field is checked
//! for its type, and text is escaped on output.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const toml = @import("toml");
const spec = @import("spec");

pub const Score = union(enum) {
    number: f64,
    /// models.dev allows a score as text, such as `"pass"`.
    text: []const u8,
};

pub const Benchmark = struct {
    name: []const u8,
    score: Score,
    metric: ?[]const u8 = null,
    version: ?[]const u8 = null,
    variant: ?[]const u8 = null,
    harness: ?[]const u8 = null,
    dataset: ?[]const u8 = null,
    date: ?[]const u8 = null,
    source: ?[]const u8 = null,
};

pub const Model = struct {
    /// The lab's folder name, as `alibaba`.
    lab: []const u8,
    /// The file's name without `.toml`, as `qwen3.8-27b`.
    id: []const u8,
    name: []const u8,
    open_weights: bool,
    /// `YYYY-MM-DD` or `YYYY-MM`.
    release_date: []const u8,
    /// models.dev's `type`: `chat` when absent, else as given, such as
    /// `embedding`, `reranking`, or `transcription`.
    type: []const u8 = "chat",
    /// From `[modalities]`; null when it's absent.
    modalities: ?Modalities = null,
    license: ?[]const u8,
    /// Hugging Face repositories from `[[weights]]`, as `OWNER/NAME`.
    repos: []const []const u8,
    benchmarks: []const Benchmark,

    /// A copy of `m` in `arena`, sharing nothing with the arena its file was
    /// parsed in, so that one can be freed: what's kept of a file is no
    /// larger than its fields, whatever its parse cost.
    pub fn dupe(m: Model, arena: std.mem.Allocator) error{OutOfMemory}!Model {
        return dupeFields(Model, m, arena);
    }
};

/// A copy of `value`'s every field in `arena`; a field of a type it doesn't
/// know fails the build, so none is left pointing into the old arena.
fn dupeFields(comptime T: type, value: T, arena: std.mem.Allocator) error{OutOfMemory}!T {
    var out = value;
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |name, ft| {
        const v = @field(value, name);
        @field(out, name) = switch (ft) {
            bool, f64, ?Modalities => v,
            []const u8 => try arena.dupe(u8, v),
            ?[]const u8 => if (v) |s| try arena.dupe(u8, s) else null,
            []const []const u8 => blk: {
                const d = try arena.alloc([]const u8, v.len);
                for (d, v) |*x, s| x.* = try arena.dupe(u8, s);
                break :blk d;
            },
            []const Benchmark => blk: {
                const d = try arena.alloc(Benchmark, v.len);
                for (d, v) |*x, b| x.* = try dupeFields(Benchmark, b, arena);
                break :blk d;
            },
            Score => switch (v) {
                .number => v,
                .text => |s| .{ .text = try arena.dupe(u8, s) },
            },
            else => @compileError("dupeFields doesn't know " ++ @typeName(ft)),
        };
    }
    return out;
}

pub const Error = error{ InvalidModel, InvalidWeights } || toml.Error;

/// A medium a model takes or outputs, as its index and `candidates` show it:
/// `T`, `I`, `A`, `V`.
pub const Medium = enum {
    text,
    image,
    audio,
    video,

    pub fn letter(m: Medium) u8 {
        return switch (m) {
            .text => 'T',
            .image => 'I',
            .audio => 'A',
            .video => 'V',
        };
    }
};

pub const Media = std.EnumSet(Medium);

/// What a model takes and outputs, written as `TI→T`: the letters of its
/// inputs, `→` (U+2192, which a browser doesn't break a line at, as it does
/// after `-`), those of its outputs, each in `Medium`'s order.
pub const Modalities = struct {
    in: Media,
    out: Media,

    pub fn format(self: Modalities, w: *Io.Writer) Io.Writer.Error!void {
        try writeMedia(w, self.in);
        try w.writeAll("\u{2192}");
        try writeMedia(w, self.out);
    }
};

fn writeMedia(w: *Io.Writer, set: Media) Io.Writer.Error!void {
    for (std.enums.values(Medium)) |m| if (set.contains(m)) try w.writeByte(m.letter());
}

/// Letters as `pick --takes` and `--outputs` give them, as `TI`: one to four
/// of `T`, `I`, `A`, and `V`, each once, in any order; null otherwise.
pub fn parseMedia(text: []const u8) ?Media {
    if (text.len == 0) return null;
    var set: Media = .empty;
    for (text) |c| {
        const m: Medium = for (std.enums.values(Medium)) |m| {
            if (m.letter() == c) break m;
        } else return null;
        if (set.contains(m)) return null;
        set.insert(m);
    }
    return set;
}

/// models.dev's modality names as media: `text`; `image`, `audio`, and
/// `video`, alone or as a MIME type's first part, as `image/png`; a PDF,
/// `pdf` or `application/pdf`, as text and image, as models read its pages;
/// others, as `embedding`, `reranking`, and `decision`, as none.
fn media(value: toml.Value) Error!Media {
    var set: Media = .empty;
    const items = switch (value) {
        .array => |a| a.items.items,
        else => return error.InvalidModel,
    };
    for (items) |item| {
        const s = switch (item) {
            .string => |s| s,
            else => return error.InvalidModel,
        };
        const major = s[0 .. std.mem.indexOfScalar(u8, s, '/') orelse s.len];
        if (std.mem.eql(u8, s, "pdf") or std.mem.eql(u8, s, "application/pdf")) {
            set.insert(.text);
            set.insert(.image);
        } else if (std.mem.eql(u8, s, "text")) {
            set.insert(.text);
        } else inline for (.{ .image, .audio, .video }) |m| {
            if (std.mem.eql(u8, major, @tagName(m))) set.insert(m);
        }
    }
    return set;
}

/// Reads one model file. `lab` and `id` must pass `isId`.
pub fn readModel(arena: std.mem.Allocator, lab: []const u8, id: []const u8, text: []const u8, diag: *toml.Diagnostic) Error!Model {
    const doc = try toml.parse(arena, text, diag);
    var model: Model = .{
        .lab = lab,
        .id = id,
        .name = try string(doc, "name") orelse return error.InvalidModel,
        .open_weights = switch (doc.get("open_weights") orelse return error.InvalidModel) {
            .boolean => |b| b,
            else => return error.InvalidModel,
        },
        .release_date = try string(doc, "release_date") orelse return error.InvalidModel,
        .license = try string(doc, "license"),
        .type = try string(doc, "type") orelse "chat",
        .modalities = if (doc.get("modalities")) |m| switch (m) {
            .table => |t| .{
                .in = try media(t.get("input") orelse return error.InvalidModel),
                .out = try media(t.get("output") orelse return error.InvalidModel),
            },
            else => return error.InvalidModel,
        } else null,
        .repos = &.{},
        .benchmarks = &.{},
    };
    if (!isDate(model.release_date)) return error.InvalidModel;

    var repos: std.ArrayList([]const u8) = .empty;
    for (try tables(arena, doc, "weights")) |w| {
        const url = try string(w, "url") orelse return error.InvalidWeights;
        // Only Hugging Face repositories matter here; models.dev lists no others today.
        const rest = if (std.mem.startsWith(u8, url, "https://huggingface.co/")) url["https://huggingface.co/".len..] else continue;
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return error.InvalidWeights;
        if (!spec.isName(rest[0..slash]) or !spec.isName(rest[slash + 1 ..])) return error.InvalidWeights;
        try repos.append(arena, rest);
    }
    model.repos = repos.items;

    var benchmarks: std.ArrayList(Benchmark) = .empty;
    for (try tables(arena, doc, "benchmarks")) |b| {
        try benchmarks.append(arena, .{
            .name = try string(b, "name") orelse return error.InvalidModel,
            .score = switch (b.get("score") orelse return error.InvalidModel) {
                .integer => |i| .{ .number = @floatFromInt(i) },
                .float => |f| .{ .number = f },
                .string => |s| .{ .text = s },
                else => return error.InvalidModel,
            },
            .metric = try string(b, "metric"),
            .version = try string(b, "version"),
            .variant = try string(b, "variant"),
            .harness = try string(b, "harness"),
            .dataset = try string(b, "dataset"),
            .date = try string(b, "date"),
            .source = try string(b, "source"),
        });
    }
    model.benchmarks = benchmarks.items;
    return model;
}

/// The fields a correction may set.
const correctable = [_][]const u8{ "name", "type", "open_weights", "release_date", "license" };

pub const CorrectionError = error{InvalidCorrection} || toml.Error;

/// Applies a correction file (`corrections/models/LAB/MODEL.toml`) over a
/// model read from models.dev: its top-level fields replace the model's.
/// Only `correctable` fields may appear, so a correction can't do more than
/// it says; comments in it say why.
pub fn applyCorrection(arena: std.mem.Allocator, m: *Model, text: []const u8, diag: *toml.Diagnostic) CorrectionError!void {
    const doc = try toml.parse(arena, text, diag);
    for (doc.entries.items) |e| {
        for (correctable) |k| {
            if (std.mem.eql(u8, k, e.key)) break;
        } else return error.InvalidCorrection;
    }
    if (string(doc, "name") catch return error.InvalidCorrection) |s| m.name = s;
    if (string(doc, "type") catch return error.InvalidCorrection) |s| m.type = s;
    if (string(doc, "license") catch return error.InvalidCorrection) |s| m.license = s;
    if (string(doc, "release_date") catch return error.InvalidCorrection) |s| {
        if (!isDate(s)) return error.InvalidCorrection;
        m.release_date = s;
    }
    if (doc.get("open_weights")) |v| m.open_weights = switch (v) {
        .boolean => |b| b,
        else => return error.InvalidCorrection,
    };
}

test "applies corrections" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diag: toml.Diagnostic = .{};
    var m = try readModel(arena, "paddlepaddle", "paddleocr-vl-1.6", "name = \"PaddleOCR-VL\"\nopen_weights = true\nrelease_date = \"2026-07-21\"\n", &diag);
    try testing.expect(isGeneral(m));
    try applyCorrection(arena, &m, "# An OCR model; models.dev gives no type.\ntype = \"extraction\"\n", &diag);
    try testing.expectEqualStrings("extraction", m.type);
    try testing.expect(!isGeneral(m));
    try testing.expectEqualStrings("PaddleOCR-VL", m.name);
    for ([_][]const u8{ "benchmarks = []\n", "type = 1\n", "open_weights = \"no\"\n", "release_date = \"soon\"\n", "[modalities]\noutput = [\"text\"]\n" }) |bad| {
        try testing.expectError(error.InvalidCorrection, applyCorrection(arena, &m, bad, &diag));
    }
}

/// The string at `key`, `null` if absent; another type is invalid.
fn string(t: *const toml.Table, key: []const u8) error{InvalidModel}!?[]const u8 {
    return switch (t.get(key) orelse return null) {
        .string => |s| s,
        else => error.InvalidModel,
    };
}

/// The array of tables at `key`, empty if absent.
fn tables(arena: std.mem.Allocator, t: *const toml.Table, key: []const u8) error{ InvalidModel, OutOfMemory }![]const *toml.Table {
    const items = switch (t.get(key) orelse return &.{}) {
        .array => |a| a.items.items,
        else => return error.InvalidModel,
    };
    const out = try arena.alloc(*toml.Table, items.len);
    for (items, out) |item, *o| o.* = switch (item) {
        .table => |tt| tt,
        else => return error.InvalidModel,
    };
    return out;
}

/// `YYYY-MM-DD` or `YYYY-MM`, digits where digits go.
pub fn isDate(text: []const u8) bool {
    if (text.len != 7 and text.len != 10) return false;
    for (text, 0..) |c, i| {
        const want_dash = i == 4 or i == 7;
        if (want_dash != (c == '-')) return false;
        if (!want_dash and !std.ascii.isDigit(c)) return false;
    }
    const month = (text[5] - '0') * 10 + (text[6] - '0');
    if (month < 1 or month > 12) return false;
    if (text.len == 10) {
        const day = (text[8] - '0') * 10 + (text[9] - '0');
        if (day < 1 or day > 31) return false;
    }
    return true;
}

/// Whether `text` is a models.dev lab or model ID as accepted here: the same
/// characters as a Hugging Face name (`spec.isName`), capitals included, as
/// in `MiniMax-M3`.
pub fn isId(text: []const u8) bool {
    return spec.isName(text);
}

/// Text in a tab-separated field: tabs, newlines, carriage returns, and
/// backslashes as `\t`, `\n`, `\r`, and `\\`, other control characters as
/// `\xNN`, and C1 controls (U+0080 to U+009F) and bidirectional embeddings,
/// overrides, and isolates (U+202A to U+202E, U+2066 to U+2069) as
/// `\u{XXXX}`, so a field never breaks a row, steers a terminal, or reorders
/// what's shown.
pub const Field = struct {
    text: []const u8,
    pub fn format(self: Field, w: *Io.Writer) Io.Writer.Error!void {
        var i: usize = 0;
        while (i < self.text.len) : (i += 1) {
            const c = self.text[i];
            if (escapedRune(self.text[i..])) |r| {
                try w.print("\\u{{{X:0>4}}}", .{r.code});
                i += r.len - 1;
                continue;
            }
            switch (c) {
                '\t' => try w.writeAll("\\t"),
                '\n' => try w.writeAll("\\n"),
                '\r' => try w.writeAll("\\r"),
                '\\' => try w.writeAll("\\\\"),
                else => if (c < 0x20 or c == 0x7f) try w.print("\\x{x:0>2}", .{c}) else try w.writeByte(c),
            }
        }
    }
};

/// The C1 control or bidirectional formatting character `text` starts
/// with, in UTF-8, if any.
fn escapedRune(text: []const u8) ?struct { code: u21, len: u3 } {
    if (text.len >= 2 and text[0] == 0xc2 and text[1] >= 0x80 and text[1] <= 0x9f) return .{ .code = text[1], .len = 2 };
    if (text.len < 3 or text[0] != 0xe2) return null;
    const code = (@as(u21, text[1] & 0x3f) << 6 | (text[2] & 0x3f)) | 0x2000;
    if ((text[1] == 0x80 and text[2] >= 0xaa and text[2] <= 0xae) or (text[1] == 0x81 and text[2] >= 0xa6 and text[2] <= 0xa9)) return .{ .code = code, .len = 3 };
    return null;
}

fn field(text: ?[]const u8) Field {
    return .{ .text = text orelse "" };
}

/// Whether a model is a general text model, not a specialty: of type `chat`
/// (or none), with text among its outputs. Embedding, reranking, decision,
/// speech, transcription, image, video, and extraction models aren't.
pub fn isGeneral(m: Model) bool {
    return std.mem.eql(u8, m.type, "chat") and if (m.modalities) |x| x.out.contains(.text) else true;
}

pub const candidates_header = "lab\tmodel\tname\ttype\tmodalities\treleased\tlicense\tbenchmarks\trepos\n";

/// One row per model: its repositories comma-separated, `-` for none.
pub fn writeCandidates(w: *Io.Writer, models: []const Model) Io.Writer.Error!void {
    try w.writeAll(candidates_header);
    for (models) |m| {
        try w.print("{f}\t{f}\t{f}\t{f}\t", .{ field(m.lab), field(m.id), field(m.name), field(m.type) });
        if (m.modalities) |x| try w.print("{f}", .{x});
        try w.print("\t{f}\t{f}\t{d}\t", .{ field(m.release_date), field(m.license), m.benchmarks.len });
        if (m.repos.len == 0) try w.writeAll("-");
        for (m.repos, 0..) |r, i| try w.print("{s}{s}", .{ if (i > 0) "," else "", r });
        try w.writeAll("\n");
    }
}

pub const benchmarks_header = "lab\tmodel\tbenchmark\tversion\tmetric\tscore\tvariant\tharness\tdataset\tdate\tsource\n";

/// One row per benchmark entry, empty fields where models.dev gives none.
pub fn writeBenchmarks(w: *Io.Writer, models: []const Model) Io.Writer.Error!void {
    try w.writeAll(benchmarks_header);
    for (models) |m| for (m.benchmarks) |b| {
        try w.print("{f}\t{f}\t{f}\t{f}\t{f}\t", .{ field(m.lab), field(m.id), field(b.name), field(b.version), field(b.metric) });
        switch (b.score) {
            .number => |n| try w.print("{d}", .{n}),
            .text => |t| try w.print("{f}", .{field(t)}),
        }
        try w.print("\t{f}\t{f}\t{f}\t{f}\t{f}\n", .{ field(b.variant), field(b.harness), field(b.dataset), field(b.date), field(b.source) });
    };
}

/// Orders by lab, then model, so output doesn't depend on directory order.
pub fn lessThan(_: void, a: Model, b: Model) bool {
    const lab = std.mem.order(u8, a.lab, b.lab);
    if (lab != .eq) return lab == .lt;
    return std.mem.order(u8, a.id, b.id) == .lt;
}

test "reads a real model file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diag: toml.Diagnostic = .{};
    const m = try readModel(arena, "alibaba", "qwen3.8-27b", @embedFile("catalog/testdata/qwen3.8-27b.toml"), &diag);
    try testing.expectEqualStrings("Qwen3.8 27B", m.name);
    try testing.expect(m.open_weights);
    try testing.expectEqualStrings("2026-08-14", m.release_date);
    try testing.expectEqualStrings("Apache-2.0", m.license.?);
    try testing.expectEqual(@as(usize, 1), m.repos.len);
    try testing.expectEqualStrings("Qwen/Qwen3.8-27B", m.repos[0]);
    try testing.expectEqual(@as(usize, 30), m.benchmarks.len);
    try testing.expectEqualStrings("SWE-bench Pro", m.benchmarks[0].name);
    try testing.expectEqual(@as(f64, 61.7), m.benchmarks[0].score.number);
}

test "reads a closed model, with a text-free benchmark list" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diag: toml.Diagnostic = .{};
    const m = try readModel(arena, "anthropic", "claude-opus-5-5", @embedFile("catalog/testdata/claude-opus-5-5.toml"), &diag);
    try testing.expect(!m.open_weights);
    try testing.expectEqual(@as(usize, 0), m.repos.len);
    try testing.expectEqual(@as(usize, 15), m.benchmarks.len);
    try testing.expectEqualStrings("4.0", m.benchmarks[0].version.?);
}

test "refuses malformed models" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diag: toml.Diagnostic = .{};
    const base = "name = \"m\"\nopen_weights = true\nrelease_date = \"2026-07-21\"\n";
    _ = try readModel(arena, "l", "m", base, &diag);
    for ([_][]const u8{
        "open_weights = true\nrelease_date = \"2026-07-21\"\n",
        "name = 1\nopen_weights = true\nrelease_date = \"2026-07-21\"\n",
        "name = \"m\"\nopen_weights = \"yes\"\nrelease_date = \"2026-07-21\"\n",
        "name = \"m\"\nopen_weights = true\nrelease_date = \"July\"\n",
        base ++ "[[benchmarks]]\nscore = 1\n",
        base ++ "[[benchmarks]]\nname = \"b\"\nscore = true\n",
        base ++ "benchmarks = [1]\n",
    }) |bad| try testing.expectError(error.InvalidModel, readModel(arena, "l", "m", bad, &diag));
    for ([_][]const u8{
        base ++ "[[weights]]\nlabel = \"x\"\n",
        base ++ "[[weights]]\nurl = \"https://huggingface.co/a\"\n",
        base ++ "[[weights]]\nurl = \"https://huggingface.co/a/b/c\"\n",
        base ++ "[[weights]]\nurl = \"https://huggingface.co/a/b'c\"\n",
    }) |bad| try testing.expectError(error.InvalidWeights, readModel(arena, "l", "m", bad, &diag));
    const other = try readModel(arena, "l", "m", base ++ "[[weights]]\nurl = \"https://example.com/a/b\"\n", &diag);
    try testing.expectEqual(@as(usize, 0), other.repos.len);
}

test "writes tables, escaping fields" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const models = [_]Model{.{
        .lab = "l",
        .id = "m",
        .name = "a\tb\nc\\d\x1b",
        .open_weights = true,
        .release_date = "2026-07",
        .license = null,
        .repos = &.{ "o/n", "o/n-GGUF" },
        .modalities = .{ .in = .initMany(&.{ .video, .text, .image }), .out = .initOne(.text) },
        .benchmarks = &.{
            .{ .name = "B", .score = .{ .number = 66.4 }, .version = "4.0" },
            .{ .name = "C", .score = .{ .text = "pass" } },
        },
    }};
    try writeCandidates(&out.writer, &models);
    try testing.expectEqualStrings(candidates_header ++ "l\tm\ta\\tb\\nc\\\\d\\x1b\tchat\tTIV\u{2192}T\t2026-07\t\t2\to/n,o/n-GGUF\n", out.written());
    out.clearRetainingCapacity();
    try writeBenchmarks(&out.writer, &models);
    try testing.expectEqualStrings(benchmarks_header ++ "l\tm\tB\t4.0\t\t66.4\t\t\t\t\t\nl\tm\tC\t\t\tpass\t\t\t\t\t\n", out.written());
}

test "parses media letters" {
    try testing.expect(parseMedia("IT").?.eql(.initMany(&.{ .text, .image })));
    try testing.expect(parseMedia("TIAV").?.eql(.full));
    for ([_][]const u8{ "", "TT", "X", "t", "T,I" }) |bad| try testing.expectEqual(@as(?Media, null), parseMedia(bad));
}

test "checks dates" {
    for ([_][]const u8{ "2026-07", "2026-07-21" }) |good| try testing.expect(isDate(good));
    for ([_][]const u8{ "", "2026", "2026-7", "2026/07/21", "2026-07-2x", "20260721", "2026-00", "2026-13", "2026-07-00", "2026-07-32" }) |bad| try testing.expect(!isDate(bad));
}

fn fuzzModel(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [2048]u8 = undefined;
    const len = smith.slice(&buf);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var diag: toml.Diagnostic = .{};
    const m = readModel(arena_state.allocator(), "l", "m", buf[0..len], &diag) catch return;
    try testing.expect(isDate(m.release_date));
    for (m.repos) |r| {
        const slash = std.mem.indexOfScalar(u8, r, '/').?;
        try testing.expect(spec.isName(r[0..slash]) and spec.isName(r[slash + 1 ..]));
    }
    // Every row stays one line with the header's columns.
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try writeBenchmarks(&out.writer, &.{m});
    var rows = std.mem.splitScalar(u8, out.written(), '\n');
    while (rows.next()) |row| if (row.len > 0) try testing.expectEqual(@as(usize, 10), std.mem.count(u8, row, "\t"));
    // So do candidates' rows.
    var cands: Io.Writer.Allocating = .init(testing.allocator);
    defer cands.deinit();
    try writeCandidates(&cands.writer, &.{m});
    var crows = std.mem.splitScalar(u8, cands.written(), '\n');
    while (crows.next()) |row| if (row.len > 0) try testing.expectEqual(@as(usize, 7), std.mem.count(u8, row, "\t"));
    try out.writer.writeAll(cands.written());
    // And nothing in it steers a terminal or reorders text.
    for (out.written(), 0..) |c, i| {
        try testing.expect(c >= 0x20 or c == '\t' or c == '\n');
        try testing.expect(c != 0x7f and escapedRune(out.written()[i..]) == null);
    }
}

// Untrusted input: models.dev's model files.
test "fuzz: arbitrary model files" {
    try std.testing.fuzz({}, fuzzModel, .{ .corpus = &.{
        "name = \"m\"\nopen_weights = true\nrelease_date = \"2026-07-21\"\n[[weights]]\nurl = \"https://huggingface.co/a/b\"\n[[benchmarks]]\nname = \"x\\ty\"\nscore = 1.5\n",
        "name = \"m\"\nopen_weights = true\nrelease_date = \"2026-07-21\"\n[[benchmarks]]\nname = \"\\u009b2J\\u202ex\\u2069\"\nscore = 1.5\n",
    } });
}

test "a field escapes C1 controls and bidirectional formatting" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try out.writer.print("{f}", .{Field{ .text = "a\u{9b}2J\u{202e}b\u{2069}\u{2014}\u{a9}" }});
    try testing.expectEqualStrings("a\\u{009B}2J\\u{202E}b\\u{2069}\u{2014}\u{a9}", out.written());
}

test "reads type and outputs, telling general models from specialties" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diag: toml.Diagnostic = .{};
    const base = "name = \"m\"\nopen_weights = true\nrelease_date = \"2026-07-21\"\n";
    const plain = try readModel(arena, "l", "m", base, &diag);
    try testing.expectEqualStrings("chat", plain.type);
    try testing.expect(isGeneral(plain));
    try testing.expectEqual(@as(?Modalities, null), plain.modalities);
    // MIME types count by their first part, a PDF as text and image, and
    // non-media outputs as nothing.
    const omni = try readModel(arena, "l", "m", base ++ "[modalities]\ninput = [\"text\", \"image/png\", \"audio\", \"video/mp4\", \"application/pdf\"]\noutput = [\"text\", \"audio/wav\"]\n", &diag);
    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("TIAV\u{2192}TA", try std.fmt.bufPrint(&buf, "{f}", .{omni.modalities.?}));
    const embed = try readModel(arena, "l", "m", base ++ "[modalities]\ninput = [\"pdf\"]\noutput = [\"embedding\"]\n", &diag);
    try testing.expectEqualStrings("TI\u{2192}", try std.fmt.bufPrint(&buf, "{f}", .{embed.modalities.?}));
    try testing.expect(isGeneral(try readModel(arena, "l", "m", base ++ "[modalities]\ninput = [\"text\", \"image/png\"]\noutput = [\"text\"]\n", &diag)));
    try testing.expect(!isGeneral(try readModel(arena, "l", "m", base ++ "[modalities]\ninput = [\"text\"]\noutput = [\"embedding\"]\n", &diag)));
    const asr = try readModel(arena, "l", "m", "type = \"transcription\"\n" ++ base ++ "[modalities]\ninput = [\"audio\"]\noutput = [\"text\"]\n", &diag);
    try testing.expectEqualStrings("transcription", asr.type);
    try testing.expect(!isGeneral(asr));
    try testing.expectError(error.InvalidModel, readModel(arena, "l", "m", base ++ "[modalities]\ninput = [\"text\"]\n", &diag));
    try testing.expectError(error.InvalidModel, readModel(arena, "l", "m", base ++ "[modalities]\noutput = [1]\n", &diag));
    try testing.expectError(error.InvalidModel, readModel(arena, "l", "m", base ++ "modalities = true\n", &diag));
    try testing.expectError(error.InvalidModel, readModel(arena, "l", "m", "type = 1\n" ++ base, &diag));
}

test "a model copied out of its file's arena outlives it" {
    var kept_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer kept_state.deinit();
    var scratch: std.heap.ArenaAllocator = .init(testing.allocator);
    var diag: toml.Diagnostic = .{};
    const parsed = try readModel(scratch.allocator(), "alibaba", "qwen3.8-27b", @embedFile("catalog/testdata/qwen3.8-27b.toml"), &diag);
    const m = try parsed.dupe(kept_state.allocator());
    const benchmarks = parsed.benchmarks.len;
    scratch.deinit();
    // The testing allocator would catch a use after free here.
    try testing.expectEqualStrings("qwen3.8-27b", m.id);
    try testing.expectEqual(benchmarks, m.benchmarks.len);
    for (m.benchmarks) |b| try testing.expect(b.name.len > 0);
    try testing.expectEqualStrings("Qwen/Qwen3.8-27B", m.repos[0]);
}
