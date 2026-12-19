"""Native inputs shared by Bazel and the Zig package renderer."""

NATIVE = {
    "cares": struct(
        binding = "cares_bindings",
        header = "#define CARES_STATICLIB 1\n#include <ares.h>\n",
        include = "include",
        generated = ".",  # CMake places ares_build.h in the build root.
        archive = "lib/libcares.a",
    ),
    "nghttp2": struct(
        binding = "nghttp2_bindings",
        header = "#define _FORTIFY_SOURCE 0\n#include <nghttp2/nghttp2.h>\n",
        include = "lib/includes",
        generated = "lib/includes",
        archive = "lib/libnghttp2.a",
    ),
    "cpucycles": struct(
        binding = "cpucycles_bindings",
        header = "#include <cpucycles.h>\n#include <stdio.h>\n",
        include = "cpucycles",
        generated = "",
        archive = "libcpucycles.a",
    ),
    "mbedtls": struct(
        binding = "mbedtls_bindings",
        header = """#define MBEDTLS_USER_CONFIG_FILE "mbedtls_user_config.h"
#include <psa/crypto.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/entropy.h>
#include <mbedtls/error.h>
#include <mbedtls/pk.h>
#include <mbedtls/ssl.h>
#include <mbedtls/x509_crt.h>
""",
        include = "include",
        generated = "",
        archive = "libmbedtls_combined.a",
    ),
    "gperftools": struct(
        binding = "gperftools_bindings",
        header = """#include <gperftools/profiler.h>
#include <gperftools/heap-profiler.h>
#include <gperftools/malloc_extension_c.h>
""",
        include = "src",
        generated = "",
        archive = "libgrpc_lite_gperftools.a",
    ),
}

_FALLBACK = ["default-monotonic", "default-gettimeofday", "default-zero"]

CYCLES = {
    "x86_64": ["amd64-tsc", "amd64-tscasm"] + _FALLBACK,
    "aarch64": ["arm64-vct"] + _FALLBACK,
    "x86": ["x86-tsc", "x86-tscasm"] + _FALLBACK,
    "default": _FALLBACK,
}

CYCLES_FLAGS = ["-std=gnu99", "-D_GNU_SOURCE=1", "-fwrapv", "-fvisibility=hidden"]
