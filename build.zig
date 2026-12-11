const std = @import("std");
const Translator = @import("translate_c").Translator;

const Build = std.Build;
const Module = Build.Module;

const Package = struct { name: []const u8, root: []const u8, imports: []const []const u8, fixtures: bool = true };

// in dependency order: a package only imports those above it
const PACKAGES = [_]Package{
    .{ .name = "base", .root = "src/base/root.zig", .imports = &.{}, .fixtures = false },
    .{ .name = "rangecoder", .root = "src/rangecoder.zig", .imports = &.{"base"}, .fixtures = false },
    .{ .name = "phc", .root = "src/phc/root.zig", .imports = &.{ "base", "rangecoder" } },
    .{ .name = "replay", .root = "src/replay/root.zig", .imports = &.{ "base", "rangecoder" } },
    .{ .name = "ease", .root = "src/ease.zig", .imports = &.{"base"} },
    .{ .name = "rules", .root = "src/rules.zig", .imports = &.{ "base", "phc" } },
    .{ .name = "judge", .root = "src/judge/root.zig", .imports = &.{ "base", "phc", "replay", "rules" } },
    .{ .name = "fan", .root = "src/fan/root.zig", .imports = &.{ "base", "ease", "phc" } },
    .{ .name = "chart", .root = "src/chart/root.zig", .imports = &.{"base"} },
    .{ .name = "editor", .root = "src/editor/root.zig", .imports = &.{ "base", "ease", "phc" } },
};
const CORE = names: {
    var all: [PACKAGES.len][]const u8 = undefined;
    for (PACKAGES, &all) |package, *name| name.* = package.name;
    break :names all;
};

// every lua source but lua.c, ltests.c and onelua.c
const LUA_SOURCES = [_][]const u8{
    "lapi.c",    "lauxlib.c", "lbaselib.c", "lcode.c",    "lcorolib.c", "lctype.c",   "ldblib.c", "ldebug.c",
    "ldo.c",     "ldump.c",   "lfunc.c",    "lgc.c",      "linit.c",    "liolib.c",   "llex.c",   "lmathlib.c",
    "lmem.c",    "loadlib.c", "lobject.c",  "lopcodes.c", "loslib.c",   "lparser.c",  "lstate.c", "lstring.c",
    "lstrlib.c", "ltable.c",  "ltablib.c",  "ltm.c",      "lundump.c",  "lutf8lib.c", "lvm.c",    "lzio.c",
};
const LUA_FLAGS = [_][]const u8{"-DLUA_USE_POSIX"};

const Options = struct {
    target: Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    libc: ?bool = null,
    strip: ?bool = null,
    pic: ?bool = null,
    // the folder holding lua.h, which adds the `lua` module
    lua: ?Build.LazyPath = null,
    libc_file: ?Build.LazyPath = null,
    public: bool = false,
};

const Graph = struct {
    b: *Build,
    options: Options,
    modules: std.StringArrayHashMapUnmanaged(*Module) = .empty,

    fn get(graph: *const Graph, name: []const u8) *Module {
        return graph.modules.get(name) orelse std.debug.panic("no module {s}", .{name});
    }

    fn add(graph: *Graph, name: []const u8, root: []const u8, imports: []const []const u8) *Module {
        const b = graph.b;
        const options: Module.CreateOptions = .{
            .root_source_file = b.path(root),
            .target = graph.options.target,
            .optimize = graph.options.optimize,
            .link_libc = graph.options.libc,
            .strip = graph.options.strip,
            .pic = graph.options.pic,
        };
        const module = if (graph.options.public) b.addModule(name, options) else b.createModule(options);
        for (imports) |import| module.addImport(import, graph.get(import));
        graph.modules.put(b.graph.arena, name, module) catch @panic("OOM");
        return module;
    }

    fn init(b: *Build, options: Options) Graph {
        var graph: Graph = .{ .b = b, .options = options };
        for (PACKAGES) |package| {
            const module = graph.add(package.name, package.root, package.imports);
            // goldens of the package's tests, embedded by name
            if (package.fixtures) module.addAnonymousImport("fixtures", .{
                .root_source_file = b.path(b.fmt("fixtures/{s}/root.zig", .{package.name})),
            });
        }
        if (options.lua) |include| {
            const translator: Translator = .init(b.dependency("translate_c", .{}), .{
                .c_source_file = b.path("src/lua/c.h"),
                .target = options.target,
                .optimize = options.optimize,
                .libc_file = options.libc_file,
            });
            translator.addIncludePath(include);
            // aro does not define the api level the ndk's headers require, clang reads it from the triple
            const os = options.target.result.os;
            if (options.target.result.abi.isAndroid()) translator.defineCMacro("__ANDROID_MIN_SDK_VERSION__", b.fmt("{d}", .{os.version_range.linux.android}));
            const module = graph.add("lua", "src/lua/root.zig", &CORE);
            module.link_libc = true;
            module.addImport("c", translator.mod);
        }
        return graph;
    }

    // a program over every package
    fn program(graph: *Graph, name: []const u8, path: []const u8) *Module {
        return graph.add(name, path, graph.modules.keys());
    }
};

