//! The built binary, run against a stand-in for the Hub on loopback, and the
//! script it writes, run with the system's `sh` and `curl`.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const exe = @import("cli_options").exe;
const cli_doc = @import("cli_options").cli_doc;
const listing = @embedFile("listing.json");

const testing = std.testing;
const io = testing.io;

const repo = "hf-internal-testing/tiny-random-gpt2";
const sha = "71034c5d8bde858ff824298bdedc65515b97d2b9";
const gated_sha = "0e9e39f249a16976918f6564b8830bc894c89659";
/// The folders of `repo`'s selections `:model.safetensors` and `:nothing`,
/// labeled by their patterns' SHA-256, as neither names a quantization.
const one_file = repo ++ "@sel-e2834112";
const nothing = repo ++ "@sel-72bc30bd";

/// Serves the saved listing, a gated repository's, and each file as its
/// size in `a`s, which the listing's hashes don't match for LFS files: the
/// tests check the script's lines, then run it on small files only.
const Hub = struct {
    server: Io.net.Server,
    group: Io.Group = .init,
    port: u16 = 0,
    /// Where `b.txt` redirects: another origin, by port.
    cdn_port: u16 = 0,
    /// Whether the last request carried an Authorization header.
    saw_auth: bool = false,
    requests: usize = 0,
    /// Refuse the next downloads request with HTTP 429, as the Hub does past its quota.
    throttle_once: bool = false,
    /// Answer requests for the base's config with this status instead.
    config_status: ?std.http.Status = null,

    fn start(h: *Hub) !u16 {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        h.server = try address.listen(io, .{ .reuse_address = true });
        h.port = h.server.socket.address.getPort();
        try h.group.concurrent(io, loop, .{h});
        return h.port;
    }

    fn stop(h: *Hub) void {
        h.group.cancel(io);
        h.server.deinit(io);
    }

    fn loop(h: *Hub) Io.Cancelable!void {
        while (true) {
            const stream = h.server.accept(io) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                else => return,
            };
            h.group.concurrent(io, serveAndClose, .{ h, stream }) catch stream.close(io);
        }
    }

    fn serveAndClose(h: *Hub, stream: Io.net.Stream) Io.Cancelable!void {
        defer stream.close(io);
        h.serve(stream) catch {};
    }

    fn serve(h: *Hub, stream: Io.net.Stream) !void {
        var recv: [8192]u8 = undefined;
        var send: [8192]u8 = undefined;
        var reader = stream.reader(io, &recv);
        var writer = stream.writer(io, &send);
        var server: std.http.Server = .init(&reader.interface, &writer.interface);
        while (true) {
            var request = server.receiveHead() catch return;
            h.requests += 1;
            h.saw_auth = false;
            var it = request.iterateHeaders();
            while (it.next()) |header| if (std.ascii.eqlIgnoreCase(header.name, "authorization")) {
                h.saw_auth = true;
            };
            const target = request.head.target;
            var body_buf: [32 << 10]u8 = undefined;
            if (std.mem.startsWith(u8, target, "/api/models?filter=base_model:quantized:o/base&author=")) {
                const rest = target["/api/models?filter=base_model:quantized:o/base&author=".len..];
                const author = rest[0 .. std.mem.indexOfScalar(u8, rest, '&') orelse rest.len];
                const body: []const u8 = if (std.mem.eql(u8, author, "o"))
                    "[{\"id\":\"o/base-FP8\",\"downloads\":5,\"likes\":1}]"
                else if (std.mem.eql(u8, author, "mlx-community"))
                    "[{\"id\":\"mlx-community/base-4bit\",\"downloads\":10,\"likes\":2,\"tags\":[\"mlx\"]},{\"id\":\"someone/base-4bit\",\"downloads\":1}]"
                else
                    "[]";
                try request.respond(body, .{});
            } else if (std.mem.eql(u8, target, "/api/models/o/base?expand%5B%5D=downloads&expand%5B%5D=safetensors")) {
                if (h.throttle_once) {
                    h.throttle_once = false;
                    try request.respond("", .{ .status = .too_many_requests, .extra_headers = &.{.{ .name = "retry-after", .value = "1" }} });
                } else try request.respond("{\"id\":\"o/base\",\"downloads\":42}", .{});
            } else if (std.mem.eql(u8, target, "/api/models/o/base?expand%5B%5D=safetensors")) {
                // 768 of 1024 parameters are routed experts: 2 layers × 8 × 3 × 4 × 4.
                try request.respond("{\"id\":\"o/base\",\"safetensors\":{\"total\":1024}}", .{});
            } else if (std.mem.eql(u8, target, "/o/base/resolve/main/config.json")) {
                if (h.config_status) |status| {
                    try request.respond("", .{ .status = status });
                    continue;
                }
                try request.respond("{\"hidden_size\":4,\"moe_intermediate_size\":4,\"num_hidden_layers\":2,\"num_experts\":8,\"num_experts_per_tok\":2}", .{});
            } else if (std.mem.eql(u8, target, "/api/models/mlx-community/base-4bit/revision/main?blobs=true")) {
                try request.respond(listing, .{});
            } else if (std.mem.eql(u8, target, "/o/gated/resolve/" ++ gated_sha ++ "/b.txt")) {
                var location_buf: [64]u8 = undefined;
                const location = try std.fmt.bufPrint(&location_buf, "http://127.0.0.1:{d}/cdn/b.txt", .{h.cdn_port});
                try request.respond("", .{ .status = .found, .extra_headers = &.{.{ .name = "location", .value = location }} });
            } else if (std.mem.eql(u8, target, "/cdn/b.txt")) {
                try request.respond("aaa", .{});
            } else if (std.mem.eql(u8, target, "/api/models/" ++ repo ++ "/revision/main?blobs=true")) {
                try request.respond(listing, .{});
            } else if (std.mem.eql(u8, target, "/api/models/o/unsafe/revision/main?blobs=true")) {
                // One file in LFS, and one whose name a shell would split.
                try request.respond("{\"sha\":\"" ++ sha ++ "\",\"siblings\":[{\"rfilename\":\"w.bin\",\"size\":1,\"lfs\":{\"sha256\":\"8111d5afb0715dbf5a31396d31432cb56370ba23f6650a035ea0fc8a20b4e500\",\"size\":1}},{\"rfilename\":\"a b.bin\",\"size\":1,\"lfs\":{\"sha256\":\"8111d5afb0715dbf5a31396d31432cb56370ba23f6650a035ea0fc8a20b4e500\",\"size\":1}}]}", .{});
            } else if (std.mem.eql(u8, target, "/api/models/o/many/revision/main?blobs=true")) {
                // 1,001 files outside LFS, one over the cap.
                var many_buf: [64 << 10]u8 = undefined;
                var many: Io.Writer = .fixed(&many_buf);
                try many.writeAll("{\"sha\":\"" ++ sha ++ "\",\"siblings\":[");
                for (0..1001) |i| try many.print("{s}{{\"rfilename\":\"f{d}\",\"size\":1}}", .{ if (i == 0) "" else ",", i });
                try many.writeAll("]}");
                try request.respond(many.buffered(), .{});
            } else if (std.mem.eql(u8, target, "/api/models/o/gated/revision/main?blobs=true")) {
                try request.respond("{\"sha\":\"" ++ gated_sha ++ "\",\"gated\":\"manual\",\"siblings\":[{\"rfilename\":\"a.txt\",\"size\":3},{\"rfilename\":\"b.txt\",\"size\":3}]}", .{});
            } else if (std.mem.startsWith(u8, target, "/" ++ repo ++ "/resolve/" ++ sha ++ "/") or
                std.mem.startsWith(u8, target, "/mlx-community/base-4bit/resolve/" ++ sha ++ "/") or
                std.mem.startsWith(u8, target, "/o/gated/resolve/" ++ gated_sha ++ "/"))
            {
                const name = target[std.mem.lastIndexOfScalar(u8, target, '/').? + 1 ..];
                const size = sizeOf(name) orelse 3;
                if (size > body_buf.len) {
                    try request.respond("", .{ .status = .not_found });
                    continue;
                }
                @memset(body_buf[0..size], 'a');
                // A resume, `Range: bytes=N-`, as the Hub answers it: the
                // rest (206), or 416 for a file already whole.
                var from: ?usize = null;
                var hs = request.iterateHeaders();
                while (hs.next()) |header| if (std.ascii.eqlIgnoreCase(header.name, "range") and std.mem.startsWith(u8, header.value, "bytes=") and std.mem.endsWith(u8, header.value, "-")) {
                    from = std.fmt.parseInt(usize, header.value[6 .. header.value.len - 1], 10) catch null;
                };
                var range_buf: [64]u8 = undefined;
                if (from) |n| {
                    if (n >= size) {
                        try request.respond("", .{ .status = .range_not_satisfiable, .extra_headers = &.{.{ .name = "content-range", .value = try std.fmt.bufPrint(&range_buf, "bytes */{d}", .{size}) }} });
                    } else try request.respond(body_buf[n..size], .{ .status = .partial_content, .extra_headers = &.{.{ .name = "content-range", .value = try std.fmt.bufPrint(&range_buf, "bytes {d}-{d}/{d}", .{ n, size - 1, size }) }} });
                    if (!request.head.keep_alive) return;
                    continue;
                }
                try request.respond(body_buf[0..size], .{});
            } else try request.respond("{\"error\":\"Repository not found\"}", .{ .status = .unauthorized });
            if (!request.head.keep_alive) return;
        }
    }
};

