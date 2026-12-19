"""Local toolchain environment; no developer shell flags are inherited."""

load("@grpc_tools//:tools.bzl", "TOOLS_PATH", "VERSIONS")
load("@grpc_tools//:openssl.bzl", "OPENSSL")

TOOLS = {}

def openssl_flags():
    if not all([OPENSSL.get(key) for key in ["lib", "include", "version"]]):
        fail("OpenSSL requires a libssl pkg-config installation")
    lib = OPENSSL["lib"]
    return ["-L" + lib, "-rpath", lib, "-lssl", "-lcrypto"]

def action_env(ctx):
    env = {
        "PATH": TOOLS_PATH,
        "LC_ALL": "C",
        "GRPC_TOOL_VERSIONS": json.encode(VERSIONS),
        "ZIG_GLOBAL_CACHE_DIR": ".zig-global-" + ctx.label.name,
        "ZIG_LOCAL_CACHE_DIR": ".zig-local-" + ctx.label.name,
    }
    if ctx.label.name == "openssl":
        openssl_flags()
        env["GRPC_OPENSSL_INCLUDE"] = OPENSSL["include"]
        env["GRPC_OPENSSL_VERSION"] = OPENSSL["version"]
    return env
