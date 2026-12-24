//! A TOML parser for the subset models.dev's files use: `[table]` and
//! `[[name]]` headers with one-part keys, bare and quoted keys,
//! basic and literal strings, integers (with `_`), floats, booleans, arrays,
//! one-line inline tables, and comments. Anything else (dotted keys, dotted
//! headers, multiline strings, dates, `inf`, `nan`, other bases) is refused
//! as `Unsupported` rather than guessed at. The input is untrusted.

const std = @import("std");
const testing = std.testing;

/// The largest document parsed; models.dev's largest file is under 8 KB.
pub const max_bytes = 64 << 10;
/// The deepest nesting of arrays and inline tables.
pub const max_depth = 32;
/// The most keys in one table, so finding duplicates, a scan per key, stays
/// cheap; models.dev's tables have a few dozen.
pub const max_keys = 1024;

pub const Value = union(enum) {
    string: []const u8,
    integer: i64,
    float: f64,
    boolean: bool,
    array: *Array,
    table: *Table,
};

pub const Array = struct {
    items: std.ArrayList(Value) = .empty,
    /// Made by `[[name]]` headers, which may append only to such arrays.
    of_tables: bool = false,
};

pub const Table = struct {
    entries: std.ArrayList(Entry) = .empty,

    pub const Entry = struct { key: []const u8, value: Value };

    pub fn get(t: *const Table, key: []const u8) ?Value {
        for (t.entries.items) |e| if (std.mem.eql(u8, e.key, key)) return e.value;
        return null;
    }
};

pub const Error = error{
    TooLarge,
    InvalidUtf8,
    Unsupported,
    Syntax,
    DuplicateKey,
    TooManyKeys,
    TooDeep,
    OutOfMemory,
};

/// Where parsing failed: its 1-based line.
pub const Diagnostic = struct { line: usize = 0 };

/// Parses `text`; strings are allocated from `arena` or sliced from `text`.
pub fn parse(arena: std.mem.Allocator, text: []const u8, diag: *Diagnostic) Error!*Table {
    if (text.len > max_bytes) return error.TooLarge;
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
    var p: Parser = .{ .arena = arena, .text = text };
    const root = try arena.create(Table);
    root.* = .{};
    p.document(root) catch |err| {
        diag.line = 1 + std.mem.count(u8, text[0..@min(p.pos, text.len)], "\n");
        return err;
    };
    return root;
}

