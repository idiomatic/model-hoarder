//! Hugging Face's Hub API: the paths model-hoarder requests, and the parser
//! of a revision's listing (`GET /api/models/OWNER/NAME/revision/REV?blobs=true`),
//! whose JSON is untrusted.

const std = @import("std");
const testing = std.testing;

/// The largest revision listing read; a large repository's is under 1 MiB.
pub const max_listing_bytes = 16 << 20;
/// The most files a listing may hold.
pub const max_files = 100_000;
/// The longest file path in a repository accepted.
pub const max_path_len = 1024;
/// The largest size accepted, of a file or a listing's files in all, 2^50
/// bytes (about 1.1 PB), so sums of sizes can't overflow.
pub const max_size = 1 << 50;
/// The largest download count or parameter total accepted, 2^50, so sums
/// of counts can't overflow.
pub const max_count = 1 << 50;

/// Whether downloads need a token: `gated` in the listing is `false`,
/// `"auto"`, or `"manual"`, the latter two needing the user to accept the
/// repository's terms first.
pub const Gated = enum { open, auto, manual };

pub const File = struct {
    /// Relative to the repository's root, as the listing gives it.
    path: []const u8,
    size: u64,
    /// Lowercase hex; given for files in Git LFS, `null` for the small files
    /// outside it, which the Hub lists only with a Git hash.
    sha256: ?[64]u8,
};

pub const Revision = struct {
    /// The commit, lowercase hex.
    sha: [40]u8,
    gated: Gated,
    files: []File,
};

pub const ParseError = error{ InvalidListing, TooManyFiles, TooLarge, OutOfMemory };

const Listing = struct {
    sha: []const u8,
    gated: std.json.Value = .{ .bool = false },
    siblings: []const Sibling,

    const Sibling = struct {
        rfilename: []const u8,
        size: ?u64 = null,
        lfs: ?struct { sha256: []const u8, size: u64 } = null,
    };
};

