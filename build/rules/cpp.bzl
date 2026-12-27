"""Host C++ service generator and C/C++ SDK tests."""

load("//:build/defs/features.bzl", "OPTIMIZATIONS", "configuration")
load("//:build/defs/targets.bzl", "sdk_tests")
load("//:build/rules/tools.bzl", "TOOLS", "TSAN_ATTRS", "action_env", "openssl_flags", "tsan_compile")

_OPT = {name: "-O" + mode for name, (mode, _) in OPTIMIZATIONS.items()}

_DRIVER = attr.label(default = "//:build/rules/cpp_driver.sh", allow_single_file = True)

def _run(ctx, mnemonic, inputs, output, args):
    ctx.actions.run(
        executable = "/bin/bash",
        arguments = [ctx.file._driver.path] + args,
        inputs = inputs + [ctx.file._driver],
        outputs = [output],
        env = action_env(ctx),
        mnemonic = mnemonic,
        progress_message = "Building %{label}",
    )

def _plugin_impl(ctx):
    cfg = configuration(ctx)
    transpile = ctx.attr.transpile
    binary = ctx.actions.declare_file("protoc-gen-grpc_lite_cpp.c" if transpile else ctx.label.name)
    protobuf = ctx.file.protobuf
    root = ctx.file.root
    args = [
        "plugin-c" if transpile else "plugin",
        protobuf.path,
        "test" if ctx.attr.unit_test else "build-exe",
        root.path,
        _OPT["ReleaseSafe" if transpile else cfg.optimize],
        "-femit-bin=" + binary.path,
    ]
    if transpile:
        args.extend(["-ofmt=c", "-target", cfg.arch + "-linux-gnu"])
    _run(ctx, "GrpcCppPlugin", [protobuf, root] + ctx.files.srcs, binary, args)
    if transpile:
        return [DefaultInfo(files = depset([binary]))]
    return [DefaultInfo(executable = binary)]

_PLUGIN_ATTRS = dict(
    TOOLS,
    _driver = _DRIVER,
    protobuf = attr.label(default = "//:protobuf_tree", allow_single_file = True),
    root = attr.label(allow_single_file = [".zig"], mandatory = True),
    srcs = attr.label_list(allow_files = [".zig"]),
    unit_test = attr.bool(),
    transpile = attr.bool(),
)

_cpp_plugin = rule(implementation = _plugin_impl, attrs = _PLUGIN_ATTRS, executable = True)
_cpp_plugin_c = rule(implementation = _plugin_impl, attrs = _PLUGIN_ATTRS)
_cpp_plugin_test = rule(implementation = _plugin_impl, attrs = _PLUGIN_ATTRS, test = True)

def _generate_impl(ctx):
    output = ctx.actions.declare_directory(ctx.label.name)
    plugin = ctx.executable.plugin
    schema = ctx.file.schema
    _run(ctx, "GrpcCppGenerate", [plugin, schema], output, [
        "generate",
        output.path,
        "--plugin=protoc-gen-grpc_lite_cpp=" + plugin.path,
        "-I" + schema.dirname,
        schema.path,
    ])
    return [DefaultInfo(files = depset([output]))]

_generate = rule(
    implementation = _generate_impl,
    attrs = dict(
        TOOLS,
        _driver = _DRIVER,
        plugin = attr.label(executable = True, cfg = "exec", mandatory = True),
        schema = attr.label(allow_single_file = [".proto"], mandatory = True),
    ),
)

def _sdk_test_impl(ctx):
    cfg = configuration(ctx)
    binary = ctx.actions.declare_file(ctx.label.name)
    src = ctx.file.src
    sdk = ctx.file.sdk
    cpp = src.extension == "cc"
    inputs = [src] + ctx.files.headers
    flags = ["-std=c++17" if cpp else "-std=c11", "-Wall", "-Wextra", "-Werror"]
    args = ["build-exe", _OPT[cfg.optimize], "-femit-bin=" + binary.path, "-Iinclude", "-lc"]
    if cfg.target != "native":
        args.extend(["-target", cfg.target])
    if cpp or (sdk and (cfg.gperftools or cfg.tcmalloc)):
        args.append("-lc++")
    if cfg.ubsan or cfg.tsan or cfg.gperftools or cfg.tcmalloc:
        args.append("-fno-omit-frame-pointer")
    if cfg.ubsan:
        args.append("-fsanitize-c=full")
    if cfg.tsan and sdk:
        args.append("-fsanitize-thread")
    if sdk:
        inputs.append(sdk)
        args.append(sdk.path)
        if cfg.tls == "openssl":
            args.extend(openssl_flags())
        if cfg.gperftools or cfg.tcmalloc:
            args.extend(["-lpthread", "-ldl", "-lrt"])
    sources = [src.path]
    if ctx.file.generated:
        generated = ctx.file.generated
        inputs.append(generated)
        args.extend(["-Itests/codegen", "-I" + generated.path])
        sources.append(generated.path + "/cpp_codegen.grpc.pb.cc")
    args.extend(["-cflags"] + flags + ctx.attr.copts + ["--"] + sources)
    if cfg.tsan and sdk:
        tsan_compile(ctx, args, inputs, binary, "GrpcSdkTestCompile")
    else:
        _run(ctx, "GrpcSdkTestCompile", inputs, binary, ["compile"] + args)
    return [DefaultInfo(executable = binary, runfiles = ctx.runfiles(files = [ctx.file._supp] if cfg.tsan else []))]

_sdk_test = rule(
    implementation = _sdk_test_impl,
    test = True,
    attrs = dict(
        dict(TOOLS, **TSAN_ATTRS),
        _driver = _DRIVER,
        _supp = attr.label(default = "//:tools/tsan.supp", allow_single_file = True),
        src = attr.label(allow_single_file = [".c", ".cc"], mandatory = True),
        headers = attr.label_list(allow_files = True),
        generated = attr.label(allow_single_file = True),
        sdk = attr.label(allow_single_file = True),
        copts = attr.string_list(),
    ),
)

def cpp_targets():
    """Register generator, glue and test targets in the root package."""
    generator = "tools/protoc-gen-grpc-lite-cpp/generator.zig"
    main = "tools/protoc-gen-grpc-lite-cpp/main.zig"
    _cpp_plugin(name = "protoc-gen-grpc_lite_cpp", root = main, srcs = [generator])
    _cpp_plugin_c(name = "plugin_c", root = main, srcs = [generator], transpile = True, tags = ["manual"])
    native.exports_files(
        ["tools/transpile_c.sh", "tools/transpiled_c_target.sh"],
        visibility = ["//dist:__pkg__"],
    )
    _cpp_plugin_test(
        name = "grpc-lite-cpp-plugin-test",
        root = generator,
        unit_test = True,
    )
    _generate(
        name = "gen-grpcpp",
        plugin = ":protoc-gen-grpc_lite_cpp",
        schema = "proto/cpp_codegen.proto",
    )
    headers = native.glob(["include/**"])
    tests = [":grpc-lite-cpp-plugin-test"]
    for spec in sdk_tests():
        _sdk_test(
            name = spec.name,
            src = spec.source,
            headers = headers + (["tests/codegen/cpp_codegen.pb.h"] if spec.generated else []),
            generated = ":gen-grpcpp" if spec.generated else None,
            sdk = None if spec.stub else ":grpc_static",
            copts = spec.copts,
        )
        tests.append(":" + spec.name)
    native.test_suite(name = "cpp_tests", tests = tests)
