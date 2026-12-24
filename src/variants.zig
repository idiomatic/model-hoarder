//! A base model's quantized variants on Hugging Face: parsing the Hub's
//! list of models (`GET /api/models?filter=base_model:quantized:OWNER/NAME
//! &author=UPLOADER`), whose JSON is untrusted, classifying each variant's
//! format and quantization from its name and tags, and writing the table.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const spec = @import("spec");

/// The uploaders asked by default, besides the base model's own owner.
pub const default_uploaders = [_][]const u8{
    "mlx-community",
    "lmstudio-community",
    "unsloth",
    "bartowski",
};

/// The largest list read; one uploader's variants of one model are a few KB.
pub const max_list_bytes = 4 << 20;
/// The most variants one list may hold; the API's page is 1000.
pub const max_listed = 1000;

pub const Format = enum {
    mlx,
    gguf,
    /// Safetensors or other files for PyTorch-based servers (vLLM, SGLang).
    weights,
};

pub const Quant = enum {
    @"2bit",
    @"3bit",
    @"4bit",
    @"5bit",
    @"6bit",
    @"8bit",
    mxfp4,
    nvfp4,
    mxfp8,
    fp8,
    awq,
    gptq,
    @"bnb-4bit",
    /// A GGUF repository holds many quantizations, as files.
    several,
    unknown,
};

pub const Variant = struct {
    /// `OWNER/NAME`.
    repo: []const u8,
    format: Format,
    quant: Quant,
    downloads: u64,
    likes: u64,
    /// Bytes at the current commit, when sized.
    size: ?u64 = null,

    pub fn uploader(v: Variant) []const u8 {
        return v.repo[0..std.mem.indexOfScalar(u8, v.repo, '/').?];
    }

    /// Batch 1 archives MLX 4-bit first, so these are the ones sized.
    pub fn isMlx4(v: Variant) bool {
        return v.format == .mlx and v.quant == .@"4bit";
    }
};

pub const ParseError = error{ InvalidList, TooMany, OutOfMemory };

const Listed = struct {
    id: []const u8,
    downloads: u64 = 0,
    likes: u64 = 0,
    tags: []const []const u8 = &.{},
};

/// Parses a list, keeping only repositories owned by `uploader`, as asked.
pub fn parseList(arena: std.mem.Allocator, json: []const u8, uploader: []const u8) ParseError![]Variant {
    if (json.len > max_list_bytes) return error.InvalidList;
    const listed = std.json.parseFromSliceLeaky([]const Listed, arena, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidList,
    };
    if (listed.len > max_listed) return error.TooMany;
    var out: std.ArrayList(Variant) = .empty;
    for (listed) |l| {
        const slash = std.mem.indexOfScalar(u8, l.id, '/') orelse return error.InvalidList;
        if (!spec.isName(l.id[0..slash]) or !spec.isName(l.id[slash + 1 ..])) return error.InvalidList;
        if (!std.ascii.eqlIgnoreCase(l.id[0..slash], uploader)) continue;
        const c = classify(l.id[slash + 1 ..], l.tags);
        try out.append(arena, .{ .repo = l.id, .format = c.format, .quant = c.quant, .downloads = l.downloads, .likes = l.likes });
    }
    return out.items;
}

/// A variant's format and quantization, from its name and tags: names say
/// more than tags do, as `library_name` and bit tags are often missing.
pub fn classify(name: []const u8, tags: []const []const u8) struct { format: Format, quant: Quant } {
    var lower_buf: [spec.max_name_len]u8 = undefined;
    const lower = std.ascii.lowerString(lower_buf[0..@min(name.len, lower_buf.len)], name[0..@min(name.len, lower_buf.len)]);
    const tagged = struct {
        fn has(ts: []const []const u8, want: []const u8) bool {
            for (ts) |t| if (std.ascii.eqlIgnoreCase(t, want)) return true;
            return false;
        }
    }.has;
    const format: Format = if (std.mem.indexOf(u8, lower, "gguf") != null or tagged(tags, "gguf"))
        .gguf
    else if (std.mem.indexOf(u8, lower, "mlx") != null or tagged(tags, "mlx"))
        .mlx
    else
        .weights;
    if (format == .gguf) return .{ .format = format, .quant = .several };
    // Checked in order, so `mxfp4` isn't read as `fp4`, nor `bnb-4bit` as `4bit`.
    const names = [_]struct { []const u8, Quant }{
        .{ "nvfp4", .nvfp4 },
        .{ "mxfp4", .mxfp4 },
        .{ "mxfp8", .mxfp8 },
        .{ "fp8", .fp8 },
        .{ "awq", .awq },
        .{ "gptq", .gptq },
        .{ "bnb-4bit", .@"bnb-4bit" },
        .{ "2bit", .@"2bit" },
        .{ "3bit", .@"3bit" },
        .{ "4bit", .@"4bit" },
        .{ "5bit", .@"5bit" },
        .{ "6bit", .@"6bit" },
        .{ "8bit", .@"8bit" },
        .{ "2-bit", .@"2bit" },
        .{ "3-bit", .@"3bit" },
        .{ "4-bit", .@"4bit" },
        .{ "5-bit", .@"5bit" },
        .{ "6-bit", .@"6bit" },
        .{ "8-bit", .@"8bit" },
    };
    for (names) |n| if (std.mem.indexOf(u8, lower, n[0]) != null) return .{ .format = format, .quant = n[1] };
    for (names) |n| if (tagged(tags, n[0])) return .{ .format = format, .quant = n[1] };
    return .{ .format = format, .quant = .unknown };
}

