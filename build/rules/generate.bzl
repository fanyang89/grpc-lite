"""Source trees, execution-platform protobuf plugin and schema generation."""

load("//:build/defs/sources.bzl", "SOURCES")
load("//:build/rules/tools.bzl", "TOOLS", "action_env")

def _tree(ctx):
    tree = ctx.actions.declare_directory(ctx.label.name + ".src")
    ctx.actions.run(
        executable = ctx.executable._driver,
        arguments = ["unpack", tree.path, ctx.file.source.path, ctx.attr.digest, ctx.file._maker.path],
        inputs = [ctx.file.source, ctx.file._maker],
        outputs = [tree],
        env = action_env(ctx),
        mnemonic = "ZigPackage",
    )
    return [DefaultInfo(files = depset([tree]))]

_DRIVER = attr.label(default = "//:build/rules/generate.sh", executable = True, allow_files = True, cfg = "exec")

_unpack = rule(
    implementation = _tree,
    attrs = dict(TOOLS, _driver = _DRIVER, source = attr.label(allow_single_file = True), digest = attr.string(),
                 _maker = attr.label(default = "//:zig_maker", allow_single_file = True, cfg = "exec")),
)

def _generate(ctx):
    args = ctx.actions.args()
    if ctx.attr.kind == "plugin":
        out = ctx.actions.declare_file("protoc-gen-zig")
        args.add_all(["plugin", out.path, ctx.file.source.path])
        inputs = [ctx.file.source]
        tools = []
    else:
        out = ctx.actions.declare_file("demo.pb.zig" if ctx.attr.kind == "echo" else "grpc/testing.pb.zig")
        args.add_all([ctx.attr.kind, out.path, ctx.file.source.path, ctx.executable.plugin.path])
        inputs = [ctx.file.source]
        tools = [ctx.executable.plugin]
    ctx.actions.run(
        executable = ctx.executable._driver,
        arguments = [args],
        inputs = inputs,
        tools = tools,
        outputs = [out],
        env = action_env(ctx),
        mnemonic = "ZigProtobuf",
    )
    return [DefaultInfo(files = depset([out]), executable = out if ctx.attr.kind == "plugin" else None)]

_plugin = rule(
    implementation = _generate,
    executable = True,
    attrs = dict(TOOLS, _driver = _DRIVER, source = attr.label(allow_single_file = True), kind = attr.string(default = "plugin")),
)

_generate_proto = rule(
    implementation = _generate,
    attrs = dict(
        TOOLS,
        _driver = _DRIVER,
        source = attr.label(allow_single_file = True),
        plugin = attr.label(executable = True, cfg = "exec"),
        kind = attr.string(values = ["echo", "interop"]),
    ),
)

def generators():
    for name in ["nanozlog", "zeit", "protobuf", "zio", "grpc_proto"]:
        _unpack(
            name = name + "_tree",
            source = "@%s_src//:source.tar.gz" % name,
            digest = SOURCES[name].zig_hash,
        )
    _plugin(name = "protoc_gen_zig", source = ":protobuf_tree")
    _generate_proto(name = "demo_proto", source = "proto/echo.proto", kind = "echo", plugin = ":protoc_gen_zig")
    _generate_proto(name = "grpc_testing", source = ":grpc_proto_tree", kind = "interop", plugin = ":protoc_gen_zig")
