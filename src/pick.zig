//! Selection, a rule at a time: scores from models.dev's benchmark entries,
//! and `select`, which applies one `pick` line's rule: the models in a band
//! of memory, ranked by popularity or score, so many of them, under a
//! constraint on labs. Finding where a model's variant falls costs requests,
//! so it comes from a function the caller passes, asked only for models the
//! rule reaches.

const std = @import("std");
const testing = std.testing;
const catalog = @import("catalog");
const spec = @import("spec");

/// The most a mixture-of-experts model may read of its experts per token
/// when they stay in storage, in bytes.
pub const max_token_bytes = 1_000_000_000;

/// The variants a rule chooses among, `--variant`'s values.
pub const Kind = enum {
    /// An MLX 4-bit repository.
    mlx_4bit,
    /// An MLX 8-bit repository.
    mlx_8bit,
    /// A GGUF repository's Q4_K_M files, for llama.cpp, which can also read
    /// experts from storage.
    gguf_q4_k_m,
    /// A GGUF repository's Q8_0 files.
    gguf_q8_0,
    /// The base repository's own weights, as published.
    original,

    /// As `--variant` and batch files write it: `mlx-4bit`, `gguf-q4_k_m`.
    pub fn name(k: Kind) []const u8 {
        return switch (k) {
            .mlx_4bit => "mlx-4bit",
            .mlx_8bit => "mlx-8bit",
            .gguf_q4_k_m => "gguf-q4_k_m",
            .gguf_q8_0 => "gguf-q8_0",
            .original => "original",
        };
    }

    pub fn parse(text: []const u8) ?Kind {
        for (std.enums.values(Kind)) |k| if (std.mem.eql(u8, text, k.name())) return k;
        return null;
    }

    /// Whether llama.cpp can serve it with its experts in storage, for
    /// `--resident`.
    pub fn isGguf(k: Kind) bool {
        return k == .gguf_q4_k_m or k == .gguf_q8_0;
    }

    /// Bytes per parameter of a whole model in this variant: typical, for
    /// placing score peers by parameter count, and the least and most, for
    /// skipping models that can't fit a band; the least also tells a whole
    /// model from a partial upload, as an MTP draft head. 4-bit variants keep
    /// some tensors unquantized; originals range from MXFP4 to BF16.
    pub fn bytesPerParam(k: Kind) struct { typical: f64, least: f64, most: f64 } {
        return switch (k) {
            .mlx_4bit, .gguf_q4_k_m => .{ .typical = 0.55, .least = 0.35, .most = 0.7 },
            .mlx_8bit, .gguf_q8_0 => .{ .typical = 1.05, .least = 0.7, .most = 1.3 },
            .original => .{ .typical = 2.0, .least = 0.35, .most = 2.2 },
        };
    }
};

/// A model's chosen variant.
pub const Choice = struct {
    /// The repository, and for a GGUF, the files of its quantization.
    spec: spec.Spec,
    kind: Kind = .mlx_4bit,
    /// Bytes on disk.
    size: u64,
    /// Bytes of memory it needs: its size, or for `resident`, the part not in its
    /// routed experts.
    memory: u64,
    /// For a mixture-of-experts model, the bytes used per token: the part
    /// not in routed experts, plus the experts each token uses.
    active: ?u64 = null,
    /// Every repository holding the same variant, `OWNER/NAME`, as from
    /// other uploaders, so one taken counts for all.
    equivalents: []const []const u8 = &.{},
};

pub const Candidate = struct {
    model: catalog.Model,
    /// Recent downloads of its Hugging Face repositories.
    popularity: u64,
    /// Whether the rule may pick it, as by release date; others are only
    /// score peers.
    eligible: bool = true,
    /// Its base's parameter total, when the Hub gives one.
    params: ?u64 = null,
};

/// Benchmark groups count only with at least this many models...
pub const min_group = 10;
/// ...and a model gets a score only from at least this many groups.
pub const min_groups = 2;

