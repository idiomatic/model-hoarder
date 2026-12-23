//! A base model's shape, for running variants larger than RAM: how much of
//! it is routed experts, which a mixture-of-experts model reads only a few
//! of per token, from its `config.json` (untrusted) and the Hub's exact
//! parameter total. Each routed expert is taken as a gated MLP of
//! `3 × hidden_size × expert width` parameters, as in every lab's MoE seen.

const std = @import("std");
const testing = std.testing;

/// The largest `config.json` read; real ones are a few KB.
pub const max_config_bytes = 1 << 20;
/// The most layers a config may have; real ones have under 200.
const max_layers = 1 << 16;

pub const Shape = union(enum) {
    /// No routed experts: every weight is read for every token.
    dense,
    moe: Moe,
};

pub const Moe = struct {
    /// Routed experts' share of all parameters, above 0 and at most 1.
    share: f64,
    /// Experts per MoE layer, and how many of them each token uses.
    experts: u32,
    per_token: u32,
};

/// The shape from `config.json` and the parameter total, or null where the
/// config can't be read or doesn't fit the total.
pub fn parse(arena: std.mem.Allocator, config: []const u8, total: u64) ?Shape {
    if (config.len > max_config_bytes or total == 0) return null;
    const root = std.json.parseFromSliceLeaky(std.json.Value, arena, config, .{}) catch return null;
    if (root != .object) return null;
    // Multimodal models keep the language model's settings in `text_config`.
    const c = if (root.object.get("text_config")) |t| (if (t == .object) t.object else return null) else root.object;
    const experts = (int(c, &.{ "num_experts", "n_routed_experts", "num_local_experts" }) catch return null) orelse {
        // Dense only if nothing else mentions experts: an unread key may be
        // an expert count by another name.
        for (c.keys(), c.values()) |k, v| {
            if (v != .null and std.ascii.findIgnoreCase(k, "expert") != null) return null;
        }
        return .dense;
    };
    // A single expert is every token's: dense.
    if (experts < 2) return .dense;
    const per_token = (int(c, &.{ "num_experts_per_tok", "num_experts_per_token", "experts_per_token" }) catch return null) orelse return null;
    const hidden = (int(c, &.{"hidden_size"}) catch return null) orelse return null;
    const width = (int(c, &.{ "moe_intermediate_size", "intermediate_size" }) catch return null) orelse return null;
    const layers = (int(c, &.{"num_hidden_layers"}) catch return null) orelse return null;
    if (per_token < 1 or per_token > experts or experts > 1 << 20) return null;
    if (hidden == 0 or width == 0 or layers == 0 or layers > max_layers) return null;
    const moe_layers = moeLayers(c, layers) orelse return null;
    const params = std.math.mul(u128, @as(u128, moe_layers) * experts * 3, @as(u128, hidden) * width) catch return null;
    if (params == 0 or params > total) return null;
    return .{ .moe = .{
        .share = @as(f64, @floatFromInt(params)) / @as(f64, @floatFromInt(total)),
        .experts = @intCast(experts),
        .per_token = @intCast(per_token),
    } };
}

/// Layers with routed experts: those marked 1 in a `moe_layer_freq` list;
/// else all, less `first_k_dense_replace` leading dense ones; or, in Qwen's
/// style, every `decoder_sparse_step`th layer not listed in `mlp_only_layers`.
fn moeLayers(c: std.json.ObjectMap, layers: u64) ?u64 {
    if (c.get("moe_layer_freq")) |f| if (f == .array) {
        if (f.array.items.len != layers) return null;
        var n: u64 = 0;
        for (f.array.items) |item| switch (item) {
            .integer => |i| n += @intFromBool(i == 1),
            else => return null,
        };
        return n;
    };
    const dense = (int(c, &.{"first_k_dense_replace"}) catch return null) orelse 0;
    if (dense >= layers) return null;
    const step = (int(c, &.{"decoder_sparse_step"}) catch return null) orelse 1;
    if (step == 0 or step > layers) return null;
    // A set, so an untrusted list costs its length, not its length × layers.
    var mlp_only: std.StaticBitSet(max_layers) = .empty;
    if (c.get("mlp_only_layers")) |v| switch (v) {
        .array => |a| {
            if (a.items.len > layers) return null;
            for (a.items) |item| switch (item) {
                .integer => |i| if (i >= 0 and i < layers) mlp_only.set(@intCast(i)) else return null,
                else => return null,
            };
        },
        else => return null,
    };
    var n: u64 = 0;
    var layer: u64 = dense;
    while (layer < layers) : (layer += 1) {
        // Qwen's rule: layer i has experts when (i + 1) is a multiple of the step.
        if ((layer + 1) % step != 0) continue;
        if (!mlp_only.isSet(@intCast(layer))) n += 1;
    }
    return if (n > 0) n else null;
}