const Parser = struct {
    arena: std.mem.Allocator,
    text: []const u8,
    pos: usize = 0,
    depth: usize = 0,

    fn peek(p: *Parser) ?u8 {
        return if (p.pos < p.text.len) p.text[p.pos] else null;
    }

    fn skipSpace(p: *Parser) void {
        while (p.peek()) |c| : (p.pos += 1) if (c != ' ' and c != '\t') break;
    }

    fn skipComment(p: *Parser) void {
        if (p.peek() != '#') return;
        while (p.peek()) |c| : (p.pos += 1) if (c == '\n') break;
    }

    /// Spaces, then an optional comment, then a newline or the end.
    fn endLine(p: *Parser) Error!void {
        p.skipSpace();
        p.skipComment();
        if (p.peek()) |c| {
            if (c == '\r' and p.pos + 1 < p.text.len and p.text[p.pos + 1] == '\n') p.pos += 1;
            if (p.peek() != '\n') return error.Syntax;
            p.pos += 1;
        }
    }

    /// Whitespace, newlines, and comments, as allowed inside arrays.
    fn skipBlank(p: *Parser) void {
        while (p.peek()) |c| switch (c) {
            ' ', '\t', '\r', '\n' => p.pos += 1,
            '#' => p.skipComment(),
            else => return,
        };
    }

    fn document(p: *Parser, root: *Table) Error!void {
        var current = root;
        while (true) {
            p.skipBlank();
            const c = p.peek() orelse return;
            if (c == '[') {
                current = try p.header(root);
            } else {
                try p.keyValue(current);
                try p.endLine();
            }
        }
    }

    fn header(p: *Parser, root: *Table) Error!*Table {
        p.pos += 1;
        const many = p.peek() == '[';
        if (many) p.pos += 1;
        p.skipSpace();
        const name = try p.key();
        p.skipSpace();
        if (p.peek() == '.') return error.Unsupported;
        if (p.peek() != ']') return error.Syntax;
        p.pos += 1;
        if (many) {
            if (p.peek() != ']') return error.Syntax;
            p.pos += 1;
        }
        try p.endLine();
        const table = try p.arena.create(Table);
        table.* = .{};
        if (many) {
            const list = if (root.get(name)) |existing| switch (existing) {
                .array => |a| if (a.of_tables) a else return error.DuplicateKey,
                else => return error.DuplicateKey,
            } else new: {
                if (root.entries.items.len == max_keys) return error.TooManyKeys;
                const a = try p.arena.create(Array);
                a.* = .{ .of_tables = true };
                try root.entries.append(p.arena, .{ .key = name, .value = .{ .array = a } });
                break :new a;
            };
            try list.items.append(p.arena, .{ .table = table });
        } else {
            if (root.get(name) != null) return error.DuplicateKey;
            if (root.entries.items.len == max_keys) return error.TooManyKeys;
            try root.entries.append(p.arena, .{ .key = name, .value = .{ .table = table } });
        }
        return table;
    }

    fn keyValue(p: *Parser, table: *Table) Error!void {
        const k = try p.key();
        p.skipSpace();
        if (p.peek() == '.') return error.Unsupported;
        if (p.peek() != '=') return error.Syntax;
        p.pos += 1;
        p.skipSpace();
        const v = try p.value();
        if (table.get(k) != null) return error.DuplicateKey;
        if (table.entries.items.len == max_keys) return error.TooManyKeys;
        try table.entries.append(p.arena, .{ .key = k, .value = v });
    }

    fn key(p: *Parser) Error![]const u8 {
        const c = p.peek() orelse return error.Syntax;
        if (c == '"') return p.basicString();
        if (c == '\'') return p.literalString();
        const start = p.pos;
        while (p.peek()) |b| : (p.pos += 1) switch (b) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', '-' => {},
            else => break,
        };
        if (p.pos == start) return error.Syntax;
        return p.text[start..p.pos];
    }

    fn value(p: *Parser) Error!Value {
        const c = p.peek() orelse return error.Syntax;
        return switch (c) {
            '"' => .{ .string = try p.basicString() },
            '\'' => .{ .string = try p.literalString() },
            '[' => .{ .array = try p.array() },
            '{' => .{ .table = try p.inlineTable() },
            't', 'f' => .{ .boolean = try p.boolean() },
            '+', '-', '0'...'9' => p.number(),
            else => if (std.ascii.isAlphabetic(c)) error.Unsupported else error.Syntax,
        };
    }

    fn enter(p: *Parser) Error!void {
        if (p.depth == max_depth) return error.TooDeep;
        p.depth += 1;
    }

    fn array(p: *Parser) Error!*Array {
        try p.enter();
        defer p.depth -= 1;
        p.pos += 1;
        const a = try p.arena.create(Array);
        a.* = .{};
        while (true) {
            p.skipBlank();
            if (p.peek() == ']') break;
            try a.items.append(p.arena, try p.value());
            p.skipBlank();
            if (p.peek() == ',') {
                p.pos += 1;
            } else if (p.peek() != ']') return error.Syntax;
        }
        p.pos += 1;
        return a;
    }

    fn inlineTable(p: *Parser) Error!*Table {
        try p.enter();
        defer p.depth -= 1;
        p.pos += 1;
        const t = try p.arena.create(Table);
        t.* = .{};
        p.skipSpace();
        if (p.peek() == '}') {
            p.pos += 1;
            return t;
        }
        while (true) {
            p.skipSpace();
            try p.keyValue(t);
            p.skipSpace();
            const c = p.peek() orelse return error.Syntax;
            p.pos += 1;
            if (c == '}') return t;
            if (c != ',') return error.Syntax;
        }
    }

    fn boolean(p: *Parser) Error!bool {
        const rest = p.text[p.pos..];
        if (std.mem.startsWith(u8, rest, "true")) {
            p.pos += 4;
        } else if (std.mem.startsWith(u8, rest, "false")) {
            p.pos += 5;
        } else return error.Unsupported;
        if (p.peek()) |c| if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-') return error.Syntax;
        return rest[0] == 't';
    }

    /// Decimal integers and floats, with `_` only between digits.
    fn number(p: *Parser) Error!Value {
        const start = p.pos;
        while (p.peek()) |c| : (p.pos += 1) switch (c) {
            '0'...'9', '_', '.', 'e', 'E', '+', '-' => {},
            ':', 'T', 'Z', 'i', 'n', 'x', 'o', 'b' => return error.Unsupported,
            else => break,
        };
        const raw = p.text[start..p.pos];
        var digits = raw;
        if (digits.len > 0 and (digits[0] == '+' or digits[0] == '-')) digits = digits[1..];
        if (digits.len == 0 or !std.ascii.isDigit(digits[0])) return error.Syntax;
        // Dates (2026-07-21) look like subtraction to the scan above.
        if (digits.len > 4 and std.ascii.isDigit(digits[3]) and digits[4] == '-') return error.Unsupported;
        if (digits.len > 1 and digits[0] == '0' and std.ascii.isDigit(digits[1])) return error.Syntax;
        var buf: [64]u8 = undefined;
        var n: usize = 0;
        var is_float = false;
        for (raw, 0..) |c, i| {
            if (c == '_') {
                const ok = i > 0 and i + 1 < raw.len and std.ascii.isDigit(raw[i - 1]) and std.ascii.isDigit(raw[i + 1]);
                if (!ok) return error.Syntax;
                continue;
            }
            if (c == '.') {
                if (i == 0 or i + 1 == raw.len or !std.ascii.isDigit(raw[i - 1]) or !std.ascii.isDigit(raw[i + 1])) return error.Syntax;
                is_float = true;
            }
            if (c == 'e' or c == 'E') is_float = true;
            if (n == buf.len) return error.Syntax;
            buf[n] = c;
            n += 1;
        }
        const text = buf[0..n];
        if (is_float) {
            const f = std.fmt.parseFloat(f64, text) catch return error.Syntax;
            if (!std.math.isFinite(f)) return error.Syntax;
            return .{ .float = f };
        }
        return .{ .integer = std.fmt.parseInt(i64, text, 10) catch return error.Syntax };
    }

    fn literalString(p: *Parser) Error![]const u8 {
        if (std.mem.startsWith(u8, p.text[p.pos..], "'''")) return error.Unsupported;
        p.pos += 1;
        const start = p.pos;
        while (p.peek()) |c| : (p.pos += 1) {
            if (c == '\'') {
                const s = p.text[start..p.pos];
                p.pos += 1;
                return s;
            }
            if (c == '\n' or (c < 0x20 and c != '\t') or c == 0x7f) return error.Syntax;
        }
        return error.Syntax;
    }

    fn basicString(p: *Parser) Error![]const u8 {
        if (std.mem.startsWith(u8, p.text[p.pos..], "\"\"\"")) return error.Unsupported;
        p.pos += 1;
        const start = p.pos;
        // Without escapes, the string is a slice of the input.
        while (p.peek()) |c| : (p.pos += 1) {
            if (c == '"') {
                const s = p.text[start..p.pos];
                p.pos += 1;
                return s;
            }
            if (c == '\\') break;
            if (c == '\n' or (c < 0x20 and c != '\t') or c == 0x7f) return error.Syntax;
        }
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(p.arena, p.text[start..p.pos]);
        while (p.peek()) |c| {
            p.pos += 1;
            switch (c) {
                '"' => return out.items,
                '\\' => try p.escape(&out),
                '\n', 0x7f => return error.Syntax,
                else => {
                    if (c < 0x20 and c != '\t') return error.Syntax;
                    try out.append(p.arena, c);
                },
            }
        }
        return error.Syntax;
    }

    fn escape(p: *Parser, out: *std.ArrayList(u8)) Error!void {
        const c = p.peek() orelse return error.Syntax;
        p.pos += 1;
        const simple: ?u8 = switch (c) {
            'b' => 0x08,
            't' => '\t',
            'n' => '\n',
            'f' => 0x0c,
            'r' => '\r',
            '"' => '"',
            '\\' => '\\',
            else => null,
        };
        if (simple) |s| return out.append(p.arena, s);
        const len: usize = switch (c) {
            'u' => 4,
            'U' => 8,
            else => return error.Syntax,
        };
        if (p.pos + len > p.text.len) return error.Syntax;
        // `parseInt` would also take a sign and `_`.
        for (p.text[p.pos .. p.pos + len]) |h| if (!std.ascii.isHex(h)) return error.Syntax;
        const code = std.fmt.parseInt(u21, p.text[p.pos .. p.pos + len], 16) catch return error.Syntax;
        p.pos += len;
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(code, &buf) catch return error.Syntax;
        try out.appendSlice(p.arena, buf[0..n]);
    }
};