/// Each model's score: within each group of entries sharing a benchmark
/// (by name, ignoring case) and version, whatever its metric label, with `min_group` models
/// or more, a model's percentile among them (its best entry, higher being
/// better), averaged over its groups, if it's in `min_groups` or more.
pub fn scores(arena: std.mem.Allocator, models: []const catalog.Model) ![]?f64 {
    // Not the metric: its labels name one measure many ways (GPQA Diamond's 98
    // entries say `accuracy`, `score`, `pass@1`, and `%`, all percentages).
    const Key = struct { name: []const u8, version: []const u8 };
    const Entry = struct { model: usize, value: f64 };
    var bench_groups: std.ArrayList(struct { key: Key, entries: std.ArrayList(Entry) }) = .empty;
    for (models, 0..) |m, mi| for (m.benchmarks) |b| {
        const value = switch (b.score) {
            .number => |n| n,
            .text => continue,
        };
        const key: Key = .{ .name = try std.ascii.allocLowerString(arena, b.name), .version = b.version orelse "" };
        const g = for (bench_groups.items) |*g| {
            if (std.mem.eql(u8, g.key.name, key.name) and std.mem.eql(u8, g.key.version, key.version)) break g;
        } else new: {
            try bench_groups.append(arena, .{ .key = key, .entries = .empty });
            break :new &bench_groups.items[bench_groups.items.len - 1];
        };
        // A model's best entry in the group.
        const existing = for (g.entries.items) |*e| {
            if (e.model == mi) break e;
        } else null;
        if (existing) |e| {
            e.value = @max(e.value, value);
        } else try g.entries.append(arena, .{ .model = mi, .value = value });
    };
    const sums = try arena.alloc(f64, models.len);
    const counts = try arena.alloc(usize, models.len);
    @memset(sums, 0);
    @memset(counts, 0);
    for (bench_groups.items) |g| {
        const n = g.entries.items.len;
        if (n < min_group) continue;
        for (g.entries.items) |e| {
            var below: f64 = 0;
            for (g.entries.items) |o| {
                if (o.value < e.value) below += 1 else if (o.value == e.value and o.model != e.model) below += 0.5;
            }
            sums[e.model] += below / @as(f64, @floatFromInt(n - 1));
            counts[e.model] += 1;
        }
    }
    const out = try arena.alloc(?f64, models.len);
    for (out, sums, counts) |*o, s, c| o.* = if (c >= min_groups) s / @as(f64, @floatFromInt(c)) else null;
    return out;
}

/// A `pick` line's rule.
pub const Rule = struct {
    /// The band of memory a variant needs, in bytes: more than `lo`, at most
    /// `hi`.
    lo: u64 = 0,
    hi: u64,
    hold: Hold = .whole,
    /// The variant taken.
    variant: Kind = .mlx_4bit,
    by: By,
    count: usize,
    labs: Labs = .any,
};

/// What of a variant the band holds.
pub const Hold = enum {
    /// All of it: `--memory`.
    whole,
    /// Its resident part, the rest read from storage as needed, for models
    /// too big to hold whole in the band; today, mixture-of-experts models,
    /// whose experts are read as a token needs them: `--resident`.
    resident,
};

pub const By = enum { popular, best };

/// How the rule treats labs: any number from one; one each; or `count` from
/// each of the `top_labs` labs with the most downloads.
pub const Labs = union(enum) { any, one_per_lab, top_labs: usize };

pub const Pick = struct {
    /// Index into the candidates.
    candidate: usize,
    choice: Choice,
    /// 1-based, among the band's eligible models in the rule's ranking, or
    /// in its lab's, for `top_labs`.
    rank: usize,
    /// Its score among the band's peers.
    score: ?f64 = null,
};

/// The most models one ranking looks up, over all its labs, should the band
/// be nearly empty; answers already had count too.
pub const max_lookups = 200;
/// The most a rule may take, or labs it may name, so a typo can't ask for
/// thousands of lookups.
pub const max_count = 100;

/// A 4-bit variant's typical bytes per parameter, for an active size whose
/// model's parameter total is unknown.
pub const peer_bytes_per_param = Kind.mlx_4bit.bytesPerParam().typical;

