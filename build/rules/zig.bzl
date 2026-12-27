"""Compile a final Zig binary from its reachable modules and native inputs."""

load("//:build/defs/features.bzl", "OPTIMIZATIONS", "SYSTEM_LINKS", "configuration", "native_inputs")
load("//:build/defs/modules.bzl", "MODULES")
load("//:build/defs/native.bzl", "NATIVE")
load("//:build/defs/sources.bzl", "VERSION")
load("//:build/defs/targets.bzl", "RAW", "programs")
load("//:build/rules/native.bzl", "NativeInfo")
load("//:build/rules/tools.bzl", "TSAN_ATTRS", "action_env", "openssl_flags", "tsan_compile")

def _options(ctx, inputs, name, contents):
    out = ctx.actions.declare_file(ctx.label.name + ".options/" + name + ".zig")
    ctx.actions.write(out, contents)
    inputs.append(out)
    return out.path

def _compile(ctx):
    cfg = configuration(ctx)
    kind = ctx.attr.kind
    lib = kind in ["shared", "static", "c"]
    out = ctx.actions.declare_file({
        "shared": "libgrpc_lite.so.1.0.0",
        "static": "libgrpc_lite.a",
        "c": "grpc_lite.c",
    }.get(kind, ctx.label.name))
    inputs = ctx.files.srcs + ctx.files.packages + ctx.files.schemas
    flags = ["-O" + OPTIMIZATIONS[cfg.optimize][0]]
    if cfg.target != "native":
        flags.extend(["-target", cfg.target])
    if cfg.tsan:
        flags.append("-fsanitize-thread")
    if cfg.ubsan:
        flags.append("-fsanitize-c=full")
    if cfg.tsan or cfg.ubsan or cfg.gperftools or cfg.tcmalloc:
        flags.append("-fno-omit-frame-pointer")
    args = ["build-lib" if lib else ("test" if kind == "test" else "build-exe"), "-lc"]
    if kind == "test":
        args.append("--test-no-exec")
        if ctx.attr.coverage_binary:
            args.append("-fllvm")
    if lib:
        args.extend(["--name", "grpc_lite"])
    if kind == "shared":
        args.extend(["-dynamic", "--version", "1.0.0"])
    if kind == "c":
        if cfg.tls != "none" or cfg.gperftools or cfg.tcmalloc or cfg.tsan or cfg.ubsan:
            fail("generated C requires the cleartext release configuration")
        if cfg.target == "native":
            fail("generated C requires --define=portable_glibc=true for reproducible native bindings")
        args.append("-ofmt=c")
        flags = ["-Osafe", "-target", cfg.target]
    # Linking host DSOs makes build-lib emit a shared object even with an
    # .a output name. Static SDK consumers link OpenSSL at the final link.
    if cfg.tls == "openssl" and kind != "static":
        args.extend(openssl_flags())
    args.extend(["-l" + link for link in SYSTEM_LINKS])
    modules = {}
    bindings = []
    archives = []
    for dep in ctx.attr.libraries:
        info = dep[NativeInfo]
        key = dep.label.name
        binding = "openssl_bindings" if key == "openssl" else NATIVE[key].binding
        if key != "gperftools":
            bindings.append(binding)
        modules[binding] = (info.bindings.path, [])
        inputs.append(info.bindings)
        if info.archive and kind != "c":
            inputs.append(info.archive)
            archives.append(info.archive.path)
        if info.force_link:
            inputs.append(info.force_link)
            args.extend([info.force_link.path, "-lc++"])
    if kind != "static":
        args.extend(archives)
    for key, spec in MODULES.items():
        modules[key] = (spec.root, spec.imports + (bindings if key == "grpc_lite" else []))
    opts = """
pub const version = "%s";
pub const io_uring: enum { auto, true, false } = .%s;
pub const tls = %s;
pub const mbedtls = %s;
pub const sanitize_thread = %s;
""" % (VERSION, cfg.io_uring, json.encode(cfg.tls != "none"), json.encode(cfg.tls == "mbedtls"), json.encode(cfg.tsan))
    modules["grpc_lite_options"] = (_options(ctx, inputs, "grpc", opts), [])
    if "consumer_options" in ctx.attr.imports:
        modules["consumer_options"] = (_options(ctx, inputs, "consumer", "pub const tls = %s;\n" % json.encode(cfg.tls != "none")), [])
    modules["xev"] = ("vendor/libxev/src/main.zig", ["xev_options"])
    modules["xev_options"] = (_options(ctx, inputs, "xev", "pub const io_uring = %s;\n" % json.encode(cfg.io_uring != "false")), [])
    if "grpc_lite_gperftools" in ctx.attr.imports:
        if not (cfg.gperftools or cfg.tcmalloc):
            fail("use --config=profile or --define=tcmalloc=true")
        profiling = "pub const cpu_profiler = %s;\npub const tcmalloc = %s;\n" % (json.encode(cfg.gperftools), json.encode(cfg.tcmalloc))
        modules["grpc_lite_gperftools_options"] = (_options(ctx, inputs, "profiling", profiling), [])
        modules["grpc_lite_gperftools"] = ("src/gperftools.zig", ["grpc_lite", "grpc_lite_gperftools_options", "gperftools_bindings"])
    for dep in ctx.attr.packages:
        key = dep.label.name.removesuffix("_tree")
        root, imports = {
            "nanozlog": ("src/root.zig", ["zeit"]),
            "zeit": ("src/zeit.zig", []),
            "protobuf": ("src/protobuf.zig", []),
            "zio": ("src/zio.zig", ["zio_build_options"]),
        }[key]
        modules[key] = (dep.files.to_list()[0].path + "/" + root, imports)
        if key == "zio":
            backend = {"auto": "null", "true": '"io_uring"', "false": '"epoll"'}[cfg.io_uring]
            zio = """pub const backend: ?[]const u8 = %s;
pub const scheduling: []const u8 = "work_stealing";
pub const resolve_beneath_mode: []const u8 = "strict";
pub const no_hacks = false;
pub const scheduler_metrics = true;
pub const debug_cancel = false;
""" % backend
            modules["zio_build_options"] = (_options(ctx, inputs, "zio", zio), [])
    for schema in ctx.attr.schemas:
        modules[schema.label.name] = (schema.files.to_list()[0].path, ["protobuf"])
    if ctx.file.main:
        inputs.append(ctx.file.main)
        modules["root"] = (ctx.file.main.path, ctx.attr.imports)
    pending = ["root" if ctx.file.main else "grpc_lite"]
    for i in range(len(modules)):
        if i >= len(pending):
            break
        name = pending[i]
        path, imports = modules[name]
        args.extend(flags)
        for dep in imports:
            args.extend(["--dep", dep])
            if dep not in pending:
                pending.append(dep)
        args.append("-M%s=%s" % (name, path))
    binary = out if kind != "static" else ctx.actions.declare_file("unpacked/libgrpc_lite.a")
    args.append("-femit-bin=" + binary.path)
    command = ["zig"]
    if kind == "c":
        # Match the single CPU used by the release generator.
        command = ["python3", "-c", "import os,sys; os.sched_setaffinity(0,{min(os.sched_getaffinity(0))}); os.execvp('zig',['zig',*sys.argv[1:]])"]
    if cfg.tsan and not lib:
        tsan_compile(ctx, args, inputs, binary, "GrpcZig")
    else:
        ctx.actions.run(
            executable = "/usr/bin/env",
            arguments = command + args,
            inputs = inputs,
            outputs = [binary],
            env = action_env(ctx),
            mnemonic = "GrpcZig",
        )
    if kind == "static":
        ctx.actions.run(
            executable = "/bin/bash",
            arguments = [ctx.file._pack.path, binary.path, out.path, "zig"] + archives,
            inputs = [ctx.file._pack, binary] + [dep[NativeInfo].archive for dep in ctx.attr.libraries if dep[NativeInfo].archive],
            outputs = [out],
            env = action_env(ctx),
            mnemonic = "GrpcArchive",
        )
    runfiles = ctx.runfiles(files = [ctx.file._supp] if cfg.tsan and not lib else [])
    return [DefaultInfo(files = depset([out]), executable = None if lib else out, runfiles = runfiles)]