/// Orders by format, then quantization, then downloads, most first.
pub fn lessThan(_: void, a: Variant, b: Variant) bool {
    if (a.format != b.format) return @backingInt(a.format) < @backingInt(b.format);
    if (a.quant != b.quant) return @backingInt(a.quant) < @backingInt(b.quant);
    if (a.downloads != b.downloads) return a.downloads > b.downloads;
    return std.mem.order(u8, a.repo, b.repo) == .lt;
}

pub const shape = @import("variants/shape.zig");

pub const header = "base\tvariant\tuploader\tformat\tquant\tsize_gb\texperts_pct\tresident_gb\ttoken_gb\tfits\tdownloads\tlikes\n";

/// One row per variant of `base`, whose shape is `base_shape`, or null if
/// unknown. Fields are empty where unknown: sizes for unsized variants, and
/// the split for an unknown shape.
pub fn writeRows(w: *Io.Writer, base: []const u8, variants: []const Variant, base_shape: ?shape.Shape, ram: u64) Io.Writer.Error!void {
    for (variants) |v| {
        try w.print("{s}\t{s}\t{s}\t{t}\t{t}\t", .{ base, v.repo, v.uploader(), v.format, v.quant });
        if (v.size) |s| try writeGb(w, s);
        try w.writeAll("\t");
        if (base_shape) |sh| try w.print("{d}", .{switch (sh) {
            .dense => 0,
            .moe => |m| @as(u64, @intFromFloat(@round(m.share * 100))),
        }});
        try w.writeAll("\t");
        if (v.size) |size| {
            if (base_shape) |sh| {
                const e = shape.estimate(sh, size, ram);
                try writeGb(w, e.resident);
                try w.writeAll("\t");
                try writeGb(w, e.per_token);
                try w.print("\t{t}", .{e.fit});
            } else try w.print("\t\t{s}", .{if (size <= ram) "ram" else ""});
        } else try w.writeAll("\t\t");
        try w.print("\t{d}\t{d}\n", .{ v.downloads, v.likes });
    }
}

/// Bytes in GB, one decimal.
fn writeGb(w: *Io.Writer, bytes: u64) Io.Writer.Error!void {
    const tenths = (bytes +| 50_000_000) / 100_000_000;
    try w.print("{d}.{d}", .{ tenths / 10, tenths % 10 });
}

test "classifies variants" {
    const cases = [_]struct { []const u8, []const []const u8, Format, Quant }{
        .{ "Qwen3.8-27B-4bit", &.{ "mlx", "4-bit" }, .mlx, .@"4bit" },
        .{ "Qwen3.8-27B-MTP-4bit", &.{"mlx"}, .mlx, .@"4bit" },
        .{ "Qwen3.8-27B-mxfp4", &.{"mlx"}, .mlx, .mxfp4 },
        .{ "Qwen3.8-27B-nvfp4", &.{"mlx"}, .mlx, .nvfp4 },
        .{ "Qwen3.8-27B-8bit", &.{ "mlx", "8-bit" }, .mlx, .@"8bit" },
        .{ "Qwen3.8-27B-MLX-6bit", &.{}, .mlx, .@"6bit" },
        .{ "Qwen3.8-27B-GGUF", &.{}, .gguf, .several },
        .{ "Qwen3.8-27B-iMatrix-NVFP4-MTP-GGUF", &.{}, .gguf, .several },
        .{ "Qwen3.8-27B-NVFP4", &.{}, .weights, .nvfp4 },
        .{ "Qwen3.8-27B-FP8", &.{}, .weights, .fp8 },
        .{ "Qwen3.8-27B-unsloth-bnb-4bit", &.{}, .weights, .@"bnb-4bit" },
        .{ "Qwen3.8-27B-AWQ", &.{}, .weights, .awq },
        .{ "Mistral-Small-4-119B-2603-OptiQ-2bit", &.{ "mlx", "4-bit" }, .mlx, .@"2bit" },
        .{ "Qwen3.8-27B", &.{"4-bit"}, .weights, .@"4bit" },
        .{ "Qwen3.8-27B-Instruct", &.{}, .weights, .unknown },
    };
    for (cases) |c| {
        const got = classify(c[0], c[1]);
        testing.expectEqual(c[2], got.format) catch |err| {
            std.debug.print("{s}\n", .{c[0]});
            return err;
        };
        testing.expectEqual(c[3], got.quant) catch |err| {
            std.debug.print("{s}\n", .{c[0]});
            return err;
        };
    }
}