/// Applies `rule`. `fit(ctx, i)` returns candidate `i`'s variant in the
/// rule's band, or null when it has none there; `peer_scores` are from
/// `peerScores` for the rule. Picks come in the order taken.
pub fn select(arena: std.mem.Allocator, cands: []const Candidate, rule: Rule, peer_scores: []const ?f64, ctx: anytype, comptime fit: fn (@TypeOf(ctx), usize) anyerror!?Choice) ![]Pick {
    const by_popularity = try arena.alloc(usize, cands.len);
    for (by_popularity, 0..) |*p, i| p.* = i;
    std.mem.sort(usize, by_popularity, cands, morePopular);
    const order = switch (rule.by) {
        .popular => by_popularity,
        .best => try byScore(arena, peer_scores),
    };
    var picks: std.ArrayList(Pick) = .empty;
    var lookups: usize = 0;
    switch (rule.labs) {
        .any, .one_per_lab => try walk(arena, cands, rule, order, peer_scores, &lookups, ctx, fit, &picks),
        .top_labs => |n| for (try topLabs(arena, cands, by_popularity, n)) |lab| {
            var of_lab: std.ArrayList(usize) = .empty;
            for (order) |i| if (std.mem.eql(u8, lab, cands[i].model.lab)) try of_lab.append(arena, i);
            try walk(arena, cands, rule, of_lab.items, peer_scores, &lookups, ctx, fit, &picks);
        },
    }
    return picks.items;
}

/// Walks `order`, taking up to `rule.count` models in the band, while
/// `lookups` is under `max_lookups`. Models too big or too small for the
/// band by their parameter count are skipped without a lookup.
fn walk(arena: std.mem.Allocator, cands: []const Candidate, rule: Rule, order: []const usize, peer_scores: []const ?f64, lookups: *usize, ctx: anytype, comptime fit: fn (@TypeOf(ctx), usize) anyerror!?Choice, picks: *std.ArrayList(Pick)) !void {
    var labs: std.ArrayList([]const u8) = .empty;
    var taken: usize = 0;
    var rank: usize = 0;
    for (order) |i| {
        if (taken == rule.count or lookups.* == max_lookups) break;
        const c = cands[i];
        if (!c.eligible) continue;
        if (c.params) |p| if (!couldFit(rule, p)) continue;
        lookups.* += 1;
        const choice = try fit(ctx, i) orelse continue;
        rank += 1;
        if (rule.labs == .one_per_lab) {
            const seen = for (labs.items) |l| {
                if (std.mem.eql(u8, l, c.model.lab)) break true;
            } else false;
            if (seen) continue;
            try labs.append(arena, c.model.lab);
        }
        try picks.append(arena, .{ .candidate = i, .choice = choice, .rank = rank, .score = peer_scores[i] });
        taken += 1;
    }
}

/// Whether a model of `params` parameters could have a variant for `rule`: a
/// whole one takes the least to the most bytes a parameter its kind does, so
/// it fits the band only if those bounds meet it, and a `resident` one needs
/// more than the band.
fn couldFit(rule: Rule, params: u64) bool {
    const p: f64 = @floatFromInt(params);
    const bpp = rule.variant.bytesPerParam();
    const least = p * bpp.least;
    const most = p * bpp.most;
    const lo: f64 = @floatFromInt(rule.lo);
    const hi: f64 = @floatFromInt(rule.hi);
    return switch (rule.hold) {
        .whole => least <= hi and most > lo,
        .resident => most > hi,
    };
}

/// Scores among `rule`'s peers: the candidates whose estimated size in the
/// rule's variant lies in its band, or for `resident`, above it, so a model is ranked against
/// models of its size. Indexed by candidate; null for others, and for peers
/// with too few benchmarks.
pub fn peerScores(arena: std.mem.Allocator, cands: []const Candidate, rule: Rule) ![]?f64 {
    var peers: std.ArrayList(usize) = .empty;
    var models: std.ArrayList(catalog.Model) = .empty;
    for (cands, 0..) |c, i| {
        const p = c.params orelse continue;
        const size: u64 = @intFromFloat(@as(f64, @floatFromInt(p)) * rule.variant.bytesPerParam().typical);
        const peer = switch (rule.hold) {
            .whole => size > rule.lo and size <= rule.hi,
            .resident => size > rule.hi,
        };
        if (!peer) continue;
        try peers.append(arena, i);
        try models.append(arena, c.model);
    }
    const s = try scores(arena, models.items);
    const out = try arena.alloc(?f64, cands.len);
    @memset(out, null);
    for (peers.items, s) |i, v| out[i] = v;
    return out;
}