fn parseTest(arena: std.mem.Allocator, text: []const u8) Error!*Table {
    var diag: Diagnostic = .{};
    return parse(arena, text, &diag);
}

test "parses a models.dev model file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const doc = try parseTest(arena,
        \\# Sources: https://example.com/#x
        \\schema = 2
        \\name = "Qwen3.8 27B"
        \\open_weights = true
        \\release_date = "2026-08-14" # a comment
        \\
        \\[modalities]
        \\input = [
        \\  "text",
        \\  "image/jpeg", # trailing comment
        \\]
        \\output = ["text"]
        \\
        \\[capabilities]
        \\tools = { supported = true, choice = ["auto", "none"] }
        \\temperature = false
        \\
        \\[limit]
        \\context = 262_144
        \\
        \\[[benchmarks]]
        \\name = "Terminal-Bench"
        \\score = 66.4
        \\
        \\[[benchmarks]]
        \\name = "GDPval-AA"
        \\score = 1846
        \\
    );
    try testing.expectEqual(@as(i64, 2), doc.get("schema").?.integer);
    try testing.expectEqualStrings("Qwen3.8 27B", doc.get("name").?.string);
    try testing.expect(doc.get("open_weights").?.boolean);
    try testing.expectEqualStrings("2026-08-14", doc.get("release_date").?.string);
    const input = doc.get("modalities").?.table.get("input").?.array.items.items;
    try testing.expectEqual(@as(usize, 2), input.len);
    try testing.expectEqualStrings("image/jpeg", input[1].string);
    const tools = doc.get("capabilities").?.table.get("tools").?.table;
    try testing.expect(tools.get("supported").?.boolean);
    try testing.expectEqualStrings("none", tools.get("choice").?.array.items.items[1].string);
    try testing.expectEqual(@as(i64, 262_144), doc.get("limit").?.table.get("context").?.integer);
    const benchmarks = doc.get("benchmarks").?.array.items.items;
    try testing.expectEqual(@as(usize, 2), benchmarks.len);
    try testing.expectEqual(@as(f64, 66.4), benchmarks[0].table.get("score").?.float);
    try testing.expectEqual(@as(i64, 1846), benchmarks[1].table.get("score").?.integer);
}

