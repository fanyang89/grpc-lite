"""The package-owned module graph, in dependency order."""

load(":recipe.bzl", "GRPC_NATIVE", "SOURCES")

def _hashes(ctx):
    out = ctx.actions.declare_file("pins.txt")
    ctx.actions.write(out, "".join([name + " " + lib.zig_hash + "\n" for name, lib in SOURCES.items()]))
    return [DefaultInfo(files = depset([out]))]

source_hashes = rule(implementation = _hashes)

VERSION = "0.8.0"
LINKS = ["dl", "rt"]
MODULES = {
    "grpc_lite": ("src/root.zig", ["xev", "nanozlog", "grpc_lite_options"] + [key + "_bindings" for key in GRPC_NATIVE], False),
    "grpc_lite_async": ("src/async_client.zig", ["grpc_lite"], False),
    "grpc_lite_protobuf": ("src/protobuf_adapter.zig", ["grpc_lite", "protobuf"], True),
    "grpc_lite_protobuf_async": ("src/protobuf_async_client.zig", ["grpc_lite", "grpc_lite_async", "grpc_lite_protobuf"], True),
}

OPTIONS = """
pub const io_uring: enum { auto, true, false } = .auto;
pub const version = "%s";
pub const tls = false;
pub const mbedtls = false;
pub const sanitize_thread = false;
""" % VERSION

def _module(name, path, imports = []):
    return " ".join(["--dep " + dep for dep in imports] + ["-M%s=%s" % (name, path)])

def _extract(name):
    return "mkdir {0} && tar xzf $(location {0}.tar.gz) -C {0} --strip-components=1".format(name)

def codegen():
    native.genrule(
        name = "echo_codegen",
        srcs = ["protobuf.tar.gz", "proto/echo.proto"],
        outs = ["demo.pb.zig"],
        cmd = """
            export ZIG_GLOBAL_CACHE_DIR=$$PWD/cache
            %s
            zig build-exe --dep protobuf -Mroot=protobuf/bootstrapped-generator/main.zig \
                -Mprotobuf=protobuf/src/protobuf.zig -femit-bin=plugin
            protoc --plugin=protoc-gen-zig=$$PWD/plugin --zig_out=$(@D) -Iproto proto/echo.proto
            zig fmt $@
        """ % _extract("protobuf"),
    )

def grpc_consumer(name, typed):
    packages = ["nanozlog", "zeit"]
    inputs = native.glob(["src/**", "vendor/libxev/src/**"])
    links = ["-lc"] + ["-l" + lib for lib in LINKS]
    main = "examples/zio_typed.zig" if typed else "tests/consumer/raw/src/main.zig"
    imports = ["grpc_lite", "grpc_lite_async"]
    if typed:
        packages.extend(["protobuf", "zio"])
        inputs.extend(["demo.pb.zig", "zio_options.zig"])
        imports.extend(["grpc_lite_protobuf_async", "demo_proto", "zio"])
    else:
        imports.append("consumer_options")
    modules = [_module("root", main, imports)]
    for key, (path, deps, optional) in MODULES.items():
        if typed or not optional:
            modules.append(_module(key, path, deps))
    for key, lib in GRPC_NATIVE.items():
        inputs.extend([key + ".zig", key + ".a"])
        links.append("$(location %s.a)" % key)
        links.extend(["-l" + s for s in lib.links])
        modules.append(_module(key + "_bindings", "$(location %s.zig)" % key))
    modules.extend([
        _module("grpc_lite_options", "options.zig"),
        _module("xev", "vendor/libxev/src/main.zig", ["xev_options"]),
        _module("xev_options", "xev_options.zig"),
        _module("nanozlog", "nanozlog/src/root.zig", ["zeit"]),
        _module("zeit", "zeit/src/zeit.zig"),
    ])
    if typed:
        modules.extend([
            _module("protobuf", "protobuf/src/protobuf.zig"),
            _module("demo_proto", "$(location demo.pb.zig)", ["protobuf"]),
            _module("zio", "zio/src/zio.zig", ["zio_build_options"]),
            _module("zio_build_options", "zio_options.zig"),
        ])
    else:
        modules.append(_module("consumer_options", "consumer_options.zig"))
    native.genrule(
        name = name,
        srcs = inputs + [main] + [pkg + ".tar.gz" for pkg in packages],
        outs = [name + ".bin"],
        cmd = """
            export ZIG_GLOBAL_CACHE_DIR=$$PWD/cache
            {extract}
            echo 'pub const io_uring = true;' > xev_options.zig
            echo 'pub const tls = false;' > consumer_options.zig
            echo '{options}' > options.zig
            zig build-exe {links} {modules} -femit-bin=$@
        """.format(
            extract = "\n".join([_extract(pkg) for pkg in packages]),
            options = OPTIONS,
            links = " ".join(links),
            modules = " ".join(modules),
        ),
    )
