//! Repository specs: `OWNER/NAME[@REVISION][:PATTERN,...]`, from the command
//! line, a batch file, or a `variants --list` file, and the glob patterns that
//! pick a repository's files. A list may come from anyone, so both are parsed
//! as untrusted.

const std = @import("std");
const testing = std.testing;

/// The longest spec, line, or pattern accepted.
pub const max_spec_len = 512;
/// The most patterns one spec may give.
pub const max_patterns = 32;
/// The most specs a `variants --list` file may hold.
pub const max_specs = 1000;
/// The largest `variants --list` file read.
pub const max_list_bytes = 1 << 20;
/// The longest owner, name, or revision (Hugging Face allows 96).
pub const max_name_len = 96;

pub const Spec = struct {
    owner: []const u8,
    name: []const u8,
    /// A branch, tag, or commit; resolved to a commit when the spec is read.
    revision: []const u8 = "main",
    /// Globs over a file's path in the repository; none means every file.
    patterns: []const []const u8 = &.{},
};

pub const Error = error{
    TooLong,
    MissingSlash,
    InvalidOwner,
    InvalidName,
    InvalidRevision,
    EmptyPattern,
    InvalidPattern,
    TooManyPatterns,
    OutOfMemory,
};

/// Parses one spec; slices of `text` are kept, and the pattern list is
/// allocated from `arena`.
pub fn parse(arena: std.mem.Allocator, text: []const u8) Error!Spec {
    if (text.len > max_spec_len) return error.TooLong;
    const colon = std.mem.indexOfScalar(u8, text, ':');
    const repo = text[0 .. colon orelse text.len];
    const at = std.mem.indexOfScalar(u8, repo, '@');
    const id = repo[0 .. at orelse repo.len];
    const slash = std.mem.indexOfScalar(u8, id, '/') orelse return error.MissingSlash;
    var spec: Spec = .{ .owner = id[0..slash], .name = id[slash + 1 ..] };
    if (!isName(spec.owner)) return error.InvalidOwner;
    if (!isName(spec.name)) return error.InvalidName;
    if (at) |a| {
        spec.revision = repo[a + 1 ..];
        if (!isName(spec.revision)) return error.InvalidRevision;
    }
    if (colon) |c| {
        var list: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, text[c + 1 ..], ',');
        while (it.next()) |pattern| {
            if (pattern.len == 0) return error.EmptyPattern;
            for (pattern) |ch| if (ch < 0x20 or ch > 0x7e) return error.InvalidPattern;
            if (list.items.len == max_patterns) return error.TooManyPatterns;
            try list.append(arena, pattern);
        }
        spec.patterns = list.items;
    }
    return spec;
}

/// Where a `variants --list` file failed: its 1-based line.
pub const Diagnostic = struct { line: usize = 0 };

pub const ListError = Error || error{ TooManySpecs, TooLarge };

/// Parses a `variants --list` file: one spec a line; blank lines and lines starting with
/// `#` are skipped, and surrounding spaces and tabs trimmed.
pub fn parseList(arena: std.mem.Allocator, text: []const u8, diag: *Diagnostic) ListError![]Spec {
    if (text.len > max_list_bytes) return error.TooLarge;
    var specs: std.ArrayList(Spec) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (it.next()) |raw| {
        n += 1;
        diag.line = n;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (specs.items.len == max_specs) return error.TooManySpecs;
        try specs.append(arena, try parse(arena, line));
    }
    diag.line = 0;
    return specs.items;
}

/// Whether `text` is a Hugging Face owner, repository name, or revision as
/// accepted here: letters, digits, `.`, `_`, and `-`, not starting with `.`
/// or `-`, without `..`, and at most `max_name_len` long.
pub fn isName(text: []const u8) bool {
    if (text.len == 0 or text.len > max_name_len) return false;
    if (text[0] == '.' or text[0] == '-') return false;
    if (std.mem.indexOf(u8, text, "..") != null) return false;
    for (text) |c| switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '.', '_', '-' => {},
        else => return false,
    };
    return true;
}

/// Whether `path` matches any of `patterns`, or there are none. A pattern
/// matches the whole path; `*` matches any run of characters, `/` included,
/// and `?` any one character.
pub fn selects(patterns: []const []const u8, path: []const u8) bool {
    if (patterns.len == 0) return true;
    for (patterns) |p| if (matches(p, path)) return true;
    return false;
}

/// Glob matching with backtracking to the last `*`, linear in practice.
pub fn matches(pattern: []const u8, text: []const u8) bool {
    var p: usize = 0;
    var t: usize = 0;
    var star: ?usize = null;
    var resume_at: usize = 0;
    while (t < text.len) {
        if (p < pattern.len and (pattern[p] == '?' or pattern[p] == text[t])) {
            p += 1;
            t += 1;
        } else if (p < pattern.len and pattern[p] == '*') {
            star = p;
            p += 1;
            resume_at = t;
        } else if (star) |s| {
            p = s + 1;
            resume_at += 1;
            t = resume_at;
        } else return false;
    }
    while (p < pattern.len and pattern[p] == '*') p += 1;
    return p == pattern.len;
}