/// The first of `names` present and not null, which must be a non-negative
/// integer; null if none is.
fn int(c: std.json.ObjectMap, names: []const []const u8) error{Invalid}!?u64 {
    for (names) |n| if (c.get(n)) |v| switch (v) {
        .null => {},
        .integer => |i| return if (i >= 0) @intCast(i) else error.Invalid,
        else => return error.Invalid,
    };
    return null;
}

/// Parses the Hub's model info for `safetensors.total`.
pub fn parseTotal(arena: std.mem.Allocator, json: []const u8) ?u64 {
    if (json.len > max_config_bytes) return null;
    const Info = struct { safetensors: ?struct { total: u64 } = null };
    const info = std.json.parseFromSliceLeaky(Info, arena, json, .{ .ignore_unknown_fields = true }) catch return null;
    const t = (info.safetensors orelse return null).total;
    return if (t > 0) t else null;
}

/// Whether a variant runs here, given usable RAM.
pub const Fit = enum {
    /// The whole variant fits.
    ram,
    /// Only its resident part fits; routed experts stay on SSD.
    ssd,
    no,
};

pub const Estimate = struct {
    /// Bytes needed for every token: all but the routed experts.
    resident: u64,
    /// Routed-expert bytes each token reads, if they're on SSD.
    per_token: u64,
    fit: Fit,
};

/// The active parameters a name states, by the mixture-of-experts convention
/// of an `A<N>B` part after the total, as in `Qwen4-35B-A3B` (3 billion):
/// a `-` or `_` separated part, `a` or `A`, a decimal number, then `b` or
/// `B`. Trusted over a config's estimate, which counts embedding tables, read
/// only a row per token, as read in full.
pub fn namedActive(name: []const u8) ?u64 {
    var it = std.mem.tokenizeAny(u8, name, "-_/");
    while (it.next()) |part| {
        if (part.len < 3 or (part[0] != 'a' and part[0] != 'A')) continue;
        const last = part[part.len - 1];
        if (last != 'b' and last != 'B') continue;
        const digits = part[1 .. part.len - 1];
        if (digits[0] < '0' or digits[0] > '9') continue;
        const billions = std.fmt.parseFloat(f64, digits) catch continue;
        if (!(billions >= 1e-9 and billions < 100_000)) continue;
        return @intFromFloat(billions * 1e9);
    }
    return null;
}

test "reads active parameters from names" {
    try testing.expectEqual(@as(?u64, 3_000_000_000), namedActive("Qwen4-35B-A3B"));
    try testing.expectEqual(@as(?u64, 7_000_000_000), namedActive("nemochonk-nano-95b-a7b-preview"));
    try testing.expectEqual(@as(?u64, 2_500_000_000), namedActive("o/m_A2.5B-mlx"));
    for ([_][]const u8{ "gemma-4-31b-it", "nemotron-3.5-bolt-e4b", "a-b", "Ab", "aXb", "llama-abb", "m-A0.0000000001B" }) |n| {
        try testing.expectEqual(@as(?u64, null), namedActive(n));
    }
}