/// A file's size in the saved listing.
fn sizeOf(name: []const u8) ?usize {
    const sizes = [_]struct { []const u8, usize }{
        .{ ".gitattributes", 791 },
        .{ "config.json", 807 },
        .{ "merges.txt", 4883 },
        .{ "special_tokens_map.json", 90 },
        .{ "tokenizer.json", 17454 },
        .{ "tokenizer_config.json", 236 },
        .{ "vocab.json", 10419 },
    };
    for (sizes) |s| if (std.mem.eql(u8, s[0], name)) return s[1];
    return null;
}

/// A test token in `dir`'s `.cache/huggingface/token`, with `mode` where
/// files have modes.
fn writeToken(dir: Io.Dir, mode: u32) !void {
    try dir.writeFile(io, .{ .sub_path = ".cache/huggingface/token", .data = "hf_test\n" });
    if (builtin.os.tag != .windows) {
        const file = try dir.openFile(io, ".cache/huggingface/token", .{});
        defer file.close(io);
        try file.setPermissions(io, .fromMode(@intCast(mode)));
    }
}

const Run = struct { term: std.process.Child.Term, stdout: []const u8, stderr: []const u8 };

fn run(arena: std.mem.Allocator, home: []const u8, argv: []const []const u8) !Run {
    var environ: std.process.Environ.Map = .init(arena);
    try environ.put("HOME", home);
    const result = try std.process.run(arena, io, .{ .argv = argv, .environ_map = &environ });
    return .{ .term = result.term, .stdout = result.stdout, .stderr = result.stderr };
}

fn exitCode(term: std.process.Child.Term) ?u8 {
    return switch (term) {
        .exited => |code| code,
        else => null,
    };
}

fn shaOfAs(n: usize, buf: *[64]u8) []const u8 {
    var h: std.crypto.hash.sha2.Sha256 = .init(.{});
    for (0..n) |_| h.update("a");
    buf.* = std.fmt.bytesToHex(h.finalResult(), .lower);
    return buf;
}

