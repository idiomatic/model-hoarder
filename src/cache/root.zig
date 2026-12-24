//! A cache of the Hub's successful answers on disk, so repeated runs don't
//! repeat requests. An answer about a commit (a listing at a commit, a file
//! at a commit) never changes, so it's kept until deleted; any other expires
//! after a maximum age. Entries are private to the user (0600, in a 0700
//! folder), as answers to requests with a token may be gated.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;

/// The first line of every entry, so a stray or older file is ignored.
const magic = "model-hoarder cache 1\n";

pub const Cache = struct {
    dir: Io.Dir,
    /// Seconds an answer that isn't about a commit stays fresh.
    max_age: i64,
    /// Now, in seconds since the epoch, fixed for a run.
    now: i64,

    /// Opens, creating if need be, the cache folder at `path`; one that
    /// already existed is made 0700 if others could reach it, which fails
    /// unless the user owns it.
    pub fn open(io: Io, path: []const u8, max_age: i64) !Cache {
        const dir = try Io.Dir.cwd().createDirPathOpen(io, path, .{ .permissions = if (Io.File.Permissions.has_executable_bit) .fromMode(0o700) else .default_dir });
        errdefer dir.close(io);
        if (Io.File.Permissions.has_executable_bit) {
            if ((try dir.stat(io)).permissions.toMode() & 0o077 != 0) try dir.setPermissions(io, .fromMode(0o700));
        }
        return .{ .dir = dir, .max_age = max_age, .now = Io.Clock.real.now(io).toSeconds() };
    }

    pub fn close(c: *Cache, io: Io) void {
        c.dir.close(io);
    }

    /// The cached answer for `url`, copied into `buf`, if fresh and it fits.
    pub fn get(c: Cache, io: Io, url: []const u8, buf: []u8) ?[]u8 {
        const name = key(url);
        // A regular file only, not followed if a link, and checked before
        // opening, so a FIFO can't block the open.
        const st = c.dir.statFile(io, &name, .{ .follow_symlinks = false }) catch return null;
        if (st.kind != .file) return null;
        var file = c.dir.openFile(io, &name, .{ .follow_symlinks = false, .allow_directory = false }) catch return null;
        defer file.close(io);
        const opened = file.stat(io) catch return null;
        if (opened.kind != .file or opened.inode != st.inode) return null;
        var head_buf: [128]u8 = undefined;
        var r = file.reader(io, &head_buf);
        const fetched, const len = readHead(&r.interface) orelse return null;
        if (len > buf.len) return null;
        if (!isPinned(url) and (c.now - fetched >= c.max_age or fetched > c.now)) return null;
        r.interface.readSliceAll(buf[0..len]) catch return null;
        // A whole entry, and nothing after it.
        _ = r.interface.peekByte() catch |err| switch (err) {
            error.EndOfStream => return buf[0..len],
            else => return null,
        };
        return null;
    }

    /// Stores `body` as the answer for `url`, best effort: a cache that can't
    /// be written costs requests, not correctness.
    pub fn put(c: Cache, io: Io, url: []const u8, body: []const u8) void {
        const name = key(url);
        var af = c.dir.createFileAtomic(io, &name, .{
            .replace = true,
            .permissions = if (Io.File.Permissions.has_executable_bit) .fromMode(0o600) else .default_file,
        }) catch return;
        defer af.deinit(io);
        var head: [96]u8 = undefined;
        const h = std.fmt.bufPrint(&head, magic ++ "{d}\n{d}\n", .{ c.now, body.len }) catch return;
        af.file.writeStreamingAll(io, h) catch return;
        af.file.writeStreamingAll(io, body) catch return;
        af.replace(io) catch return;
    }
};