test "parses specs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const plain = try parse(arena, "mlx-community/Qwen3.8-27B-4bit");
    try testing.expectEqualStrings("mlx-community", plain.owner);
    try testing.expectEqualStrings("Qwen3.8-27B-4bit", plain.name);
    try testing.expectEqualStrings("main", plain.revision);
    try testing.expectEqual(@as(usize, 0), plain.patterns.len);

    const full = try parse(arena, "unsloth/Qwen3.8-27B-GGUF@4af51b35:*Q4_K_M*,*.md");
    try testing.expectEqualStrings("4af51b35", full.revision);
    try testing.expectEqual(@as(usize, 2), full.patterns.len);
    try testing.expectEqualStrings("*Q4_K_M*", full.patterns[0]);
    try testing.expectEqualStrings("*.md", full.patterns[1]);

    // A pattern may hold `@` and `/`; only the repository part is split on them.
    const at = try parse(arena, "a/b:dir/x@y");
    try testing.expectEqualStrings("main", at.revision);
    try testing.expectEqualStrings("dir/x@y", at.patterns[0]);

    try testing.expectError(error.MissingSlash, parse(arena, "qwen"));
    try testing.expectError(error.InvalidOwner, parse(arena, "/b"));
    try testing.expectError(error.InvalidName, parse(arena, "a/b/c"));
    try testing.expectError(error.InvalidName, parse(arena, "a/.."));
    try testing.expectError(error.InvalidName, parse(arena, "a/b c"));
    try testing.expectError(error.InvalidRevision, parse(arena, "a/b@"));
    try testing.expectError(error.InvalidRevision, parse(arena, "a/b@refs/pr/1"));
    try testing.expectError(error.EmptyPattern, parse(arena, "a/b:"));
    try testing.expectError(error.EmptyPattern, parse(arena, "a/b:x,,y"));
    try testing.expectError(error.InvalidPattern, parse(arena, "a/b:x\ty"));
    try testing.expectError(error.TooLong, parse(arena, "a/" ++ @as([max_spec_len]u8, @splat('b'))));
}

test "parses list files" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diag: Diagnostic = .{};
    const specs = try parseList(arena, "# batch 1\n\n  a/b \r\nc/d:*.gguf\n", &diag);
    try testing.expectEqual(@as(usize, 2), specs.len);
    try testing.expectEqualStrings("b", specs[0].name);
    try testing.expectEqualStrings("*.gguf", specs[1].patterns[0]);
    try testing.expectError(error.MissingSlash, parseList(arena, "a/b\nbad\n", &diag));
    try testing.expectEqual(@as(usize, 2), diag.line);
}

test "matches globs" {
    try testing.expect(matches("*", ""));
    try testing.expect(matches("*Q4_K_M*", "Qwen3.8-27B-Q4_K_M.gguf"));
    try testing.expect(matches("*Q4_K_M*", "UD-Q4_K_M/Qwen-00001-of-00002.gguf"));
    try testing.expect(matches("*.gguf", "a/b.gguf"));
    try testing.expect(!matches("*.gguf", "a.gguf.part"));
    try testing.expect(matches("model-?????-of-*.safetensors", "model-00001-of-00003.safetensors"));
    try testing.expect(!matches("README.md", "x/README.md"));
    try testing.expect(matches("a*b*c", "aXbYbZc"));
    try testing.expect(!matches("a*b*c", "aXbYbZ"));
    try testing.expect(selects(&.{}, "anything"));
    try testing.expect(selects(&.{ "x", "*.json" }, "config.json"));
}

fn fuzzSpec(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [max_spec_len + 8]u8 = undefined;
    const len = smith.slice(&buf);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const spec = parse(arena_state.allocator(), buf[0..len]) catch return;
    // Whatever parses is safe to put in a URL path and a shell argument.
    try testing.expect(isName(spec.owner) and isName(spec.name) and isName(spec.revision));
    for (spec.patterns) |p| for (p) |c| try testing.expect(c >= 0x20 and c <= 0x7e);
    // Matching stays total on arbitrary text.
    _ = selects(spec.patterns, buf[0..len]);
}

// Untrusted input: specs come from arguments and `variants --list` files.
test "fuzz: arbitrary specs" {
    try std.testing.fuzz({}, fuzzSpec, .{ .corpus = &.{ "a/b@c:*x*,y", "../x", "a/b:", "a/b@:*" } });
}