test "add: selects files, hashes small ones, and runs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmp.dir.realPathFileAlloc(io, ".", arena);

    var hub: Hub = .{ .server = undefined };
    const port = try hub.start();
    defer hub.stop();
    const endpoint = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{port});

    const r = try run(arena, home, &.{ exe, "add", "--parallel", "1", "--endpoint", endpoint, repo ++ ":model.safetensors" });
    if (exitCode(r.term) != 0) std.debug.print("stderr:\n{s}\n", .{r.stderr});
    try testing.expectEqual(@as(?u8, 0), exitCode(r.term));
    try testing.expect(!hub.saw_auth);

    // The selected LFS file, with the listing's hash, and every small file.
    const s = r.stdout;
    try testing.expect(std.mem.indexOf(u8, s, "\nhoard '" ++ one_file ++ "' '" ++ sha ++ "' <<'EOF'\n") != null);
    try testing.expect(std.mem.indexOf(u8, s, " --parallel-max 1 ") != null);
    try testing.expect(std.mem.indexOf(u8, s, "\n# add ") != null);
    try testing.expect(std.mem.indexOf(u8, s, "\nhub=http://127.0.0.1:") != null);
    try testing.expect(std.mem.indexOf(u8, s, "\n8111d5afb0715dbf5a31396d31432cb56370ba23f6650a035ea0fc8a20b4e500  " ++ one_file ++ "/model.safetensors\n") != null);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, s, "<<'EOF'\n"));
    try testing.expect(std.mem.indexOf(u8, s, "pytorch_model.bin") == null);
    var buf: [64]u8 = undefined;
    const config_line = try std.fmt.allocPrint(arena, "\n{s}  " ++ one_file ++ "/config.json\n", .{shaOfAs(807, &buf)});
    try testing.expect(std.mem.indexOf(u8, s, config_line) != null);
    try testing.expectEqual(@as(usize, 8), std.mem.count(u8, s, "  " ++ one_file ++ "/"));
}

test "add: reports failures, and still writes what it found" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmp.dir.realPathFileAlloc(io, ".", arena);
    var hub: Hub = .{ .server = undefined };
    const port = try hub.start();
    defer hub.stop();
    var cdn: Hub = .{ .server = undefined };
    hub.cdn_port = try cdn.start();
    defer cdn.stop();
    const endpoint = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{port});

    // No token: a missing repository and a gated one fail; the open one is written.
    const r = try run(arena, home, &.{ exe, "add", "--endpoint", endpoint, "--progress", "quiet", "o/missing", "o/gated", "o/many", "o/unsafe", repo ++ ":nothing" });
    try testing.expectEqual(@as(?u8, 1), exitCode(r.term));
    try testing.expect(std.mem.indexOf(u8, r.stderr, "o/missing: not found") != null);
    try testing.expect(std.mem.indexOf(u8, r.stderr, "o/gated: gated:") != null);
    try testing.expect(std.mem.indexOf(u8, r.stderr, "o/many: it has over 1,000 files outside Git LFS") != null);
    // A file whose name is unsafe is left out, a failed line in the script;
    // the rest of its repository is kept.
    try testing.expect(std.mem.indexOf(u8, r.stdout, "# failed: o/unsafe: left out 1 files whose names are unsafe in a shell\n") != null);
    try testing.expect(std.mem.indexOf(u8, r.stdout, "  o/unsafe/w.bin\n") != null);
    try testing.expect(std.mem.indexOf(u8, r.stdout, "a b.bin") == null);
    try testing.expect(std.mem.indexOf(u8, r.stdout, "# failed: o/missing: not found") != null);
    try testing.expect(std.mem.indexOf(u8, r.stdout, "\nhoard '" ++ nothing ++ "' '" ++ sha ++ "' <<'EOF'\n") != null);
    try testing.expect(std.mem.indexOf(u8, r.stdout, " -sS -w '%{response_code} %{filename_effective}\\n' ") != null);

    // With a token: the gated repository's lines read it, and so does the listing.
    try tmp.dir.createDirPath(io, ".cache/huggingface");
    try writeToken(tmp.dir, 0o600);
    const g = try run(arena, home, &.{ exe, "add", "--endpoint", endpoint, "o/gated" });
    if (exitCode(g.term) != 0) std.debug.print("stderr:\n{s}\n", .{g.stderr});
    try testing.expectEqual(@as(?u8, 0), exitCode(g.term));
    // The token went to the Hub, and the redirect to another origin was
    // followed without it.
    try testing.expect(hub.saw_auth);
    try testing.expectEqual(@as(usize, 1), cdn.requests);
    try testing.expect(!cdn.saw_auth);
    try testing.expect(std.mem.indexOf(u8, g.stdout, "\nhoard 'o/gated' '" ++ gated_sha ++ "' <<'EOF'\n") != null);
    try testing.expect(std.mem.indexOf(u8, g.stdout, "  o/gated/a.txt\n") != null and std.mem.indexOf(u8, g.stdout, "  o/gated/b.txt\nEOF\n") != null);
    try testing.expect(std.mem.indexOf(u8, g.stdout, " --variable \"tok@${HF_HOME:-$HOME/.cache/huggingface}/token\" --expand-header 'Authorization: Bearer {{tok:trim}}' ") != null);

    // A token file others can read is refused; Windows has no modes.
    if (builtin.os.tag == .windows) return;
    try writeToken(tmp.dir, 0o644);
    const loose = try run(arena, home, &.{ exe, "add", "--endpoint", endpoint, "o/gated" });
    try testing.expectEqual(@as(?u8, 1), exitCode(loose.term));
    try testing.expect(std.mem.indexOf(u8, loose.stderr, "readable by other users") != null);
    try testing.expectEqual(@as(usize, 0), loose.stdout.len);

    // A token file that's a link or a FIFO is refused, without blocking on
    // the FIFO.
    try writeToken(tmp.dir, 0o600);
    try tmp.dir.symLink(io, ".cache/huggingface/token", "link", .{});
    _ = try std.process.run(arena, io, .{ .argv = &.{ "mkfifo", try std.fs.path.join(arena, &.{ home, "fifo" }) } });
    for ([_][]const u8{ "link", "fifo" }) |name| {
        const odd = try run(arena, home, &.{ exe, "add", "--endpoint", endpoint, "--token-file", try std.fs.path.join(arena, &.{ home, name }), "o/gated" });
        try testing.expectEqual(@as(?u8, 1), exitCode(odd.term));
        try testing.expect(std.mem.indexOf(u8, odd.stderr, "not a regular file") != null);
    }
}