test "parses strings" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const doc = try parseTest(arena, "a = \"x\\ty\\\"z\\u00e9\\U0001F600\"\nb = 'C:\\path'\n\"q k\" = \"图片\"\n");
    try testing.expectEqualStrings("x\ty\"zé😀", doc.get("a").?.string);
    try testing.expectEqualStrings("C:\\path", doc.get("b").?.string);
    try testing.expectEqualStrings("图片", doc.get("q k").?.string);
}

test "refuses what it doesn't parse" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{ "a.b = 1\n", "[a.b]\n", "a = \"\"\"x\"\"\"\n", "a = '''x'''\n", "a = 2026-07-21\n", "a = inf\n", "a = nan\n", "a = 0x10\n", "a = 07:32:00\n" }) |text| {
        try testing.expectError(error.Unsupported, parseTest(arena, text));
    }
    for ([_][]const u8{ "a\n", "a = \n", "= 1\n", "a = 1 2\n", "a = \"x\n", "a = [1,,2]\n", "a = {b = 1,}\n", "a = {b = 1\n", "a = 1__0\n", "a = _1\n", "a = 01\n", "a = 1.\n", "a = .5\n", "a = \"\\q\"\n", "a = \"\\uD800\"\n", "a = \"\\u+0e9\"\n", "a = \"\\u0_e9\"\n", "[a\n", "[[a]\n", "a = truex\n", "a = \"\x01\"\n" }) |text| {
        try testing.expectError(error.Syntax, parseTest(arena, text));
    }
    try testing.expectError(error.DuplicateKey, parseTest(arena, "a = 1\na = 2\n"));
    try testing.expectError(error.DuplicateKey, parseTest(arena, "[a]\n[a]\n"));
    try testing.expectError(error.DuplicateKey, parseTest(arena, "a = []\n[[a]]\n"));
    try testing.expectError(error.InvalidUtf8, parseTest(arena, "a = \"\xff\"\n"));
    var many: std.ArrayList(u8) = .empty;
    for (0..max_keys + 1) |i| try many.print(arena, "k{d} = 1\n", .{i});
    try testing.expectError(error.TooManyKeys, parseTest(arena, many.items));
    try testing.expectError(error.TooDeep, parseTest(arena, "a = " ++ @as([max_depth + 1]u8, @splat('[')) ++ "\n"));
    try testing.expectError(error.TooLarge, parseTest(arena, &@as([max_bytes + 1]u8, @splat(' '))));
    var diag: Diagnostic = .{};
    try testing.expectError(error.Syntax, parse(arena, "a = 1\n\nb = ?\n", &diag));
    try testing.expectEqual(@as(usize, 3), diag.line);
}