/// Splits a variant of `size` bytes as its base is split, taking the experts
/// as quantized like the rest.
pub fn estimate(shape: Shape, size: u64, ram: u64) Estimate {
    const s: f64 = @floatFromInt(size);
    const resident: u64, const per_token: u64 = switch (shape) {
        .dense => .{ size, 0 },
        .moe => |m| .{
            bytes(s * (1 - m.share)),
            bytes(s * m.share * @as(f64, @floatFromInt(m.per_token)) / @as(f64, @floatFromInt(m.experts))),
        },
    };
    const fit: Fit = if (size <= ram) .ram else if (shape == .moe and resident <= ram) .ssd else .no;
    return .{ .resident = resident, .per_token = per_token, .fit = fit };
}

/// `f` as bytes, clamped to `u64`: a size near 2^64 rounds up to 2^64 as
/// an `f64`, which `@intFromFloat` can't take.
fn bytes(f: f64) u64 {
    if (!(f > 0)) return 0;
    if (f >= 0x1p64) return std.math.maxInt(u64);
    return @intFromFloat(f);
}

test "reads real configs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // gpt-oss-120b: 36 layers of 128 experts, 4 per token, `intermediate_size` 2880.
    const gpt = parse(arena, "{\"hidden_size\":2880,\"intermediate_size\":2880,\"num_hidden_layers\":36,\"num_local_experts\":128,\"num_experts_per_tok\":4}", 116_829_156_672).?.moe;
    try testing.expectApproxEqAbs(@as(f64, 0.98), gpt.share, 0.01);
    try testing.expectEqual(@as(u32, 128), gpt.experts);
    // GLM-5.3: three leading dense layers.
    const glm = parse(arena, "{\"hidden_size\":6144,\"moe_intermediate_size\":2048,\"num_hidden_layers\":78,\"n_routed_experts\":256,\"num_experts_per_tok\":8,\"first_k_dense_replace\":3}", 744_000_000_000).?.moe;
    try testing.expectApproxEqAbs(@as(f64, 75.0 * 256 * 3 * 6144 * 2048) / 744e9, glm.share, 1e-9);
    // MiniMax: a list marking MoE layers; text_config nesting.
    const mm = parse(arena, "{\"text_config\":{\"hidden_size\":4,\"intermediate_size\":4,\"num_hidden_layers\":3,\"num_local_experts\":2,\"num_experts_per_tok\":1,\"moe_layer_freq\":[0,1,1]}}", 1000).?.moe;
    try testing.expectApproxEqAbs(@as(f64, 2.0 * 2 * 3 * 4 * 4) / 1000, mm.share, 1e-9);
    try testing.expectEqual(Shape.dense, parse(arena, "{\"hidden_size\":5376,\"num_hidden_layers\":60}", 31e9).?);
    // Flint: its first two layers dense, as `mlp_only_layers` says; 95%, not 99%.
    const flint = parse(arena, "{\"decoder_sparse_step\":1,\"hidden_size\":2048,\"intermediate_size\":6144,\"mlp_only_layers\":[0,1],\"moe_intermediate_size\":512,\"num_experts\":256,\"num_experts_per_tok\":6,\"num_hidden_layers\":49}", 39_785_287_456).?.moe;
    try testing.expectApproxEqAbs(@as(f64, 47.0 * 256 * 3 * 2048 * 512) / 39_785_287_456, flint.share, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.951), flint.share, 0.001);
    // Every second layer, as `decoder_sparse_step` 2 says: layers 1 and 3 of 4.
    const step = parse(arena, "{\"decoder_sparse_step\":2,\"hidden_size\":4,\"moe_intermediate_size\":4,\"num_hidden_layers\":4,\"num_experts\":2,\"num_experts_per_tok\":1}", 1000).?.moe;
    try testing.expectApproxEqAbs(@as(f64, 2.0 * 2 * 3 * 4 * 4) / 1000, step.share, 1e-9);
}