test "usage errors exit 2 with the synopsis" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const r = try run(arena, "/nonexistent", &.{ exe, "add", "--progress", "dots", "a/b" });
    try testing.expectEqual(@as(?u8, 2), exitCode(r.term));
    try testing.expect(std.mem.startsWith(u8, r.stderr, "model-hoarder: --progress takes meter or quiet: dots\nusage: model-hoarder add"));
    const date = try run(arena, "/nonexistent", &.{ exe, "pick", "--since", "2026-13", "--memory", "12GB", "--popular", "1" });
    try testing.expectEqual(@as(?u8, 2), exitCode(date.term));
    try testing.expect(std.mem.startsWith(u8, date.stderr, "model-hoarder: --since and --before take YYYY-MM-DD or YYYY-MM: 2026-13\n"));
    const bad = try run(arena, "/nonexistent", &.{ exe, "add", "a/b\x1b[2J" });
    try testing.expectEqual(@as(?u8, 1), exitCode(bad.term));
    try testing.expect(std.mem.indexOf(u8, bad.stderr, "a/b\\x1b[2J") != null);
    const v = try run(arena, "/nonexistent", &.{ exe, "--version" });
    try testing.expectEqual(@as(?u8, 0), exitCode(v.term));
    try testing.expect(std.mem.startsWith(u8, v.stdout, "model-hoarder "));
}

test "docs/cli.md's synopsis is --help's" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const help = try run(arena, "/nonexistent", &.{ exe, "--help" });
    try testing.expectEqual(@as(?u8, 0), exitCode(help.term));
    const synopsis = help.stdout[0 .. std.mem.indexOf(u8, help.stdout, "\n\n") orelse return error.TestNoSynopsis];
    const text = try Io.Dir.cwd().readFileAlloc(io, cli_doc, arena, .limited(1 << 20));
    if (std.mem.indexOf(u8, text, try std.fmt.allocPrint(arena, "```\n{s}\n```", .{synopsis})) == null) {
        std.debug.print("docs/cli.md lacks --help's synopsis:\n{s}\n", .{synopsis});
        return error.TestSynopsisMismatch;
    }
}

const models_dev = @import("cli_options").models_dev;

test "candidates: every open-weight model in the models.dev submodule" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Count the files that say they're open-weight, independently of the parser.
    const models_path = try std.fs.path.join(arena, &.{ models_dev, "models" });
    var models_dir = Io.Dir.cwd().openDir(io, models_path, .{ .iterate = true }) catch |err| switch (err) {
        // The submodule isn't checked out; `git submodule update --init`.
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer models_dir.close(io);
    var walker = try models_dir.walk(arena);
    var open: usize = 0;
    while (try walker.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.basename, ".toml")) continue;
        const text = try e.dir.readFileAlloc(io, e.basename, arena, .limited(1 << 20));
        if (std.mem.indexOf(u8, text, "\nopen_weights = true\n") != null) open += 1;
    }
    try testing.expect(open > 100);

    const r = try run(arena, "/nonexistent", &.{ exe, "candidates", "--models-dev", models_dev });
    if (r.stderr.len > 0) std.debug.print("stderr:\n{s}\n", .{r.stderr});
    try testing.expectEqual(@as(?u8, 0), exitCode(r.term));
    try testing.expectEqual(@as(usize, 0), r.stderr.len);
    try testing.expectEqual(open + 1, std.mem.count(u8, r.stdout, "\n"));
    try testing.expect(std.mem.startsWith(u8, r.stdout, "lab\tmodel\tname\ttype\tmodalities\treleased\tlicense\tbenchmarks\trepos\n"));
    // Every model in the submodule gives its modalities.
    var lines = std.mem.splitScalar(u8, r.stdout, '\n');
    _ = lines.next();
    while (lines.next()) |line| if (line.len > 0) {
        var cells = std.mem.splitScalar(u8, line, '\t');
        for (0..4) |_| _ = cells.next();
        try testing.expect(std.mem.indexOf(u8, cells.next().?, "\u{2192}") != null);
    };

    const b = try run(arena, "/nonexistent", &.{ exe, "benchmarks", "--models-dev", models_dev, "--since", "2026-08" });
    try testing.expectEqual(@as(?u8, 0), exitCode(b.term));
    var rows = std.mem.splitScalar(u8, b.stdout, '\n');
    while (rows.next()) |row| if (row.len > 0) try testing.expectEqual(@as(usize, 10), std.mem.count(u8, row, "\t"));
}