/// Candidate `i`'s place among the scored peers, from `peerScores`, best
/// first, ties sharing a place; null if it has no score.
pub fn scoreRank(peer_scores: []const ?f64, i: usize) ?usize {
    const own = peer_scores[i] orelse return null;
    var above: usize = 0;
    for (peer_scores) |s| if (s) |v| {
        above += @intFromBool(v > own);
    };
    return above + 1;
}

/// Candidates with a score, best first.
fn byScore(arena: std.mem.Allocator, peer_scores: []const ?f64) ![]usize {
    var order: std.ArrayList(usize) = .empty;
    for (peer_scores, 0..) |v, i| if (v != null) try order.append(arena, i);
    std.mem.sort(usize, order.items, peer_scores, struct {
        fn f(s: []const ?f64, a: usize, b: usize) bool {
            if (s[a].? != s[b].?) return s[a].? > s[b].?;
            return a < b;
        }
    }.f);
    return order.items;
}

/// Labs by their eligible candidates' total popularity, most first, at most
/// `max`.
fn topLabs(arena: std.mem.Allocator, cands: []const Candidate, by_popularity: []const usize, max: usize) ![]const []const u8 {
    const Lab = struct { name: []const u8, total: u64 };
    var labs: std.ArrayList(Lab) = .empty;
    for (by_popularity) |i| {
        const c = cands[i];
        if (!c.eligible) continue;
        for (labs.items) |*l| {
            if (std.mem.eql(u8, l.name, c.model.lab)) {
                l.total +|= c.popularity;
                break;
            }
        } else try labs.append(arena, .{ .name = c.model.lab, .total = c.popularity });
    }
    std.mem.sort(Lab, labs.items, {}, struct {
        fn f(_: void, a: Lab, b: Lab) bool {
            if (a.total != b.total) return a.total > b.total;
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.f);
    const out = try arena.alloc([]const u8, @min(max, labs.items.len));
    for (out, labs.items[0..out.len]) |*o, l| o.* = l.name;
    return out;
}

fn morePopular(cands: []const Candidate, a: usize, b: usize) bool {
    if (cands[a].popularity != cands[b].popularity) return cands[a].popularity > cands[b].popularity;
    return a < b;
}

fn model(lab: []const u8, id: []const u8, benchmarks: []const catalog.Benchmark) catalog.Model {
    return .{ .lab = lab, .id = id, .name = id, .open_weights = true, .release_date = "2026-01", .license = null, .repos = &.{}, .benchmarks = benchmarks };
}

test "scores by percentile within groups" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var models: [12]catalog.Model = undefined;
    for (&models, 0..) |*m, i| {
        const v: f64 = @floatFromInt(i);
        const bs = try arena.alloc(catalog.Benchmark, if (i == 11) 1 else 3);
        bs[0] = .{ .name = "A", .score = .{ .number = v }, .version = "1" };
        if (i != 11) {
            bs[1] = .{ .name = "b", .score = .{ .number = 100 - v } };
            // Case doesn't split a group.
            bs[2] = .{ .name = if (i % 2 == 0) "B" else "b", .score = .{ .number = 0 } };
        }
        m.* = model("l", try std.fmt.allocPrint(arena, "m{d}", .{i}), bs);
    }
    const s = try scores(arena, &models);
    // m0: last of 12 in A (0/11), first of 11 in B (10/10, its best entry): 0.5.
    try testing.expectApproxEqAbs(@as(f64, 0.5), s[0].?, 1e-9);
    // m10: 10/11 in A, 0/10 in B.
    try testing.expectApproxEqAbs(@as(f64, 10.0) / 11.0 / 2.0, s[10].?, 1e-9);
    // m11 is in one group only.
    try testing.expectEqual(@as(?f64, null), s[11]);
}

const Fake = struct {
    /// Which candidates have a variant in the band.
    in: []const bool,
    asked: *usize,
    fn fit(f: Fake, i: usize) anyerror!?Choice {
        f.asked.* += 1;
        return if (f.in[i]) .{ .spec = .{ .owner = "o", .name = "n" }, .size = 1, .memory = 1 } else null;
    }
};

fn testCands(arena: std.mem.Allocator, labs: []const []const u8) ![]Candidate {
    const cands = try arena.alloc(Candidate, labs.len);
    for (cands, labs, 0..) |*c, l, i| c.* = .{ .model = model(l, l, &.{}), .popularity = 1000 - i };
    return cands;
}

test "takes the most popular in the band, under each lab constraint" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Popularity falls with the index; 3 has no variant in the band.
    const cands = try testCands(arena, &.{ "a", "a", "b", "b", "c", "c" });
    const in = [_]bool{ true, true, true, false, true, true };
    const none: [6]?f64 = @splat(null);
    var asked: usize = 0;
    const fake: Fake = .{ .in = &in, .asked = &asked };
    const rule: Rule = .{ .hi = 1, .by = .popular, .count = 3 };
    const any = try select(arena, cands, rule, &none, fake, Fake.fit);
    try testing.expectEqual(@as(usize, 3), any.len);
    try testing.expectEqual(@as(usize, 1), any[1].candidate);
    var r = rule;
    r.labs = .one_per_lab;
    const one_per_lab = try select(arena, cands, r, &none, fake, Fake.fit);
    for (one_per_lab, [_]usize{ 0, 2, 4 }) |p, want| try testing.expectEqual(want, p.candidate);
    // Rank counts every model in the band, the skipped lab's too.
    try testing.expectEqual(@as(usize, 4), one_per_lab[2].rank);
    r.labs = .{ .top_labs = 2 };
    r.count = 1;
    const diverse = try select(arena, cands, r, &none, fake, Fake.fit);
    for (diverse, [_]usize{ 0, 2 }) |p, want| try testing.expectEqual(want, p.candidate);
}