test "refuses configs that don't add up" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const base = "\"hidden_size\":4,\"moe_intermediate_size\":4,\"num_hidden_layers\":2,";
    for ([_][]const u8{
        "",
        "[]",
        "{\"text_config\":1}",
        "{" ++ base ++ "\"num_experts\":8}",
        "{" ++ base ++ "\"num_experts\":8,\"num_experts_per_tok\":9}",
        "{" ++ base ++ "\"num_experts\":\"8\",\"num_experts_per_tok\":2}",
        "{" ++ base ++ "\"num_experts\":8,\"num_experts_per_tok\":-1}",
        "{" ++ base ++ "\"num_experts\":8,\"num_experts_per_tok\":2,\"first_k_dense_replace\":2}",
        "{" ++ base ++ "\"num_experts\":8,\"num_experts_per_tok\":2,\"moe_layer_freq\":[1]}",
        // `mlp_only_layers` longer than the layers, or naming one not there.
        "{" ++ base ++ "\"num_experts\":8,\"num_experts_per_tok\":2,\"mlp_only_layers\":[0,0,0]}",
        "{" ++ base ++ "\"num_experts\":8,\"num_experts_per_tok\":2,\"mlp_only_layers\":[2]}",
        "{" ++ base ++ "\"num_experts\":8,\"num_experts_per_tok\":2,\"mlp_only_layers\":[-1]}",
        // Every layer dense.
        "{" ++ base ++ "\"num_experts\":8,\"num_experts_per_tok\":2,\"mlp_only_layers\":[1,0]}",
        // More expert parameters than the total.
        "{" ++ base ++ "\"num_experts\":800,\"num_experts_per_tok\":2}",
    }) |bad| try testing.expectEqual(@as(?Shape, null), parse(arena, bad, 1000));
    try testing.expectEqual(@as(?Shape, null), parse(arena, "{" ++ base ++ "\"num_experts\":8,\"num_experts_per_tok\":2}", 0));
}

test "reads a long mlp_only_layers in linear time" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // All layers dense but the first: quadratic, this was 2^32 steps.
    var config: std.ArrayList(u8) = .empty;
    try config.print(arena, "{{\"hidden_size\":4,\"moe_intermediate_size\":4,\"num_hidden_layers\":{d},\"num_experts\":2,\"num_experts_per_tok\":1,\"mlp_only_layers\":[", .{max_layers});
    for (1..max_layers) |i| try config.print(arena, "{s}{d}", .{ if (i > 1) "," else "", i });
    try config.appendSlice(arena, "]}");
    const m = parse(arena, config.items, 1000).?.moe;
    try testing.expectApproxEqAbs(@as(f64, 1.0 * 2 * 3 * 4 * 4) / 1000, m.share, 1e-9);
}

test "reads expert counts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const base = "\"hidden_size\":4,\"moe_intermediate_size\":4,\"num_hidden_layers\":2,";
    // A null count is skipped for the next name.
    const skipped = parse(arena, "{" ++ base ++ "\"num_experts\":null,\"num_local_experts\":2,\"num_experts_per_tok\":1}", 1000).?.moe;
    try testing.expectEqual(@as(u32, 2), skipped.experts);
    // Zero experts, or one, is dense; so are expert keys that are all null.
    for ([_][]const u8{
        "{" ++ base ++ "\"num_experts\":0}",
        "{" ++ base ++ "\"num_experts\":1,\"num_experts_per_tok\":1}",
        "{" ++ base ++ "\"num_experts\":null,\"num_experts_per_tok\":null}",
    }) |dense| try testing.expectEqual(@as(?Shape, .dense), parse(arena, dense, 1000));
    // An expert key not read may be a count by another name: unknown.
    for ([_][]const u8{
        "{" ++ base ++ "\"moe_num_experts\":8,\"num_experts_per_tok\":2}",
        "{" ++ base ++ "\"num_experts_per_tok\":2}",
        "{" ++ base ++ "\"num_experts\":null,\"Expert_Count\":8}",
    }) |unknown| try testing.expectEqual(@as(?Shape, null), parse(arena, unknown, 1000));
}