test "candidates: reports files it can't read, and lists the rest" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "md/models/lab");
    try tmp.dir.writeFile(io, .{ .sub_path = "md/models/lab/good.toml", .data = "name = \"Good\"\nopen_weights = true\nrelease_date = \"2026-09-01\"\n[[weights]]\nurl = \"https://huggingface.co/o/good\"\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "md/models/lab/old.toml", .data = "name = \"Old\"\nopen_weights = true\nrelease_date = \"2025-01\"\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "md/models/lab/closed.toml", .data = "name = \"Closed\"\nopen_weights = false\nrelease_date = \"2026-09-01\"\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "md/models/lab/broken.toml", .data = "name = \"Broken\"\nopen_weights = true\nrelease_date = 2026-09-01\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "md/models/lab/bad name.toml", .data = "" });
    const md = try std.fs.path.join(arena, &.{ try tmp.dir.realPathFileAlloc(io, ".", arena), "md" });

    const r = try run(arena, "/nonexistent", &.{ exe, "candidates", "--models-dev", md, "--since", "2026-01" });
    try testing.expectEqual(@as(?u8, 1), exitCode(r.term));
    try testing.expectEqualStrings("lab\tmodel\tname\ttype\tmodalities\treleased\tlicense\tbenchmarks\trepos\nlab\tgood\tGood\tchat\t\t2026-09-01\t\t0\to/good\n", r.stdout);
    try testing.expect(std.mem.indexOf(u8, r.stderr, "skipped models/lab/broken.toml, line 3: TOML this parser doesn't support") != null);
    try testing.expect(std.mem.indexOf(u8, r.stderr, "skipped models/lab/bad name.toml: not a model name") != null);

    const missing = try run(arena, "/nonexistent", &.{ exe, "candidates", "--models-dev", "/nonexistent" });
    try testing.expectEqual(@as(?u8, 1), exitCode(missing.term));
    try testing.expect(std.mem.indexOf(u8, missing.stderr, "no models folder there") != null);
    const usage_err = try run(arena, "/nonexistent", &.{ exe, "candidates", "--since", "July" });
    try testing.expectEqual(@as(?u8, 2), exitCode(usage_err.term));
}

test "variants: asks the owner and each uploader, sizes MLX 4-bit, and keeps only the uploader's" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var hub: Hub = .{ .server = undefined };
    const port = try hub.start();
    defer hub.stop();
    const endpoint = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{port});

    const r = try run(arena, "/nonexistent", &.{ exe, "variants", "--endpoint", endpoint, "--uploaders", "mlx-community,O", "o/base" });
    if (exitCode(r.term) != 0) std.debug.print("stderr:\n{s}\n", .{r.stderr});
    try testing.expectEqual(@as(?u8, 0), exitCode(r.term));
    // The saved listing's files total 12,512,611 bytes: 0.0 GB.
    try testing.expectEqualStrings(
        "base\tvariant\tuploader\tformat\tquant\tsize_gb\texperts_pct\tresident_gb\ttoken_gb\tfits\tdownloads\tlikes\n" ++
            "o/base\tmlx-community/base-4bit\tmlx-community\tmlx\t4bit\t0.0\t75\t0.0\t0.0\tram\t10\t2\n" ++
            "o/base\to/base-FP8\to\tweights\tfp8\t\t75\t\t\t\t5\t1\n",
        r.stdout,
    );
    try testing.expect(std.mem.indexOf(u8, r.stderr, "o/base: 2 variants, 1 MLX 4-bit; 2 of 8 experts per token, 75% of weights") != null);

    // 12.5 MB doesn't fit in 5 MB, but its 3.1 MB resident part does; in 1 MB, neither.
    const resident = try run(arena, "/nonexistent", &.{ exe, "variants", "--endpoint", endpoint, "--uploaders", "mlx-community", "--ram", "0.005GB", "o/base" });
    try testing.expect(std.mem.indexOf(u8, resident.stdout, "\t75\t0.0\t0.0\tresident\t") != null);
    const no = try run(arena, "/nonexistent", &.{ exe, "variants", "--endpoint", endpoint, "--uploaders", "mlx-community", "--ram", "0.001GB", "o/base" });
    try testing.expect(std.mem.indexOf(u8, no.stdout, "\t75\t0.0\t0.0\tno\t") != null);
    const bad_ram = try run(arena, "/nonexistent", &.{ exe, "variants", "--ram", "-1", "o/base" });
    try testing.expectEqual(@as(?u8, 2), exitCode(bad_ram.term));

    const bad = try run(arena, "/nonexistent", &.{ exe, "variants", "--uploaders", "a b", "o/base" });
    try testing.expectEqual(@as(?u8, 2), exitCode(bad.term));
    const rev = try run(arena, "/nonexistent", &.{ exe, "variants", "o/base@v1" });
    try testing.expectEqual(@as(?u8, 1), exitCode(rev.term));
    try testing.expect(std.mem.indexOf(u8, rev.stderr, "variants takes OWNER/NAME") != null);
}

