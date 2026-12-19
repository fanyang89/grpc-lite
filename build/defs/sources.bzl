"""Release identity and source records shared with the Zig exporter."""

VERSION = "0.8.0"
ZIG_VERSION = "0.17.0"
PACKAGE_PATHS = [
    "build.zig",
    "build.zig.zon",
    "CMakeLists.txt",
    "cmake",
    "docs",
    "include",
    "src",
    "tools",
    "vendor",
    "examples",
    "benchmarks",
    "tests",
    "proto",
    "LICENSE",
    "README.md",
]

def _source(url, sha256, zig_hash, optional = False):
    return struct(url = url, sha256 = sha256, zig_hash = zig_hash, optional = optional)

SOURCES = {
    "zio": _source(
        "https://codeload.github.com/lalinsky/zio/tar.gz/c5716c4698a7a25be4390812804638e9fb37cdd0",
        "9f968086325b44c6daf0909b92d21c8ab9f1303d7158d8a072a14fd466538797",
        "zio-0.19.0-xHbVVAbeLgAuWEhoWtYJBuh7fO9e6_EIUFT-SasjLG-a",
        optional = True,
    ),
    "nghttp2": _source(
        "https://codeload.github.com/nghttp2/nghttp2/tar.gz/68cb6900fde14c77f0cd7add0e094a862960eb99",
        "3f042e5284ad349f837b65dd5be953b34c007a05259119092dbe6ebeaa73d306",
        "N-V-__8AAPOqVwAHvwAVJJjhhX72DyDtjWw--9WUZf3-uKRX",
    ),
    "cares": _source(
        "https://codeload.github.com/c-ares/c-ares/tar.gz/refs/tags/v1.34.8",
        "ddf8be8b179ef6ff656e7413da93cf0f3038c627aca29ce9aae30f66e5b32bc1",
        "N-V-__8AAC2bMACCSbPXjtm12IrwNq-6EO8zPfR2QQy9a53e",
    ),
    "cpucycles": _source(
        "https://github.com/fanyang89/libcpucycles-mirror/releases/download/v20260625/libcpucycles-20260625.tar.gz",
        "74a815bfb5ab645e5d07617125824c946ce5039db139e5233467d1ff33f69afa",
        "N-V-__8AAHSUBAA_Vn8NXM2L9F21QFvrTIxbH9yvxs5cO-lY",
    ),
    "nanozlog": _source(
        "https://codeload.github.com/wyzdwdz/nanozlog/tar.gz/a1ad3d52aec355c2dba7568fe18ec440937d4f81",
        "425ec301b2179b57160e6b8eafa419b6bb4fcb242df87833b7d18334be7f384f",
        "nanozlog-0.1.0-5UtdH6f6AAACQMkivAT4xIQtfBDFG3JACCJRpnY5Up3P",
    ),
    "mbedtls": _source(
        "https://codeload.github.com/Mbed-TLS/mbedtls/tar.gz/refs/tags/mbedtls-3.6.6",
        "de654c64688d0f6c71caf7336010e1fb54070e6e3d1df3999ee432ab59d0dbde",
        "N-V-__8AAI1FmQLj92go7nR7_J6kwr-7uYyuitngGqydvWkd",
        optional = True,
    ),
    "protobuf": _source(
        "https://codeload.github.com/Arwalk/zig-protobuf/tar.gz/a36ed68d0d51af1eb4d47eb0f4028e6b441b940d",
        "e643b2361ac72cef3403b47654d80ad0094e5e8429b8e711afca45d985c73b03",
        "protobuf-7.0.0-0e82al-1OwB-a14lthOvuxSCVQqumBPiIXN2vB2e1dQG",
        optional = True,
    ),
    "grpc_proto": _source(
        "https://codeload.github.com/grpc/grpc-proto/tar.gz/99135b19189588fcc787acb84cff27991787473d",
        "342edc01f146056f106dc21d54c85c1ee181710b3fe4e14fd7f55c1c62eab615",
        "N-V-__8AAMvUAgBnxziu_Kuqr4AuJ00Vke6R0R-Rc1A26DRX",
        optional = True,
    ),
    "gperftools": _source(
        "https://codeload.github.com/fanyang89/gperftools/tar.gz/1a01cd2cf8f7000845d343fa8e0bbac70378858b",
        "38e246beb4058f35a7d2711705a3ed7428bae2e74a9e47e8c67997a5a38ac144",
        "N-V-__8AAGKVkABvsDVHhSU8seHKvtJ8Q23b9Y0OMiFVWt-y",
        optional = True,
    ),
    # Transitive through nanozlog. Only Bazel needs a direct mapping.
    "zeit": _source(
        "https://codeload.github.com/rockorager/zeit/tar.gz/refs/tags/v0.10.0",
        "ea7ab315f6f3e261c130ce17a578fb538dc9005a4d76097cd0fe6d24c12f4a60",
        "zeit-0.10.0-5I6bkxS-AgAaI3lI3RsXsWnPw7sMCqJKoFnSB8_QRAoo",
    ),
}