test "takes the best scoring, skips the ineligible and those too big unasked" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cands = try testCands(arena, &.{ "a", "b", "c", "d" });
    cands[0].eligible = false;
    // 1 trillion parameters is at least 350 GB counted whole.
    cands[1].params = 1_000_000_000_000;
    const in = [_]bool{ true, true, true, true };
    const s = [_]?f64{ 0.9, 0.8, 0.5, 0.7 };
    var asked: usize = 0;
    const picks = try select(arena, cands, .{ .hi = 32_000_000_000, .by = .best, .count = 2 }, &s, Fake{ .in = &in, .asked = &asked }, Fake.fit);
    for (picks, [_]usize{ 3, 2 }) |p, want| try testing.expectEqual(want, p.candidate);
    try testing.expectEqual(@as(?f64, 0.7), picks[0].score);
    try testing.expectEqual(@as(usize, 2), asked);
}

test "scores a model among peers of its size" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // 12 small models (8B: 4.4 GB) and 12 large (100B: 55 GB), on one benchmark
    // and another; the large score higher, as large models do.
    var cands: [24]Candidate = undefined;
    for (&cands, 0..) |*c, i| {
        const large = i >= 12;
        const v: f64 = @floatFromInt(i);
        const bs = try arena.alloc(catalog.Benchmark, 2);
        bs[0] = .{ .name = "A", .score = .{ .number = v } };
        bs[1] = .{ .name = "B", .score = .{ .number = v } };
        c.* = .{ .model = model("l", try std.fmt.allocPrint(arena, "m{d}", .{i}), bs), .popularity = 1, .params = if (large) 100_000_000_000 else 8_000_000_000 };
    }
    // Up to 12.5 GB: the best small model tops its peers, though below every large one.
    const small = try peerScores(arena, &cands, .{ .hi = 12_500_000_000, .by = .best, .count = 1 });
    try testing.expectEqual(@as(?f64, 1.0), small[11]);
    try testing.expectEqual(@as(?f64, null), small[12]);
    // 32 to 128 GB: only the large ones, from 0 to 1 among themselves.
    const large = try peerScores(arena, &cands, .{ .lo = 32_000_000_000, .hi = 128_000_000_000, .by = .best, .count = 1 });
    try testing.expectEqual(@as(?f64, 0.0), large[12]);
    try testing.expectEqual(@as(?f64, 1.0), large[23]);
    try testing.expectEqual(@as(?f64, null), large[0]);
    // Resident in 12.5 GB: the large ones, too big to hold whole.
    const resident = try peerScores(arena, &cands, .{ .hi = 12_500_000_000, .hold = .resident, .by = .best, .count = 1 });
    try testing.expectEqual(@as(?f64, 1.0), resident[23]);
    try testing.expectEqual(@as(?f64, null), resident[11]);
}