test "parses a list, keeping only the uploader's repositories" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const json =
        \\[{"_id":"x","id":"mlx-community/Qwen3.8-27B-4bit","likes":275,"downloads":1926019,"tags":["mlx","4-bit"]},
        \\ {"id":"mlx-community/Qwen3.8-27B-8bit","likes":104,"downloads":14336},
        \\ {"id":"someone/Qwen3.8-27B-4bit","likes":1,"downloads":2}]
    ;
    const vs = try parseList(arena, json, "mlx-community");
    try testing.expectEqual(@as(usize, 2), vs.len);
    try testing.expectEqualStrings("mlx-community/Qwen3.8-27B-4bit", vs[0].repo);
    try testing.expect(vs[0].isMlx4());
    try testing.expectEqual(@as(u64, 1926019), vs[0].downloads);
    try testing.expectEqualStrings("mlx-community", vs[0].uploader());
    try testing.expect(!vs[1].isMlx4());
    for ([_][]const u8{ "", "{}", "[{}]", "[{\"id\":\"noslash\"}]", "[{\"id\":\"a/b c\"}]", "[{\"id\":\"a/b\",\"downloads\":-1}]" }) |bad| {
        try testing.expectError(error.InvalidList, parseList(arena, bad, "a"));
    }
}

test "writes rows" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const vs = [_]Variant{
        .{ .repo = "mlx-community/M-4bit", .format = .mlx, .quant = .@"4bit", .downloads = 10, .likes = 2, .size = 15_920_000_000 },
        .{ .repo = "unsloth/M-GGUF", .format = .gguf, .quant = .several, .downloads = 5, .likes = 1 },
    };
    const moe: shape.Shape = .{ .moe = .{ .share = 0.9, .experts = 128, .per_token = 4 } };
    try writeRows(&out.writer, "o/M", &vs, moe, 12_500_000_000);
    try testing.expectEqualStrings(
        "o/M\tmlx-community/M-4bit\tmlx-community\tmlx\t4bit\t15.9\t90\t1.6\t0.4\tresident\t10\t2\n" ++
            "o/M\tunsloth/M-GGUF\tunsloth\tgguf\tseveral\t\t90\t\t\t\t5\t1\n",
        out.written(),
    );
    out.clearRetainingCapacity();
    try writeRows(&out.writer, "o/M", vs[0..1], null, 12_500_000_000);
    try testing.expectEqualStrings("o/M\tmlx-community/M-4bit\tmlx-community\tmlx\t4bit\t15.9\t\t\t\t\t10\t2\n", out.written());
    out.clearRetainingCapacity();
    try writeRows(&out.writer, "o/M", vs[0..1], .dense, 20_000_000_000);
    try testing.expectEqualStrings("o/M\tmlx-community/M-4bit\tmlx-community\tmlx\t4bit\t15.9\t0\t15.9\t0.0\tram\t10\t2\n", out.written());
    // The largest size a listing can sum to, saturated rather than overflowing.
    out.clearRetainingCapacity();
    var huge = vs[0];
    huge.size = std.math.maxInt(u64);
    try writeRows(&out.writer, "o/M", (&huge)[0..1], moe, 12_500_000_000);
    try testing.expectEqualStrings("o/M\tmlx-community/M-4bit\tmlx-community\tmlx\t4bit\t18446744073.7\t90\t1844674407.4\t518814677.1\tno\t10\t2\n", out.written());
}

test {
    _ = shape;
}

fn fuzzList(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [2048]u8 = undefined;
    const len = smith.slice(&buf);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const vs = parseList(arena_state.allocator(), buf[0..len], "u") catch return;
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try writeRows(&out.writer, "o/m", vs, null, 1);
    // Every row keeps its columns, and every variant is the uploader's.
    var rows = std.mem.splitScalar(u8, out.written(), '\n');
    while (rows.next()) |row| if (row.len > 0) try testing.expectEqual(@as(usize, 11), std.mem.count(u8, row, "\t"));
    for (vs) |v| try testing.expect(std.ascii.eqlIgnoreCase(v.uploader(), "u"));
}

// Untrusted input: the Hub's JSON, or whatever answers at `--endpoint`.
test "fuzz: arbitrary variant lists" {
    try std.testing.fuzz({}, fuzzList, .{ .corpus = &.{
        "[{\"id\":\"u/M-4bit\",\"downloads\":1,\"likes\":2,\"tags\":[\"mlx\"]},{\"id\":\"u/M-GGUF\"}]",
    } });
}
