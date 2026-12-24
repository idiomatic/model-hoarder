const std = @import("std");
const manifest = @import("build.zig.zon");

/// The modules, each importing only those before it; a module's undeclared
/// import doesn't build, which is how the layering is enforced. Add new
/// modules here, in dependency order (see AGENTS.md).
const modules = [_]struct { name: []const u8, imports: []const []const u8 }{
    .{ .name = "spec", .imports = &.{} },
    .{ .name = "hub", .imports = &.{} },
    .{ .name = "script", .imports = &.{} },
    .{ .name = "toml", .imports = &.{} },
    .{ .name = "catalog", .imports = &.{ "toml", "spec" } },
    .{ .name = "variants", .imports = &.{"spec"} },
    .{ .name = "pick", .imports = &.{ "catalog", "spec" } },
    .{ .name = "cache", .imports = &.{} },
};

/// Targets `zig build check` compiles from any one machine.
const check_targets = [_][]const u8{
    "x86_64-linux-musl",
    "aarch64-linux-musl",
    "x86_64-macos",
    "aarch64-macos",
    "x86_64-windows",
    "aarch64-windows",
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const test_step = b.step("test", "Run unit tests");
    const check_step = b.step("check", "Compile every target, tests included");

    const app = addApp(b, target, optimize);
    b.installArtifact(app.exe);
    for (app.tests) |t| test_step.dependOn(&b.addRunArtifact(t).step);

    const run_step = b.step("run", "Run model-hoarder");
    const run_cmd = b.addRunArtifact(app.exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    run_step.dependOn(&run_cmd.step);

    for (check_targets) |triple| {
        const t = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = triple }) catch unreachable);
        const checked = addApp(b, t, .Debug);
        check_step.dependOn(&checked.exe.step);
        for (checked.tests) |test_compile| check_step.dependOn(&test_compile.step);
    }
}

/// The app for `target`, and its tests: each module's, the app's, and those
/// running the built binary.
fn addApp(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) struct {
    exe: *std.Build.Step.Compile,
    tests: [modules.len + 2]*std.Build.Step.Compile,
} {
    const options = b.addOptions();
    options.addOption([]const u8, "version", manifest.version);

    var tests: [modules.len + 2]*std.Build.Step.Compile = undefined;
    var imports: [modules.len + 1]std.Build.Module.Import = undefined;
    imports[0] = .{ .name = "build_options", .module = options.createModule() };
    for (modules, 1..) |m, i| {
        const module = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{s}/root.zig", .{m.name})),
            .target = target,
            .optimize = optimize,
        });
        for (m.imports) |name| {
            const import = for (imports[0..i]) |import| {
                if (std.mem.eql(u8, import.name, name)) break import;
            } else std.debug.panic("{s} imports {s}, which isn't declared before it", .{ m.name, name });
            module.addImport(name, import.module);
        }
        imports[i] = .{ .name = m.name, .module = module };
        tests[i - 1] = b.addTest(.{ .name = m.name, .root_module = module });
    }

    const exe = b.addExecutable(.{
        .name = "model-hoarder",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &imports,
        }),
    });
    // docs/cli.md, so a test checks its limits against the constants.
    exe.root_module.addAnonymousImport("cli.md", .{ .root_source_file = b.path("docs/cli.md") });
    tests[modules.len] = b.addTest(.{ .name = "app", .root_module = exe.root_module });
    // Tests running the built binary against a Hub stand-in on loopback.
    const cli_options = b.addOptions();
    cli_options.addOptionPath("exe", exe.getEmittedBin());
    cli_options.addOptionPath("cli_doc", b.path("docs/cli.md"));
    cli_options.addOption([]const u8, "models_dev", b.root.joinString(b.allocator, "vendor/models.dev") catch @panic("OOM"));
    const cli = b.createModule(.{
        .root_source_file = b.path("tests/cli.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "cli_options", .module = cli_options.createModule() }},
    });
    cli.addAnonymousImport("listing.json", .{ .root_source_file = b.path("src/hub/testdata/tiny-random-gpt2.json") });
    tests[modules.len + 1] = b.addTest(.{ .name = "cli", .root_module = cli });
    return .{ .exe = exe, .tests = tests };
}