test "one ranking's lookups are capped over all its labs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // 150 models in each of two labs, none in the band.
    const labs = try arena.alloc([]const u8, 300);
    for (labs, 0..) |*l, i| l.* = if (i % 2 == 0) "a" else "b";
    const cands = try testCands(arena, labs);
    const in: [300]bool = @splat(false);
    const none: [300]?f64 = @splat(null);
    var asked: usize = 0;
    const picks = try select(arena, cands, .{ .hi = 1, .by = .popular, .count = 1, .labs = .{ .top_labs = 2 } }, &none, Fake{ .in = &in, .asked = &asked }, Fake.fit);
    try testing.expectEqual(@as(usize, 0), picks.len);
    try testing.expectEqual(@as(usize, max_lookups), asked);
}

test "a parameter count rules a band in or out" {
    const gb = 1_000_000_000;
    // 30B parameters: 10.5 to 21 GB counted whole.
    const p = 30 * gb;
    try testing.expect(couldFit(.{ .hi = 12 * gb, .by = .popular, .count = 1 }, p));
    try testing.expect(!couldFit(.{ .hi = 10 * gb, .by = .popular, .count = 1 }, p));
    try testing.expect(couldFit(.{ .lo = 20 * gb, .hi = 32 * gb, .by = .popular, .count = 1 }, p));
    try testing.expect(!couldFit(.{ .lo = 21 * gb, .hi = 32 * gb, .by = .popular, .count = 1 }, p));
    // Resident: only if it may be too big to hold whole.
    try testing.expect(couldFit(.{ .hi = 12 * gb, .hold = .resident, .by = .popular, .count = 1 }, p));
    try testing.expect(!couldFit(.{ .hi = 21 * gb, .hold = .resident, .by = .popular, .count = 1 }, p));
}

test "scores: ties share a percentile, and small groups don't count" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const b = struct {
        fn f(name: []const u8, v: f64) catalog.Benchmark {
            return .{ .name = name, .score = .{ .number = v } };
        }
    }.f;
    // Groups A and B have 10 models each; C has 9, under `min_group`.
    var models: [10]catalog.Model = undefined;
    for (&models, 0..) |*m, i| {
        const v: f64 = @floatFromInt(i);
        const bs: []const catalog.Benchmark = if (i < 9)
            try arena.dupe(catalog.Benchmark, &.{ b("A", 1), b("B", v), b("C", v) })
        else
            try arena.dupe(catalog.Benchmark, &.{ b("A", 1), b("B", v) });
        m.* = model("l", try std.fmt.allocPrint(arena, "m{d}", .{i}), bs);
    }
    const s = try scores(arena, &models);
    // All tie in A at 0.5; in B, m9 beats all nine others (1.0).
    try testing.expectApproxEqAbs(@as(f64, 0.75), s[9].?, 1e-9);
    // m0's C entry doesn't count: (0.5 + 0) / 2.
    try testing.expectApproxEqAbs(@as(f64, 0.25), s[0].?, 1e-9);
}

test "top labs break ties in total popularity by name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cands = try testCands(arena, &.{ "z", "b", "a" });
    for (cands) |*c| c.popularity = 5;
    const order = [_]usize{ 0, 1, 2 };
    const labs = try topLabs(arena, cands, &order, 2);
    try testing.expectEqualStrings("a", labs[0]);
    try testing.expectEqualStrings("b", labs[1]);
}

test "ranks among scored peers, ties sharing a place" {
    const s = [_]?f64{ 0.5, null, 0.9, 0.5, 0.1 };
    try testing.expectEqual(@as(?usize, 2), scoreRank(&s, 0));
    try testing.expectEqual(@as(?usize, 2), scoreRank(&s, 3));
    try testing.expectEqual(@as(?usize, 1), scoreRank(&s, 2));
    try testing.expectEqual(@as(?usize, 4), scoreRank(&s, 4));
    try testing.expectEqual(@as(?usize, null), scoreRank(&s, 1));
}