/// Parses a listing; the paths are allocated from `arena`.
pub fn parseRevision(arena: std.mem.Allocator, json: []const u8) ParseError!Revision {
    if (json.len > max_listing_bytes) return error.InvalidListing;
    const listing = std.json.parseFromSliceLeaky(Listing, arena, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidListing,
    };
    var revision: Revision = .{
        .sha = hex(40, listing.sha) orelse return error.InvalidListing,
        .gated = switch (listing.gated) {
            .bool => |b| if (b) .manual else .open,
            .string => |s| if (std.mem.eql(u8, s, "auto")) .auto else if (std.mem.eql(u8, s, "manual")) .manual else return error.InvalidListing,
            else => return error.InvalidListing,
        },
        .files = undefined,
    };
    if (listing.siblings.len > max_files) return error.TooManyFiles;
    const files = try arena.alloc(File, listing.siblings.len);
    var total: u64 = 0;
    for (listing.siblings, files) |s, *f| {
        if (s.rfilename.len == 0 or s.rfilename.len > max_path_len) return error.InvalidListing;
        f.* = .{ .path = s.rfilename, .size = s.size orelse return error.InvalidListing, .sha256 = null };
        if (f.size > max_size - total) return error.TooLarge;
        total += f.size;
        if (s.lfs) |lfs| {
            if (lfs.size != f.size) return error.InvalidListing;
            f.sha256 = hex(64, lfs.sha256) orelse return error.InvalidListing;
        }
    }
    // No path twice, as each names one file on disk.
    const paths = try arena.alloc([]const u8, files.len);
    for (files, paths) |f, *p| p.* = f.path;
    std.mem.sort([]const u8, paths, {}, struct {
        fn f(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.f);
    if (paths.len > 1) for (paths[1..], paths[0 .. paths.len - 1]) |a, b| if (std.mem.eql(u8, a, b)) return error.InvalidListing;
    revision.files = files;
    return revision;
}

/// `text` as `n` lowercase hex digits, or `null` if it isn't.
fn hex(comptime n: usize, text: []const u8) ?[n]u8 {
    if (text.len != n) return null;
    var out: [n]u8 = undefined;
    for (text, &out) |c, *o| o.* = switch (c) {
        '0'...'9', 'a'...'f' => c,
        else => return null,
    };
    return out;
}

/// The largest model info read for downloads.
pub const max_info_bytes = 1 << 20;

/// What a model's info (`GET /api/models/OWNER/NAME?expand[]=downloads
/// &expand[]=safetensors`) says: recent downloads, and the parameter total
/// of its safetensors files, each null if absent; either above `max_count`
/// refuses the info.
pub const Info = struct { downloads: ?u64, params: ?u64 };

pub fn parseInfo(arena: std.mem.Allocator, json: []const u8) ?Info {
    if (json.len > max_info_bytes) return null;
    const Raw = struct { downloads: ?u64 = null, safetensors: ?struct { total: u64 } = null };
    const raw = std.json.parseFromSliceLeaky(Raw, arena, json, .{ .ignore_unknown_fields = true }) catch return null;
    if ((raw.downloads orelse 0) > max_count) return null;
    if (raw.safetensors) |s| if (s.total > max_count) return null;
    return .{ .downloads = raw.downloads, .params = if (raw.safetensors) |s| (if (s.total > 0) s.total else null) else null };
}

test "parses model info" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const full = parseInfo(arena, "{\"_id\":\"x\",\"id\":\"o/n\",\"downloads\":1926019,\"safetensors\":{\"parameters\":{\"BF16\":1},\"total\":27000000000}}").?;
    try testing.expectEqual(@as(?u64, 1926019), full.downloads);
    try testing.expectEqual(@as(?u64, 27000000000), full.params);
    const bare = parseInfo(arena, "{}").?;
    try testing.expectEqual(@as(?u64, null), bare.downloads);
    try testing.expectEqual(@as(?u64, null), bare.params);
    for ([_][]const u8{ "", "[]", "{\"downloads\":-1}", "{\"downloads\":\"many\"}", "{\"safetensors\":{}}", "{\"downloads\":1125899906842625}", "{\"safetensors\":{\"total\":18446744073709551615}}" }) |bad| try testing.expectEqual(@as(?Info, null), parseInfo(arena, bad));
}

fn fuzzDownloads(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [512]u8 = undefined;
    const len = smith.slice(&buf);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const info = parseInfo(arena_state.allocator(), buf[0..len]) orelse return;
    try testing.expect((info.downloads orelse 0) <= max_count and (info.params orelse 0) <= max_count);
}

// Untrusted input: the Hub's JSON, or whatever answers at `--endpoint`.
test "fuzz: arbitrary model info" {
    try std.testing.fuzz({}, fuzzDownloads, .{ .corpus = &.{"{\"id\":\"o/n\",\"downloads\":5}"} });
}

/// The path of a revision's listing, for names checked by `spec.isName`.
pub fn listingPath(arena: std.mem.Allocator, owner: []const u8, name: []const u8, revision: []const u8) error{OutOfMemory}![]const u8 {
    return std.fmt.allocPrint(arena, "/api/models/{s}/{s}/revision/{s}?blobs=true", .{ owner, name, revision });
}

/// The path that downloads a file at a commit.
pub fn resolvePath(arena: std.mem.Allocator, owner: []const u8, name: []const u8, sha: []const u8, path: []const u8) error{OutOfMemory}![]const u8 {
    return std.fmt.allocPrint(arena, "/{s}/{s}/resolve/{s}/{s}", .{ owner, name, sha, path });
}

test "parses a listing" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const rev = try parseRevision(arena, @embedFile("hub/testdata/tiny-random-gpt2.json"));
    try testing.expectEqualStrings("71034c5d8bde858ff824298bdedc65515b97d2b9", &rev.sha);
    try testing.expectEqual(Gated.open, rev.gated);
    try testing.expectEqual(@as(usize, 10), rev.files.len);
    try testing.expectEqualStrings(".gitattributes", rev.files[0].path);
    try testing.expectEqual(@as(?[64]u8, null), rev.files[0].sha256);
    const st = rev.files[3];
    try testing.expectEqualStrings("model.safetensors", st.path);
    try testing.expectEqual(@as(u64, 453864), st.size);
    try testing.expectEqualStrings("8111d5afb0715dbf5a31396d31432cb56370ba23f6650a035ea0fc8a20b4e500", &st.sha256.?);
}