test "pick and batch: take what fits, and write a script" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "md/models/lab");
    try tmp.dir.writeFile(io, .{ .sub_path = "md/models/lab/base.toml", .data = "name = \"Base\"\nopen_weights = true\nrelease_date = \"2026-09-01\"\n[[weights]]\nurl = \"https://huggingface.co/o/base\"\n" });
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const md = try std.fs.path.join(arena, &.{ root, "md" });
    var hub: Hub = .{ .server = undefined };
    const port = try hub.start();
    defer hub.stop();
    const endpoint = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{port});
    const pick: []const []const u8 = &.{ exe, "pick", "--endpoint", endpoint, "--models-dev", md, "--memory", "12.5GB", "--popular", "10" };

    // The Hub's first answer is a 429; the pick waits a second and goes on.
    // The MLX 4-bit variant (12.5 MB) fits; it's the most popular.
    hub.throttle_once = true;
    const r = try run(arena, "/nonexistent", pick);
    try testing.expect(!hub.throttle_once);
    if (exitCode(r.term) != 0) std.debug.print("stderr:\n{s}\n", .{r.stderr});
    try testing.expectEqual(@as(?u8, 0), exitCode(r.term));
    try testing.expect(std.mem.indexOf(u8, r.stderr, "up to 12.5 GB, popular 10: 1 candidates, 0 scored among their size, 1 looked up so far; 1 taken, 0 of them already, 0.0 GB new") != null);
    try testing.expect(std.mem.indexOf(u8, r.stdout, "\n# pick --endpoint ") != null);
    try testing.expect(std.mem.indexOf(u8, r.stdout, "\n# up to 12.5 GB, popular #1: lab/base, needs 0.0 GB\nwant 'mlx-community/base-4bit' '" ++ sha ++ "' ") != null);
    try testing.expect(std.mem.indexOf(u8, r.stdout, "' 'MLX 4-bit |  | 0.0 (0.0) | 42 |  |  |  |  | '\n") != null);

    // Outside the band, or held only partly resident, it isn't taken.
    for ([_][]const []const u8{ &.{ "--memory", "1GB..12.5GB" }, &.{ "--resident", "12.5GB" } }) |band| {
        const argv = try std.mem.concat(arena, []const u8, &.{ &.{ exe, "pick", "--endpoint", endpoint, "--models-dev", md, "--popular", "10" }, band });
        const not = try run(arena, "/nonexistent", argv);
        try testing.expectEqual(@as(?u8, 0), exitCode(not.term));
        try testing.expect(std.mem.indexOf(u8, not.stderr, "0 taken") != null);
    }

    // Excluded, outside the window, or without the media asked for (it has
    // no modalities), it's only a score peer.
    for ([_][]const []const u8{ &.{ "--exclude", "lab/base" }, &.{ "--before", "2026-09" }, &.{ "--takes", "T" } }) |extra| {
        const not = try run(arena, "/nonexistent", try std.mem.concat(arena, []const u8, &.{ pick, extra }));
        try testing.expectEqual(@as(?u8, 0), exitCode(not.term));
        try testing.expect(std.mem.indexOf(u8, not.stderr, "0 candidates, 0 scored") != null);
        try testing.expect(std.mem.indexOf(u8, not.stdout, "base-4bit") == null);
    }

    // A batch's later lines count its earlier lines' picks; a script line adds
    // a repository by hand, its variant read from its name.
    const batch = try std.fmt.allocPrint(arena, "# Two rules and a hand-picked repository.\npick --models-dev {s} --memory 12.5GB --popular 10\n\npick --models-dev {s} --memory 12.5GB --popular 1 --top-labs 5\nadd " ++ repo ++ ":nothing\n", .{ md, md });
    try tmp.dir.writeFile(io, .{ .sub_path = "b.txt", .data = batch });
    const b_path = try std.fs.path.join(arena, &.{ root, "b.txt" });
    const b = try run(arena, "/nonexistent", &.{ exe, "batch", b_path, "--endpoint", endpoint });
    if (exitCode(b.term) != 0) std.debug.print("stderr:\n{s}\n", .{b.stderr});
    try testing.expectEqual(@as(?u8, 0), exitCode(b.term));
    try testing.expect(std.mem.indexOf(u8, b.stderr, "up to 12.5 GB, popular 1: 1 candidates, 0 scored among their size, 1 looked up so far; 1 taken, 1 of them already") != null);
    try testing.expect(std.mem.indexOf(u8, b.stdout, ": 2 repositories, ") != null);
    try testing.expect(std.mem.indexOf(u8, b.stdout, "\n# batch ") != null);
    try testing.expect(std.mem.indexOf(u8, b.stdout, "\n#   add " ++ repo ++ ":nothing\n") != null);
    // Overlapping bands take one model once, and the budget counts it once:
    // 12.5 MB under a 0.02 GB budget, though both lines pick it.
    try tmp.dir.writeFile(io, .{ .sub_path = "b.txt", .data = try std.fmt.allocPrint(arena, "pick --models-dev {s} --memory 12.5GB --popular 10\npick --models-dev {s} --memory 0.001GB..20GB --popular 10\n", .{ md, md }) });
    const held = try run(arena, "/nonexistent", &.{ exe, "batch", b_path, "--endpoint", endpoint, "--budget", "0.02GB" });
    if (exitCode(held.term) != 0) std.debug.print("stderr:\n{s}\n", .{held.stderr});
    try testing.expectEqual(@as(?u8, 0), exitCode(held.term));
    try testing.expect(std.mem.indexOf(u8, held.stderr, "1 taken, 1 of them already") != null);
    try testing.expect(std.mem.indexOf(u8, held.stdout, ": 1 repositories, ") != null);
    // A batch file over 64 KiB is refused.
    var big: std.ArrayList(u8) = .empty;
    while (big.items.len <= 64 << 10) try big.appendSlice(arena, "# a comment line, padding the file past its limit\n");
    try tmp.dir.writeFile(io, .{ .sub_path = "b.txt", .data = big.items });
    const too_big = try run(arena, "/nonexistent", &.{ exe, "batch", b_path });
    try testing.expectEqual(@as(?u8, 1), exitCode(too_big.term));
    try testing.expect(std.mem.indexOf(u8, too_big.stderr, "larger than 64 KiB") != null);
    // A line setting what belongs to the batch command is refused.
    try tmp.dir.writeFile(io, .{ .sub_path = "b.txt", .data = "pick --memory 12.5GB --popular 1 --budget 1TB\n" });
    const bad = try run(arena, "/nonexistent", &.{ exe, "batch", b_path });
    try testing.expectEqual(@as(?u8, 1), exitCode(bad.term));
    try testing.expect(std.mem.indexOf(u8, bad.stderr, "b.txt, line 1: --progress, --parallel,") != null);

    const over = try run(arena, "/nonexistent", try std.mem.concat(arena, []const u8, &.{ pick, &.{ "--budget", "0.001GB" } }));
    try testing.expectEqual(@as(?u8, 1), exitCode(over.term));
    try testing.expectEqual(@as(usize, 0), over.stdout.len);
    try testing.expect(std.mem.indexOf(u8, over.stderr, "over the 0.0 GB budget; nothing written") != null);

    // A failed request in a lookup fails the pick, rather than changing it.
    hub.config_status = .internal_server_error;
    const failed = try run(arena, "/nonexistent", try std.mem.concat(arena, []const u8, &.{ pick, &.{ "--max-age", "0" } }));
    hub.config_status = null;
    try testing.expectEqual(@as(?u8, 1), exitCode(failed.term));
    try testing.expectEqual(@as(usize, 0), failed.stdout.len);
    try testing.expect(std.mem.indexOf(u8, failed.stderr, "1 lookups failed, so the picks would be missing models; nothing written") != null);
    // A base gated to the token is of unknown shape, as before; the pick goes on.
    hub.config_status = .forbidden;
    const gated = try run(arena, "/nonexistent", pick);
    hub.config_status = null;
    try testing.expectEqual(@as(?u8, 0), exitCode(gated.term));
    try testing.expect(std.mem.indexOf(u8, gated.stderr, "1 taken") != null);

    // A batch line of more than 256 words is refused, not cut short.
    var long: std.ArrayList(u8) = .empty;
    try long.appendSlice(arena, "pick --memory 12.5GB --popular 1");
    for (0..126) |_| try long.appendSlice(arena, " --exclude a/b");
    try long.appendSlice(arena, " --exclude lab/base\n");
    try tmp.dir.writeFile(io, .{ .sub_path = "b.txt", .data = long.items });
    const too_long = try run(arena, "/nonexistent", &.{ exe, "batch", b_path });
    try testing.expectEqual(@as(?u8, 1), exitCode(too_long.term));
    try testing.expect(std.mem.indexOf(u8, too_long.stderr, "b.txt, line 1: more than 256 words on a line") != null);

    // An unreadable models.dev file fails the pick, as its model would be missing.
    try tmp.dir.writeFile(io, .{ .sub_path = "md/models/lab/broken.toml", .data = "name = \n" });
    const unread = try run(arena, "/nonexistent", pick);
    try testing.expectEqual(@as(?u8, 1), exitCode(unread.term));
    try testing.expect(std.mem.indexOf(u8, unread.stderr, "couldn't read 1 of models.dev's files, so their models would be missing; nothing written") != null);
}