_ATTRS = {
    "kind": attr.string(),
    "coverage_binary": attr.bool(),
    "main": attr.label(allow_single_file = True),
    "imports": attr.string_list(),
    "srcs": attr.label_list(allow_files = True),
    "libraries": attr.label_list(providers = [NativeInfo]),
    "packages": attr.label_list(),
    "schemas": attr.label_list(),
    "_pack": attr.label(default = "//:tools/package_static_library.sh", allow_single_file = True),
    "_supp": attr.label(default = "//:tools/tsan.supp", allow_single_file = True),
}

_zig_lib = rule(implementation = _compile, attrs = _ATTRS)
_zig_bin = rule(implementation = _compile, attrs = dict(_ATTRS, **TSAN_ATTRS), executable = True)
_zig_test = rule(implementation = _compile, attrs = dict(_ATTRS, **TSAN_ATTRS), test = True)

def _target(name, main = None, imports = [], kind = "exe", run = False, tags = [], coverage_binary = False):
    packages = [":nanozlog_tree", ":zeit_tree"]
    schemas = [":" + s for s in ["demo_proto", "grpc_testing"] if s in imports]
    if schemas or any([MODULES[d].feature == "typed" for d in imports if d in MODULES]):
        packages.append(":protobuf_tree")
    if "zio" in imports:
        packages.append(":zio_tree")
    builder = _zig_test if run or kind == "test" else (_zig_bin if kind == "exe" else _zig_lib)
    if coverage_binary:
        builder = _zig_bin
    builder(
        name = name,
        main = main,
        imports = imports,
        kind = kind,
        coverage_binary = coverage_binary,
        libraries = native_inputs(),
        packages = packages,
        schemas = schemas,
        srcs = [":runtime_sources"] + (native.glob(["tests/official/*.zig"]) if main and main.startswith("tests/official/") else []),
        tags = tags,
    )

def zig_targets():
    native.filegroup(name = "runtime_sources", srcs = native.glob(["src/**/*.zig", "src/**/*.pem", "vendor/libxev/src/**"]))
    _target("grpc_static", kind = "static")
    _target("grpc_shared", kind = "shared")
    _target("runtime_c", kind = "c", tags = ["manual"])
    _target("raw_consumer", "tests/consumer/raw/src/main.zig", RAW + ["grpc_lite_async", "consumer_options"], run = True)
    _target("core_test", kind = "test")
    _target("coverage_bin", kind = "test", coverage_binary = True, tags = ["manual"])
    for spec in programs():
        if spec.label == "zio-typed":
            _target("typed_consumer", spec.source, spec.imports, run = True)
        else:
            _target(spec.label, spec.source, spec.imports, "test" if spec.test else "exe")
    _target("gperftools_test", "tests/gperftools_test.zig", ["grpc_lite_gperftools"], "test", tags = ["manual"])
    _target("gperftools-env-test", "tests/gperftools_env_test.zig", RAW, tags = ["manual"])
