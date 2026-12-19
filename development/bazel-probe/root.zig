const c = @import("cares");

pub fn threadsEnabled() bool {
    return c.ares_threadsafety() == c.ARES_TRUE;
}

pub fn tlsVersion() u32 {
    if (!@import("options").mbedtls) return 0;
    const tls = @import("mbedtls");
    return tls.mbedtls_version_get_number();
}