test "reads gated" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const sha = "0e9e39f249a16976918f6564b8830bc894c89659";
    try testing.expectEqual(Gated.manual, (try parseRevision(arena, "{\"sha\":\"" ++ sha ++ "\",\"gated\":\"manual\",\"siblings\":[]}")).gated);
    try testing.expectEqual(Gated.auto, (try parseRevision(arena, "{\"sha\":\"" ++ sha ++ "\",\"gated\":\"auto\",\"siblings\":[]}")).gated);
    try testing.expectError(error.InvalidListing, parseRevision(arena, "{\"sha\":\"" ++ sha ++ "\",\"gated\":\"maybe\",\"siblings\":[]}"));
}

test "refuses malformed listings" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const sha = "0e9e39f249a16976918f6564b8830bc894c89659";
    for ([_][]const u8{
        "",
        "[]",
        "{\"siblings\":[]}",
        "{\"sha\":\"main\",\"siblings\":[]}",
        "{\"sha\":\"" ++ sha ++ "\"}",
        // No size: a listing without `blobs=true`.
        "{\"sha\":\"" ++ sha ++ "\",\"siblings\":[{\"rfilename\":\"a\"}]}",
        "{\"sha\":\"" ++ sha ++ "\",\"siblings\":[{\"rfilename\":\"\",\"size\":1}]}",
        "{\"sha\":\"" ++ sha ++ "\",\"siblings\":[{\"rfilename\":\"a\",\"size\":2,\"lfs\":{\"sha256\":\"ab\",\"size\":2}}]}",
        "{\"sha\":\"" ++ sha ++ "\",\"siblings\":[{\"rfilename\":\"a\",\"size\":2,\"lfs\":{\"sha256\":\"8111d5afb0715dbf5a31396d31432cb56370ba23f6650a035ea0fc8a20b4e500\",\"size\":3}}]}",
        // One path twice.
        "{\"sha\":\"" ++ sha ++ "\",\"siblings\":[{\"rfilename\":\"a\",\"size\":1},{\"rfilename\":\"b\",\"size\":1},{\"rfilename\":\"a\",\"size\":1}]}",
    }) |bad| try testing.expectError(error.InvalidListing, parseRevision(arena, bad));
}

test "refuses a listing of more than max_files" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: std.Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll("{\"sha\":\"0e9e39f249a16976918f6564b8830bc894c89659\",\"siblings\":[");
    for (0..max_files + 1) |i| try out.writer.print("{s}{{\"rfilename\":\"f{d}\",\"size\":1}}", .{ if (i == 0) "" else ",", i });
    try out.writer.writeAll("]}");
    try testing.expectError(error.TooManyFiles, parseRevision(arena, out.written()));
}

test "refuses sizes past max_size" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const head = "{\"sha\":\"0e9e39f249a16976918f6564b8830bc894c89659\",\"siblings\":[";
    _ = try parseRevision(arena, head ++ "{\"rfilename\":\"a\",\"size\":1125899906842624}]}");
    try testing.expectError(error.TooLarge, parseRevision(arena, head ++ "{\"rfilename\":\"a\",\"size\":1125899906842625}]}"));
    try testing.expectError(error.TooLarge, parseRevision(arena, head ++ "{\"rfilename\":\"a\",\"size\":1125899906842624},{\"rfilename\":\"b\",\"size\":1}]}"));
    try testing.expectError(error.TooLarge, parseRevision(arena, head ++ "{\"rfilename\":\"a\",\"size\":18446744073709551615}]}"));
}

fn fuzzListing(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [4096]u8 = undefined;
    const len = smith.slice(&buf);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const rev = parseRevision(arena_state.allocator(), buf[0..len]) catch return;
    for (rev.sha) |c| try testing.expect(std.ascii.isHex(c) and !std.ascii.isUpper(c));
    var total: u64 = 0;
    for (rev.files) |f| {
        try testing.expect(f.path.len > 0 and f.path.len <= max_path_len);
        total += f.size;
        try testing.expect(total <= max_size);
        if (f.sha256) |h| for (h) |c| try testing.expect(std.ascii.isHex(c) and !std.ascii.isUpper(c));
    }
}

// Untrusted input: the Hub's JSON, or whatever answers at `--endpoint`.
test "fuzz: arbitrary listings" {
    try std.testing.fuzz({}, fuzzListing, .{ .corpus = &.{
        @embedFile("hub/testdata/tiny-random-gpt2.json"),
        "{\"sha\":\"0e9e39f249a16976918f6564b8830bc894c89659\",\"gated\":\"auto\",\"siblings\":[{\"rfilename\":\"a\",\"size\":1}]}",
    } });
}