test "candidates: applies corrections from the current folder, and refuses a bad one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "md/models/lab");
    try tmp.dir.createDirPath(io, "corrections/models/lab");
    const model_file = "name = \"M\"\nopen_weights = true\nrelease_date = \"2026-09-01\"\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "md/models/lab/ocr.toml", .data = model_file });
    try tmp.dir.writeFile(io, .{ .sub_path = "md/models/lab/bad.toml", .data = model_file });
    try tmp.dir.writeFile(io, .{ .sub_path = "corrections/models/lab/ocr.toml", .data = "# An OCR model.\ntype = \"extraction\"\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "corrections/models/lab/bad.toml", .data = "[[weights]]\nurl = \"https://huggingface.co/x/y\"\n" });
    const base = try tmp.dir.realPathFileAlloc(io, ".", arena);
    var environ: std.process.Environ.Map = .init(arena);
    try environ.put("HOME", "/nonexistent");
    const exe_path = try Io.Dir.cwd().realPathFileAlloc(io, exe, arena);
    const r = try std.process.run(arena, io, .{ .argv = &.{ exe_path, "candidates", "--models-dev", "md" }, .environ_map = &environ, .cwd = .{ .path = base } });
    try testing.expectEqual(@as(?u8, 1), exitCode(r.term));
    try testing.expectEqualStrings("lab\tmodel\tname\ttype\tmodalities\treleased\tlicense\tbenchmarks\trepos\nlab\tocr\tM\textraction\t\t2026-09-01\t\t0\t-\n", r.stdout);
    try testing.expect(std.mem.indexOf(u8, r.stderr, "skipped models/lab/bad.toml: its correction is invalid: it may set only name, type, open_weights, release_date, and license") != null);
}

test "cache: a second run asks the Hub nothing, unless --max-age 0" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmp.dir.realPathFileAlloc(io, ".", arena);
    var hub: Hub = .{ .server = undefined };
    const port = try hub.start();
    defer hub.stop();
    const endpoint = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{port});
    const argv: []const []const u8 = &.{ exe, "variants", "--endpoint", endpoint, "--uploaders", "mlx-community", "o/base" };

    const first = try run(arena, home, argv);
    try testing.expectEqual(@as(?u8, 0), exitCode(first.term));
    const asked = hub.requests;
    try testing.expect(asked > 0);
    const second = try run(arena, home, argv);
    try testing.expectEqualStrings(first.stdout, second.stdout);
    try testing.expectEqual(asked, hub.requests);

    // Entries are private, in a private folder.
    if (builtin.os.tag != .windows) {
        var dir = try tmp.dir.openDir(io, ".cache/model-hoarder", .{});
        defer dir.close(io);
        try testing.expectEqual(@as(std.posix.mode_t, 0o700), (try dir.stat(io)).permissions.toMode() & 0o777);
    }

    const fresh = try run(arena, home, &.{ exe, "variants", "--endpoint", endpoint, "--uploaders", "mlx-community", "--max-age", "0", "o/base" });
    try testing.expectEqualStrings(first.stdout, fresh.stdout);
    try testing.expect(hub.requests > asked);
}

/// Runs `sh SCRIPT` in `dir`.
fn runScript(arena: std.mem.Allocator, dir: []const u8, script: []const u8) !Run {
    const r = try std.process.run(arena, io, .{ .argv = &.{ "sh", script }, .cwd = .{ .path = dir } });
    return .{ .term = r.term, .stdout = r.stdout, .stderr = r.stderr };
}

fn expectScript(r: Run, code: u8) !void {
    if (exitCode(r.term) != code) {
        std.debug.print("exit {any}\nstdout:\n{s}\nstderr:\n{s}\n", .{ r.term, r.stdout, r.stderr });
        return error.TestScriptFailed;
    }
}

fn exists(dir: Io.Dir, path: []const u8) bool {
    dir.access(io, path, .{}) catch return false;
    return true;
}

