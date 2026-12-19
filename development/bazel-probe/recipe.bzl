"""Inputs shared by Bazel actions and the Zig package renderer."""

CARES = struct(
    url = "https://codeload.github.com/c-ares/c-ares/tar.gz/refs/tags/v1.34.8",
    sha256 = "ddf8be8b179ef6ff656e7413da93cf0f3038c627aca29ce9aae30f66e5b32bc1",
    zig_hash = "N-V-__8AAC2bMACCSbPXjtm12IrwNq-6EO8zPfR2QQy9a53e",
    optional = False,
    args = [
        "cmake",
        "-DCARES_THREADS=ON",
        "-DCARES_STATIC=ON",
        "-DCARES_SHARED=OFF",
        "-DCARES_INSTALL=OFF",
        "-DCARES_BUILD_TESTS=OFF",
        "-DCARES_BUILD_CONTAINER_TESTS=OFF",
        "-DCARES_BUILD_TOOLS=OFF",
        "-DCMAKE_INSTALL_LIBDIR=lib",
    ],
    header = "#define CARES_STATICLIB 1\n#include <ares.h>\n",
    archive = "lib/libcares.a",
    include = "include",
    generated = ".",
    links = ["pthread"],
)

MBEDTLS = struct(
    url = "https://codeload.github.com/Mbed-TLS/mbedtls/tar.gz/refs/tags/mbedtls-3.6.6",
    sha256 = "de654c64688d0f6c71caf7336010e1fb54070e6e3d1df3999ee432ab59d0dbde",
    zig_hash = "N-V-__8AAI1FmQLj92go7nR7_J6kwr-7uYyuitngGqydvWkd",
    optional = True,
    args = ["make", "library", "libmbedcrypto.a"],
    header = "#include <mbedtls/version.h>\n",
    archive = "source/library/libmbedcrypto.a",
    include = "include",
    generated = "",
    links = [],
)

LIBRARIES = {"cares": CARES, "mbedtls": MBEDTLS}

GRPC_NATIVE = {
    "cares": CARES,
    "nghttp2": struct(
        url = "https://codeload.github.com/nghttp2/nghttp2/tar.gz/68cb6900fde14c77f0cd7add0e094a862960eb99",
        sha256 = "3f042e5284ad349f837b65dd5be953b34c007a05259119092dbe6ebeaa73d306",
        zig_hash = "N-V-__8AAPOqVwAHvwAVJJjhhX72DyDtjWw--9WUZf3-uKRX",
        optional = False,
        args = [
            "cmake",
            "-DENABLE_LIB_ONLY=ON",
            "-DENABLE_APP=OFF",
            "-DENABLE_EXAMPLES=OFF",
            "-DENABLE_HPACK_TOOLS=OFF",
            "-DENABLE_DOC=OFF",
            "-DBUILD_TESTING=OFF",
            "-DBUILD_STATIC_LIBS=ON",
            "-DBUILD_SHARED_LIBS=OFF",
        ],
        header = "#define _FORTIFY_SOURCE 0\n#include <nghttp2/nghttp2.h>\n",
        archive = "lib/libnghttp2.a",
        include = "lib/includes",
        generated = "lib/includes",
        links = [],
    ),
    "cpucycles": struct(
        url = "https://github.com/fanyang89/libcpucycles-mirror/releases/download/v20260625/libcpucycles-20260625.tar.gz",
        sha256 = "74a815bfb5ab645e5d07617125824c946ce5039db139e5233467d1ff33f69afa",
        zig_hash = "N-V-__8AAHSUBAA_Vn8NXM2L9F21QFvrTIxbH9yvxs5cO-lY",
        optional = False,
        args = ["cpucycles", "amd64-tsc", "amd64-tscasm", "default-monotonic", "default-gettimeofday", "default-zero"],
        header = "#include <cpucycles.h>\n#include <stdio.h>\n",
        archive = "libcpucycles.a",
        include = "cpucycles",
        generated = "",
        links = [],
    ),
}

ZIG_SOURCES = {
    "nanozlog": struct(
        url = "https://codeload.github.com/wyzdwdz/nanozlog/tar.gz/a1ad3d52aec355c2dba7568fe18ec440937d4f81",
        sha256 = "425ec301b2179b57160e6b8eafa419b6bb4fcb242df87833b7d18334be7f384f",
        zig_hash = "nanozlog-0.1.0-5UtdH6f6AAACQMkivAT4xIQtfBDFG3JACCJRpnY5Up3P",
        optional = False,
    ),
    "zeit": struct(
        url = "https://codeload.github.com/rockorager/zeit/tar.gz/refs/tags/v0.10.0",
        sha256 = "ea7ab315f6f3e261c130ce17a578fb538dc9005a4d76097cd0fe6d24c12f4a60",
        zig_hash = "zeit-0.10.0-5I6bkxS-AgAaI3lI3RsXsWnPw7sMCqJKoFnSB8_QRAoo",
        optional = False,
    ),
    "protobuf": struct(
        url = "https://codeload.github.com/Arwalk/zig-protobuf/tar.gz/a36ed68d0d51af1eb4d47eb0f4028e6b441b940d",
        sha256 = "e643b2361ac72cef3403b47654d80ad0094e5e8429b8e711afca45d985c73b03",
        zig_hash = "protobuf-7.0.0-0e82al-1OwB-a14lthOvuxSCVQqumBPiIXN2vB2e1dQG",
        optional = True,
    ),
    "zio": struct(
        url = "https://codeload.github.com/lalinsky/zio/tar.gz/c5716c4698a7a25be4390812804638e9fb37cdd0",
        sha256 = "9f968086325b44c6daf0909b92d21c8ab9f1303d7158d8a072a14fd466538797",
        zig_hash = "zio-0.19.0-xHbVVAbeLgAuWEhoWtYJBuh7fO9e6_EIUFT-SasjLG-a",
        optional = True,
    ),
}

SOURCES = LIBRARIES | GRPC_NATIVE | ZIG_SOURCES