/// An entry's header: `magic`, then when it was fetched and its body's
/// length, each on a line ended by a newline; null if it's anything else.
fn readHead(r: *Io.Reader) ?struct { i64, usize } {
    const head = r.takeDelimiterInclusive('\n') catch return null;
    if (!std.mem.eql(u8, head, magic)) return null;
    const time_line = r.takeDelimiterInclusive('\n') catch return null;
    const fetched = std.fmt.parseInt(i64, time_line[0 .. time_line.len - 1], 10) catch return null;
    const len_line = r.takeDelimiterInclusive('\n') catch return null;
    const len = std.fmt.parseInt(usize, len_line[0 .. len_line.len - 1], 10) catch return null;
    return .{ fetched, len };
}

/// An entry's file name: the SHA-256 of its URL, in hex.
fn key(url: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(url, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

/// Whether `url` asks about a commit, whose answer never changes: a listing
/// at `/revision/COMMIT?` or a file at `/resolve/COMMIT/`, COMMIT 40 hex digits.
pub fn isPinned(url: []const u8) bool {
    const scheme = std.mem.indexOf(u8, url, "://") orelse return false;
    const slash = std.mem.indexOfScalarPos(u8, url, scheme + 3, '/') orelse return false;
    var path = url[slash + 1 ..];
    // `api/models/OWNER/NAME/revision/COMMIT?…` or `OWNER/NAME/resolve/COMMIT/…`,
    // by position, so an owner or name like `revision` can't pass for one.
    var marker: []const u8 = "resolve";
    var end: u8 = '/';
    if (std.mem.startsWith(u8, path, "api/models/")) {
        path = path["api/models/".len..];
        marker = "revision";
        end = '?';
    }
    var it = std.mem.splitScalar(u8, path, '/');
    _ = it.next() orelse return false;
    _ = it.next() orelse return false;
    if (!std.mem.eql(u8, it.next() orelse return false, marker)) return false;
    const rest = it.rest();
    if (rest.len <= 40 or rest[40] != end) return false;
    for (rest[0..40]) |ch| switch (ch) {
        '0'...'9', 'a'...'f' => {},
        else => return false,
    };
    return true;
}

test "tells answers about a commit from the rest" {
    const sha = "71034c5d8bde858ff824298bdedc65515b97d2b9";
    try testing.expect(isPinned("https://huggingface.co/api/models/o/n/revision/" ++ sha ++ "?blobs=true"));
    try testing.expect(isPinned("https://huggingface.co/o/n/resolve/" ++ sha ++ "/config.json"));
    try testing.expect(!isPinned("https://huggingface.co/api/models/o/n/revision/main?blobs=true"));
    try testing.expect(!isPinned("https://huggingface.co/o/n/resolve/main/config.json"));
    try testing.expect(!isPinned("https://huggingface.co/api/models/o/n?expand%5B%5D=downloads"));
    // An owner or name that reads like the marker isn't a commit's answer.
    try testing.expect(!isPinned("https://huggingface.co/api/models/revision/" ++ sha ++ "?expand%5B%5D=downloads"));
    try testing.expect(!isPinned("https://huggingface.co/api/models/o/revision/" ++ sha ++ "?expand%5B%5D=downloads"));
    try testing.expect(!isPinned("https://huggingface.co/resolve/" ++ sha ++ "/x"));
}

test "keeps answers, expires the unpinned, and ignores damaged entries" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const path = try tmp.dir.realPathFileAlloc(io, ".", arena_state.allocator());
    var c = try Cache.open(io, try std.fs.path.join(arena_state.allocator(), &.{ path, "cache" }), 3600);
    defer c.close(io);
    var buf: [64]u8 = undefined;
    const fresh = "https://h/api/models/o/n?expand%5B%5D=downloads";
    const pinned = "https://h/o/n/resolve/71034c5d8bde858ff824298bdedc65515b97d2b9/a";
    try testing.expectEqual(@as(?[]u8, null), c.get(io, fresh, &buf));
    c.put(io, fresh, "{\"downloads\":5}");
    c.put(io, pinned, "aaa");
    try testing.expectEqualStrings("{\"downloads\":5}", c.get(io, fresh, &buf).?);
    // Too big for the buffer: a miss.
    try testing.expectEqual(@as(?[]u8, null), c.get(io, fresh, buf[0..3]));
    // A day later, the unpinned one has expired; the pinned one hasn't.
    c.now += 86400;
    try testing.expectEqual(@as(?[]u8, null), c.get(io, fresh, &buf));
    try testing.expectEqualStrings("aaa", c.get(io, pinned, &buf).?);
    // A truncated entry is a miss.
    const name = key(pinned);
    try c.dir.writeFile(io, .{ .sub_path = &name, .data = magic ++ "0\n5\naaa" });
    try testing.expectEqual(@as(?[]u8, null), c.get(io, pinned, &buf));
    try c.dir.writeFile(io, .{ .sub_path = &name, .data = magic ++ "0\n3\naaaa" });
    try testing.expectEqual(@as(?[]u8, null), c.get(io, pinned, &buf));
    try c.dir.writeFile(io, .{ .sub_path = &name, .data = "something else\n" });
    try testing.expectEqual(@as(?[]u8, null), c.get(io, pinned, &buf));
    if (Io.File.Permissions.has_executable_bit) {
        const file = try c.dir.openFile(io, &key(fresh), .{});
        defer file.close(io);
        try testing.expectEqual(@as(std.posix.mode_t, 0o600), (try file.stat(io)).permissions.toMode() & 0o777);
    }
}

test "reads only regular entries, and makes a loose folder private" {
    if (!Io.File.Permissions.has_executable_bit) return;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const path = try std.fs.path.join(arena, &.{ try tmp.dir.realPathFileAlloc(io, ".", arena), "cache" });
    try tmp.dir.createDirPath(io, "cache");
    {
        var loose = try tmp.dir.openDir(io, "cache", .{});
        defer loose.close(io);
        try loose.setPermissions(io, .fromMode(0o755));
    }
    var c = try Cache.open(io, path, 3600);
    defer c.close(io);
    try testing.expectEqual(@as(std.posix.mode_t, 0o700), (try c.dir.stat(io)).permissions.toMode() & 0o777);
    // A link to a valid entry, and a FIFO, are misses, the FIFO without
    // blocking.
    var buf: [64]u8 = undefined;
    const pinned = "https://h/o/n/resolve/71034c5d8bde858ff824298bdedc65515b97d2b9/a";
    const other = "https://h/o/n/resolve/71034c5d8bde858ff824298bdedc65515b97d2b9/b";
    c.put(io, other, "aaa");
    try c.dir.symLink(io, &key(other), &key(pinned), .{});
    try testing.expectEqual(@as(?[]u8, null), c.get(io, pinned, &buf));
    const fifo = "https://h/o/n/resolve/71034c5d8bde858ff824298bdedc65515b97d2b9/c";
    _ = try std.process.run(arena, io, .{ .argv = &.{ "mkfifo", try std.fs.path.join(arena, &.{ path, &key(fifo) }) } });
    try testing.expectEqual(@as(?[]u8, null), c.get(io, fifo, &buf));
}

test "refuses a header cut short" {
    for ([_][]const u8{ magic ++ "0", magic ++ "0\n5", magic, "x\n0\n0\n", magic ++ "a\n0\n" }) |bad| {
        var r: Io.Reader = .fixed(bad);
        try testing.expectEqual(null, readHead(&r));
    }
    var r: Io.Reader = .fixed(magic ++ "7\n5\nhello");
    try testing.expectEqual(.{ @as(i64, 7), @as(usize, 5) }, readHead(&r).?);
}

fn fuzzHead(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [256]u8 = undefined;
    const len = smith.slice(&buf);
    var r: Io.Reader = .fixed(buf[0..len]);
    // Whatever the bytes, a header is read or refused, never trapped on.
    _ = readHead(&r);
}

test "fuzz: arbitrary cache entries" {
    try std.testing.fuzz({}, fuzzHead, .{ .corpus = &.{ magic ++ "0", magic ++ "1\n2\nab", "\n\n\n" } });
}
