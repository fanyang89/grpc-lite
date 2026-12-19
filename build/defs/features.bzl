"""Configuration shared across target rules."""

load("@grpc_tools//:tools.bzl", "ARCH")

SYSTEM_LINKS = ["pthread", "dl", "rt"]
OPTIMIZATIONS = {
    "Debug": ("debug", "Debug"),
    "ReleaseSafe": ("safe", "RelWithDebInfo"),
    "ReleaseFast": ("fast", "Release"),
    "ReleaseSmall": ("small", "Release"),
}
IO_MODES = ["auto", "true", "false"]
TLS_BACKENDS = ["openssl", "mbedtls"]
CONFLICTS = [
    ("tsan", "ubsan", "ThreadSanitizer and UndefinedBehaviorSanitizer are mutually exclusive"),
    ("tsan", "tcmalloc", "tcmalloc is incompatible with ThreadSanitizer"),
]

def _choice(ctx, key, default, choices):
    value = ctx.var.get(key, default)
    if value not in choices:
        fail("invalid %s=%s; expected one of %s" % (key, value, choices))
    return value

def _bool(ctx, key, default = False):
    return _choice(ctx, key, "true" if default else "false", ["true", "false"]) == "true"

def configuration(ctx):
    profile = _bool(ctx, "gperftools")
    malloc = _bool(ctx, "tcmalloc", profile)
    tsan = _bool(ctx, "tsan")
    ubsan = _bool(ctx, "ubsan")
    tls = _choice(ctx, "tls", "none", ["none"] + TLS_BACKENDS)
    # TLS sanitizer jobs use the native ABI, including the host glibc
    # required by system libssl. Only the cleartext TSan job pins GNU.
    portable = _bool(ctx, "portable_glibc") or (tsan and tls == "none")
    if portable and tls == "openssl":
        fail("System OpenSSL requires a native target")
    enabled = {"tsan": tsan, "ubsan": ubsan, "tcmalloc": malloc}
    for left, right, message in CONFLICTS:
        if enabled[left] and enabled[right]:
            fail(message)
    return struct(
        arch = ARCH,
        target = ARCH + "-linux-gnu" if portable else "native",
        optimize = _choice(ctx, "optimize", "Debug", OPTIMIZATIONS.keys()),
        tls = tls,
        io_uring = _choice(ctx, "io_uring", IO_MODES[0], IO_MODES),
        tsan = tsan,
        ubsan = ubsan,
        gperftools = profile,
        tcmalloc = malloc,
    )

def feature_settings():
    for key, value in [("tls", "mbedtls"), ("tls", "openssl"), ("gperftools", "true"), ("tcmalloc", "true")]:
        native.config_setting(name = key + "_" + value, define_values = {key: value})
    native.config_setting(name = "profile_malloc", define_values = {"gperftools": "true", "tcmalloc": "true"})

def native_inputs():
    return [":cares", ":nghttp2", ":cpucycles"] + select({
        ":tls_mbedtls": [":mbedtls"],
        ":tls_openssl": [":openssl"],
        "//conditions:default": [],
    }) + select({
        ":gperftools_true": [":gperftools"],
        ":tcmalloc_true": [":gperftools"],
        ":profile_malloc": [":gperftools"],
        "//conditions:default": [],
    })