fn fuzzParse(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [2048]u8 = undefined;
    const len = smith.slice(&buf);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var diag: Diagnostic = .{};
    const doc = parse(arena_state.allocator(), buf[0..len], &diag) catch return;
    try checkTable(doc, 0);
}

/// Whatever parses has unique keys and valid UTF-8 strings.
fn checkTable(t: *const Table, depth: usize) !void {
    try testing.expect(depth <= max_depth + 1);
    for (t.entries.items, 0..) |e, i| {
        try testing.expect(std.unicode.utf8ValidateSlice(e.key));
        for (t.entries.items[i + 1 ..]) |other| try testing.expect(!std.mem.eql(u8, e.key, other.key));
        try checkValue(e.value, depth + 1);
    }
}

fn checkValue(v: Value, depth: usize) anyerror!void {
    switch (v) {
        .string => |s| try testing.expect(std.unicode.utf8ValidateSlice(s)),
        .float => |f| try testing.expect(std.math.isFinite(f)),
        .array => |a| for (a.items.items) |item| try checkValue(item, depth + 1),
        .table => |t| try checkTable(t, depth),
        .integer, .boolean => {},
    }
}

// Untrusted input: models.dev's files, from a Git submodule anyone can change upstream.
test "fuzz: arbitrary TOML" {
    try std.testing.fuzz({}, fuzzParse, .{ .corpus = &.{
        "a = 1\n[t]\nb = \"x\"\n[[r]]\nc = [1, 2.5, true]\nd = { e = 'f' }\n",
        "a = \"\\u00e9\\n\"\n# c\n",
        "[[a]]\n[[a]]\nx = 1_000\n",
    } });
}