test "script: stages, checks, and moves into place, run with the system's sh and curl" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmp.dir.realPathFileAlloc(io, ".", arena);
    var hub: Hub = .{ .server = undefined };
    const port = try hub.start();
    defer hub.stop();
    const endpoint = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{port});

    // The 7 small files only: the stand-in serves `a`s, which the LFS file's hash wouldn't match.
    const r = try run(arena, home, &.{ exe, "add", "--progress", "quiet", "--endpoint", endpoint, repo ++ ":nothing" });
    try testing.expectEqual(@as(?u8, 0), exitCode(r.term));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, r.stdout, "curl -qfLZ --parallel-max 4 "));
    try tmp.dir.writeFile(io, .{ .sub_path = "archive.sh", .data = r.stdout });
    try tmp.dir.createDirPath(io, "archive");
    // The user's prose, which the table follows.
    const prose = "# Mine\n\nNotes.\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "archive/README.md", .data = prose });
    const archive = try std.fs.path.join(arena, &.{ home, "archive" });
    const script = try std.fs.path.join(arena, &.{ home, "archive.sh" });
    const manifest = "archive/" ++ nothing ++ ".sha256";
    const head = prose ++ "\n| Model | Variant | I/O | Size (GB) | Downloads | Rank | GPQA | SWE-V | TB 2.1 | HLE | Status |\n|---|---|---|--:|--:|--:|--:|--:|--:|--:|---|\n| [" ++ nothing ++ "](http://127.0.0.1:";

    // A first run: a line per file from curl, no OK lines from the check;
    // the repository and its manifest move into place; the index gets its
    // header and the row, after the prose.
    const first = try runScript(arena, archive, script);
    try expectScript(first, 0);
    try testing.expectEqual(@as(usize, 7), std.mem.count(u8, first.stdout, "200 " ++ nothing ++ "/"));
    try testing.expect(std.mem.indexOf(u8, first.stdout, ": OK") == null);
    try testing.expectEqual(@as(usize, 17454), (try tmp.dir.readFileAlloc(io, "archive/" ++ nothing ++ "/tokenizer.json", arena, .limited(1 << 20))).len);
    const script_manifest = r.stdout[std.mem.indexOf(u8, r.stdout, "<<'EOF'\n").? + 8 .. std.mem.indexOf(u8, r.stdout, "\nEOF\n").? + 1];
    try testing.expectEqualStrings(script_manifest, try tmp.dir.readFileAlloc(io, manifest, arena, .limited(1 << 20)));
    try testing.expect(!exists(tmp.dir, "archive/.hoard/" ++ nothing));
    var readme = try tmp.dir.readFileAlloc(io, "archive/README.md", arena, .limited(1 << 20));
    try testing.expect(std.mem.startsWith(u8, readme, head));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, readme, "| [" ++ nothing ++ "]("));
    try testing.expect(std.mem.endsWith(u8, readme, " | verified |\n"));

    // A rerun reads nothing of what's in place, so a file damaged in place
    // is left for the manifests' check, as on a copy; the index is as it was.
    try tmp.dir.writeFile(io, .{ .sub_path = "archive/" ++ nothing ++ "/vocab.json", .data = "x" });
    const again = try runScript(arena, archive, script);
    try expectScript(again, 0);
    try testing.expectEqualStrings("", again.stdout);
    try testing.expectEqualStrings(readme, try tmp.dir.readFileAlloc(io, "archive/README.md", arena, .limited(1 << 20)));
    const audit = try std.process.run(arena, io, .{ .argv = &.{ "sh", "-c", "sha256sum -c */*.sha256" }, .cwd = .{ .path = archive } });
    try testing.expect(std.mem.indexOf(u8, audit.stdout, "tokenizer.json: OK") != null);
    try testing.expect(std.mem.indexOf(u8, audit.stdout, "vocab.json: FAILED") != null);

    // A manifest in place that differs, as for another commit, fetches the
    // repository afresh and replaces it.
    try tmp.dir.writeFile(io, .{ .sub_path = manifest, .data = "old\n" });
    const revised = try runScript(arena, archive, script);
    try expectScript(revised, 0);
    try testing.expectEqual(@as(usize, 7), std.mem.count(u8, revised.stdout, "200 " ++ nothing ++ "/"));
    try testing.expectEqual(@as(usize, 10419), (try tmp.dir.readFileAlloc(io, "archive/" ++ nothing ++ "/vocab.json", arena, .limited(1 << 20))).len);
    try testing.expectEqualStrings(script_manifest, try tmp.dir.readFileAlloc(io, manifest, arena, .limited(1 << 20)));

    // A staged copy whose manifest differs, as from another script, is
    // removed and fetched afresh.
    try tmp.dir.deleteTree(io, "archive/" ++ nothing);
    try tmp.dir.deleteFile(io, manifest);
    try tmp.dir.createDirPath(io, "archive/.hoard/" ++ nothing);
    try tmp.dir.writeFile(io, .{ .sub_path = "archive/.hoard/" ++ nothing ++ ".sha256", .data = "other\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "archive/.hoard/" ++ nothing ++ "/stray", .data = "x" });
    const restaged = try runScript(arena, archive, script);
    try expectScript(restaged, 0);
    try testing.expectEqual(@as(usize, 7), std.mem.count(u8, restaged.stdout, "200 " ++ nothing ++ "/"));
    try testing.expect(!exists(tmp.dir, "archive/" ++ nothing ++ "/stray"));
    try testing.expect(!exists(tmp.dir, "archive/.hoard/" ++ nothing ++ ".sha256"));

    // An interrupted download, its staged manifest the script's, resumes
    // (206); a file staged whole but wrong fails its check, and the run
    // exits 1 with the repository left staged; deleted by hand, it's fetched
    // by the next run.
    try tmp.dir.deleteTree(io, "archive/" ++ nothing);
    try tmp.dir.deleteFile(io, manifest);
    try tmp.dir.createDirPath(io, "archive/.hoard/" ++ nothing);
    try tmp.dir.writeFile(io, .{ .sub_path = "archive/.hoard/" ++ nothing ++ ".sha256", .data = script_manifest });
    try tmp.dir.writeFile(io, .{ .sub_path = "archive/.hoard/" ++ nothing ++ "/tokenizer.json", .data = "aaaa" });
    var wrong: [807]u8 = @splat('b');
    try tmp.dir.writeFile(io, .{ .sub_path = "archive/.hoard/" ++ nothing ++ "/config.json", .data = &wrong });
    const bad = try runScript(arena, archive, script);
    try expectScript(bad, 1);
    try testing.expect(std.mem.indexOf(u8, bad.stdout, "206 " ++ nothing ++ "/tokenizer.json") != null);
    try testing.expect(std.mem.indexOf(u8, bad.stdout, "416 " ++ nothing ++ "/config.json") != null);
    try testing.expect(std.mem.indexOf(u8, bad.stdout, nothing ++ "/config.json: FAILED") != null);
    try testing.expect(!exists(tmp.dir, "archive/" ++ nothing));
    try tmp.dir.deleteFile(io, "archive/.hoard/" ++ nothing ++ "/config.json");
    const fixed = try runScript(arena, archive, script);
    try expectScript(fixed, 0);
    try testing.expect(std.mem.indexOf(u8, fixed.stdout, "200 " ++ nothing ++ "/config.json") != null);
    try testing.expectEqual(@as(usize, 17454), (try tmp.dir.readFileAlloc(io, "archive/" ++ nothing ++ "/tokenizer.json", arena, .limited(1 << 20))).len);
    try testing.expectEqualStrings(readme, try tmp.dir.readFileAlloc(io, "archive/README.md", arena, .limited(1 << 20)));

    // A repository gone from the Hub fails, and the run goes on to the next,
    // then exits 1.
    try tmp.dir.deleteTree(io, "archive/" ++ nothing);
    try tmp.dir.deleteFile(io, manifest);
    const at = std.mem.indexOf(u8, r.stdout, "\nhoard '").?;
    const gone = "\nhoard 'o/gone' '" ++ sha ++ "' <<'EOF'\n" ++ &@as([64]u8, @splat('0')) ++ "  o/gone/x\nEOF\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "gone.sh", .data = try std.mem.concat(arena, u8, &.{ r.stdout[0..at], gone, r.stdout[at..] }) });
    const partly = try runScript(arena, archive, try std.fs.path.join(arena, &.{ home, "gone.sh" }));
    try expectScript(partly, 1);
    try testing.expect(exists(tmp.dir, "archive/" ++ nothing ++ "/tokenizer.json"));
    try testing.expect(!exists(tmp.dir, "archive/o/gone"));
    readme = try tmp.dir.readFileAlloc(io, "archive/README.md", arena, .limited(1 << 20));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, readme, "| Model |"));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, readme, "| [" ++ nothing ++ "]("));
}