fn addLua(module: *Module, dir: Build.LazyPath) void {
    module.addIncludePath(dir);
    module.addCSourceFiles(.{ .root = dir, .files = &LUA_SOURCES, .flags = &LUA_FLAGS });
}

pub fn build(b: *Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const lua_include = b.option([]const u8, "lua-include", "The folder holding lua.h (default: lua 5.4.7, fetched)");
    const libc_file = b.option([]const u8, "libc-file", "A libc.txt for targets zig has no libc for");

    const musl = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .musl });
    const wasm32 = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const libc: ?Build.LazyPath = if (libc_file) |path| b.graph.cwdRelativePath(path) else null;

    // lua's sources are only fetched by the steps that compile or read them
    const fetched: ?Build.LazyPath = if (b.lazyDependency("lua", .{})) |lua| lua.path("") else null;
    const lua: ?Build.LazyPath = if (lua_include) |path| b.graph.cwdRelativePath(path) else fetched;

    // what another build.zig imports: b.dependency("coo", .{ .target, .optimize, .@"lua-include" }).module("phc")
    _ = Graph.init(b, .{ .target = target, .optimize = optimize, .lua = lua, .libc_file = libc, .public = true });

    const test_step = b.step("test", "Run every module's tests");
    var tested = Graph.init(b, .{ .target = musl, .optimize = .safe, .libc = true, .lua = fetched });
    for (tested.modules.keys(), tested.modules.values()) |name, module| {
        const tests = b.addTest(.{ .name = b.fmt("{s}-test", .{name}), .root_module = module });
        const run = b.addRunArtifact(tests);
        // fixtures/lua/*.lua are found from the repo's root
        run.setCwd(b.path(""));
        const step = b.step(b.fmt("test:{s}", .{name}), b.fmt("Run the tests of {s}", .{name}));
        step.dependOn(&run.step);
        if (std.mem.eql(u8, name, "lua")) {
            addLua(module, fetched.?);
            step.dependOn(&b.addInstallArtifact(tests, .{}).step);
        }
        test_step.dependOn(step);
    }

    var web = Graph.init(b, .{ .target = wasm32, .optimize = .small, .strip = true });
    const wasm = b.addExecutable(.{ .name = "coo", .root_module = web.program("wasm", "src/wasm/root.zig") });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    b.step("wasm", "Build zig-out/bin/coo.wasm").dependOn(&b.addInstallArtifact(wasm, .{}).step);

    var native = Graph.init(b, .{ .target = target, .optimize = .fast });
    const cli = b.addExecutable(.{ .name = "coo", .root_module = native.program("cli", "src/cli.zig") });
    b.step("cli", "Build zig-out/bin/coo").dependOn(&b.addInstallArtifact(cli, .{}).step);

    var benched = Graph.init(b, .{ .target = b.graph.host, .optimize = .fast });
    const bench = b.addRunArtifact(b.addExecutable(.{ .name = "bench", .root_module = benched.program("bench", "bench/bench.zig") }));
    bench.setCwd(b.path(""));
    bench.addPassthruArgs();
    b.step("bench", "Run bench/bench.zig").dependOn(&bench.step);

    const ir = b.step("ir", "Write the release builds' LLVM IR to zig-out/ir");
    ir.dependOn(&b.addInstallFile(wasm.getEmittedLlvmIr(), "ir/wasm.ll").step);
    ir.dependOn(&b.addInstallFile(cli.getEmittedLlvmIr(), "ir/cli.ll").step);

    // without -Dlua-include the lib waits for lua, which zig fetches then runs this function again
    if (lua != null) {
        var linked = Graph.init(b, .{ .target = target, .optimize = .fast, .strip = true, .pic = true, .lua = lua, .libc_file = libc });
        const lib = b.addLibrary(.{ .name = "coo", .root_module = linked.get("lua") });
        if (libc) |path| lib.setLibCFile(path);
        b.step("lib", "Build zig-out/lib/libcoo.a").dependOn(&b.addInstallArtifact(lib, .{}).step);
        ir.dependOn(&b.addInstallFile(lib.getEmittedLlvmIr(), "ir/lib.ll").step);
    }

    // temporary: the old lua and c next to the new, for the parity scripts
    const old = b.graph.cwdRelativePath("../mod");
    var compared = Graph.init(b, .{ .target = musl, .optimize = .fast, .libc = true, .lua = old.path(b, "vendor/lua") });
    const plua = b.addExecutable(.{ .name = "plua", .root_module = compared.program("plua", "parity/plua.zig") });
    addLua(plua.root_module, old.path(b, "vendor/lua"));
    plua.root_module.addIncludePath(b.path("parity/shim"));
    plua.root_module.addIncludePath(old.path(b, "vendor/tinf/src"));
    plua.root_module.addCSourceFiles(.{ .root = old, .files = &.{ "phigrospp/phc.c", "vendor/tinf/src/tinflate.c" } });
    b.step("parity", "Build zig-out/bin/plua").dependOn(&b.addInstallArtifact(plua, .{}).step);
}