test "estimates fits" {
    const moe: Shape = .{ .moe = .{ .share = 0.75, .experts = 8, .per_token = 2 } };
    const e = estimate(moe, 40e9, 12.5e9);
    try testing.expectEqual(@as(u64, 10e9), e.resident);
    try testing.expectEqual(@as(u64, 7.5e9), e.per_token);
    try testing.expectEqual(Fit.ssd, e.fit);
    try testing.expectEqual(Fit.ram, estimate(moe, 12e9, 12.5e9).fit);
    try testing.expectEqual(Fit.no, estimate(moe, 60e9, 12.5e9).fit);
    try testing.expectEqual(Fit.no, estimate(.dense, 16e9, 12.5e9).fit);
    try testing.expectEqual(@as(u64, 0), estimate(.dense, 16e9, 12.5e9).per_token);
    // The largest size, which rounds up to 2^64 as a float.
    const max = std.math.maxInt(u64);
    const whole = estimate(.{ .moe = .{ .share = 0.5, .experts = 1, .per_token = 1 } }, max, max);
    try testing.expectEqual(Fit.ram, whole.fit);
    try testing.expectEqual(@as(u64, max), estimate(.{ .moe = .{ .share = 1e-300, .experts = 2, .per_token = 1 } }, max, 0).resident);
}

test "parses totals" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(@as(?u64, 116829156672), parseTotal(arena, "{\"id\":\"x\",\"safetensors\":{\"parameters\":{\"BF16\":1},\"total\":116829156672}}"));
    try testing.expectEqual(@as(?u64, null), parseTotal(arena, "{\"id\":\"x\"}"));
    try testing.expectEqual(@as(?u64, null), parseTotal(arena, "{\"safetensors\":{\"total\":-1}}"));
}

fn fuzzConfig(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [1024]u8 = undefined;
    const len = smith.slice(&buf);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const shape = parse(arena_state.allocator(), buf[0..len], 1_000_000) orelse return;
    switch (shape) {
        .dense => {},
        .moe => |m| {
            try testing.expect(m.share > 0 and m.share <= 1);
            try testing.expect(m.per_token >= 1 and m.per_token <= m.experts);
            const e = estimate(shape, 1_000_000, 500_000);
            try testing.expect(e.resident <= 1_000_000 and e.per_token <= 1_000_000);
        },
    }
}

// Untrusted input: a base model's `config.json`, from the Hub.
test "fuzz: arbitrary configs" {
    try std.testing.fuzz({}, fuzzConfig, .{ .corpus = &.{
        "{\"hidden_size\":4,\"moe_intermediate_size\":4,\"num_hidden_layers\":2,\"num_experts\":8,\"num_experts_per_tok\":2}",
        "{\"text_config\":{\"num_local_experts\":2,\"moe_layer_freq\":[0,1]}}",
    } });
}

fn fuzzName(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [256]u8 = undefined;
    const len = smith.slice(&buf);
    const active = namedActive(buf[0..len]) orelse return;
    try testing.expect(active > 0 and active < 100_000 * 1_000_000_000);
}

// Untrusted input: model and repository names, from models.dev and the Hub.
test "fuzz: arbitrary names" {
    try std.testing.fuzz({}, fuzzName, .{ .corpus = &.{
        "Qwen4-35B-A3B",
        "o/m_A2.5B-mlx",
        "x-A1e300B",
    } });
}

fn fuzzTotal(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [1024]u8 = undefined;
    const len = smith.slice(&buf);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const total = parseTotal(arena_state.allocator(), buf[0..len]) orelse return;
    try testing.expect(total > 0);
}

// Untrusted input: the Hub's model info, or whatever answers at `--endpoint`.
test "fuzz: arbitrary model info totals" {
    try std.testing.fuzz({}, fuzzTotal, .{ .corpus = &.{
        "{\"id\":\"x\",\"safetensors\":{\"parameters\":{\"BF16\":1},\"total\":116829156672}}",
    } });
}
