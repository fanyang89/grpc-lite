---
title: TLS 与 mTLS
description: 为原生 Zig 构建启用 TLS 1.2+、强制 ALPN h2 与双向 mTLS 认证，并选择 OpenSSL 或 mbedTLS 后端。
---

# TLS 与 mTLS

原生 Zig 构建支持可选的 **TLS 1.2+**、强制 **`h2` ALPN** 协商以及显式 PEM 凭据配置。TLS 默认关闭，纯明文构建不会探测或链接任何 TLS 库。

> **适用范围：** TLS 与 mTLS 仅支持**原生 Zig 构建**；C / C++ API 与转译 C 发布包目前仅支持明文传输。

## 1. 构建期启用 TLS

可通过命令行参数或包依赖选项启用 TLS（默认后端为系统 OpenSSL，也可切换为固定版本 mbedTLS `3.6.6`）：

```bash
zig build                               # 纯明文（默认）
zig build -Dtls=true                    # 启用 TLS，使用系统 OpenSSL（默认后端）
zig build -Dtls-backend=mbedtls         # 启用 TLS，使用固定版本 mbedTLS 3.6.6
```

在应用自己的 `build.zig` 中接入依赖时，传入 `.tls = true`（或 `.@"tls-backend" = "mbedtls"`）：

```zig
const grpc = b.dependency("grpc_lite", .{
    .target = target,
    .optimize = optimize,
    .protobuf = true,
    .tls = true,
});
```

只要选定了 TLS 后端，除非显式传入 `.tls = false`，否则都会启用 TLS。

## 2. 配置客户端 TLS

创建 `Channel` 时必须显式传入可信的 PEM 根证书（客户端**不会**搜索操作系统自带的根证书库；连接主机名时请配合 [Runtime](channels-and-unary.zh.md#runtime-与-channel) 使用）：

```zig
var channel = try grpc.Channel.init(allocator, "api.example.com:443", .{
    .runtime = &runtime,
    .tls = .{ .ca_certificates_pem = ca_pem },
});
defer channel.deinit();
```

## 3. 配置双向认证（mTLS）

在 mTLS 场景下，服务端与客户端互相校验证书链。客户端提供匹配叶子证书的未加密 PEM 私钥：

```zig
var channel = try grpc.Channel.init(allocator, "api.example.com:443", .{
    .runtime = &runtime,
    .tls = .{
        .ca_certificates_pem = ca_pem,
        .identity = .{
            .certificate_chain_pem = client_cert_pem,
            .private_key_pem = client_key_pem,
        },
    },
});
```

服务端提供 PEM 证书链与未加密 PEM 私钥，并通过 `client_ca_certificates_pem` 开启客户端证书强制校验：

```zig
var server = try grpc.Server.init(allocator, .{
    .tls = .{
        .certificate_chain_pem = server_cert_pem,
        .private_key_pem = server_key_pem,
        .client_ca_certificates_pem = client_ca_pem,
    },
});
```

- 客户端私钥必须与叶子证书匹配，否则 `Channel.init` 返回 `error.CertificateKeyMismatch`。所有 PEM 输入在 `init` 期间解析完毕，之后即可释放。
- `client_ca_certificates_pem` 为 `null`（默认值）时，服务端不请求客户端证书；一旦配置，缺失、过期或不被信任的客户端证书都会导致握手失败。传入空或无效的 CA PEM 会直接使 `Server.init` 失败，不会静默关闭校验。
- 客户端与服务端可以使用各自不同的信任根。
- mTLS 仅完成证书链信任校验；不支持动态证书热轮换，也不提供基于对端身份的逐 RPC 授权。

## 4. TLS 后端与协议约束

- **OpenSSL：** 通过 `pkg-config` 使用目标平台的 OpenSSL 3.5+（3.x 系列）或 4.x；若安装在非标准路径，请设置 `PKG_CONFIG_PATH` 并配置动态链接器加载路径。在 Zig 之外链接 `libgrpc_lite.a` 时，请在归档之后链接 OpenSSL（`pkg-config --libs openssl`，静态库场景使用 `pkg-config --static --libs openssl`），并确保针对生产部署的主版本构建。
- **mbedTLS：** 仅在选中时拉取固定源码（`3.6.6`）并为目标平台静态编入产物，无需系统 OpenSSL 依赖。grpc-lite 本身保持 MIT 协议，分发产物时请一并附带所选 TLS 库的对应许可证与声明（OpenSSL 为 Apache-2.0；mbedTLS 可选 Apache-2.0）。
- **协议与校验规则：** 强制 TLS 1.2 及以上版本与 ALPN `h2`。TLS 1.2 仅允许 ECDHE AEAD 套件，TLS 1.3 使用对应的 AES-GCM 与 ChaCha20-Poly1305 套件。主机名目标执行主机名校验并发送 SNI；IP 字面量目标对照 IP SAN 校验且不发送 SNI。默认握手超时 10 秒。

## 下一步

- 在[一般调用（Unary 与 Channel）](channels-and-unary.zh.md)查看主机名解析与 `Runtime` 生命周期约束。
- 在[兼容性与能力边界](../compatibility.zh.md)查看 TLS 互操作验证范围。
- 在[资源限制](../operations/resource-limits.zh.md)了解 TLS 密文批处理与写高水位行为。
