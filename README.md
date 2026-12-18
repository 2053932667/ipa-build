# 无线 ADB 管理器 · iOS 版（1.3.0）

对标 Android 版 `com.wirelessadb.manager`（Wireless_ADB_Manager_V1.3_Test.apk）的 iOS 复刻实现：原生 ADB 协议栈 + shell v2 + sync 推送 + 安装流水线 + EZ-60 车机安装限制。

## 功能对照

| Android 版功能 | iOS 版实现 | 说明 |
| --- | --- | --- |
| 无线 ADB 连接 | ✅ `SocketChannel` + `AdbConnection` | 裸 TCP，端口默认 5555 |
| 首次授权（AUTH） | ✅ `RsaAuth.swift` | RSA-2048 + PKCS#1 v1.5 SHA1，公钥按 `android_pubkey` 524 字节格式编码 |
| 主机公钥固定 | ✅ Keychain 保存私钥，设备侧「一律允许」后长期有效 | 重置密钥入口在设置页 |
| shell 交互 / 命令 | ✅ shell v2（`shell,v2,TERM=dumb,pty:`） | 全屏终端 + 命令页 |
| 车机 shell 密码自动应答 | ✅ `RemoteShell` | 识别 `please input verify password:` → 提交密码 → 等 `verify success!` |
| 安装流水线 | ✅ `AdbClient.install` | 推送 `/data/local/tmp/install_tmp.apk` → 大小 + SHA-256 校验 → 限制检查 → `pm install -r -t` → 清理 |
| EZ-60 安装限制 | ✅ `getprop/setprop vecentek.model` | `1` = 允许安装，`0` = 受限；写入后回读校验 |
| 密码/IP/端口脱敏 | ✅ `Redaction` | 日志中替换为 `•••` / `[address]` / `[port]` |
| 前台服务保活 | ⚠️ 会话制 | iOS 无前台服务，退到后台约 30 秒（`beginBackgroundTask`），回前台自动重连 |
| 配对码配对（Android 11+ 无线调试） | ✅ `AdbPairing.swift` | 内置 TLS 1.3 + SPAKE2 + AES-128-GCM，App 内直接配对 |

### 与 Android 版的两处刻意差异

1. **`pm install -r -t`**：Android 版原实现漏了 `-r`（覆盖安装）和 `-t`（testOnly 包），直接装已存在的包必然 `INSTALL_FAILED_ALREADY_EXISTS`。iOS 版补上了这两个参数。
2. **命令复用同一条已认证会话**：车机每个新 shell 流都会再要一次密码，所以所有命令（含 `pm install`）都走登录后的 PTY 会话，用 `echo marker$?` 取退出码，而不是每条命令新开一个流。

## 配对码配对是怎么做出来的

Android 11+ 的「无线调试 → 使用配对码配对」是：TLS 1.3 握手（双方自签证书）→ `SSL_export_keying_material("adb-label\0", 64)` → 把这 64 字节拼在 6 位配对码后面当 SPAKE2 密码 → 用 SPAKE2 派生的密钥开 AES-128-GCM 通道交换 PeerInfo（内含本机 RSA 公钥）。

iOS 的 `Network.framework` / `SecureTransport` 没有公开 TLS 1.3 的 `export_keying_material`，所以本工程**自带了一套纯 Swift 实现**：

| 组件 | 文件 | 验证方式 |
| --- | --- | --- |
| TLS 1.3 客户端（含客户端证书、EKM） | `Core/Tls13.swift` | 与 BoringSSL 服务端握手成功，EKM 逐字节一致 |
| X25519 | `Crypto/X25519.swift` | RFC 7748 测试向量 |
| SPAKE2（Ed25519 群，BoringSSL 同构） | `Crypto/Spake2.swift` + `Crypto/Ed25519.swift` | 与 BoringSSL `SPAKE2_*` 的 Alice/Bob 消息、DH、64 字节密钥全一致 |
| SHA-256 / SHA-512 / HMAC / HKDF | `Crypto/Hash.swift`、`Crypto/Sha512.swift` | NIST 向量 |
| AES-128-GCM | `Crypto/AesGcm.swift` | NIST 向量（含 GCM 的 J0 计数器） |
| 配对协议本体 | `Core/AdbPairing.swift` | 对 BoringSSL 模拟 adbd 跑通：SPAKE2 → PeerInfo 双向加解密 |
| 自签证书 + 原始 RSA 签名 | `Crypto/RsaTls.swift`、`Core/AdbTlsCredentials.swift` | 证书被 BoringSSL 校验通过，签名走 Keychain 里的同一把 ADB 密钥 |

配对流程（与 `packages/modules/adb` 一致）：

1. 连配对端口，TLS 1.3 握手，客户端证书用本机 ADB RSA 密钥自签；
2. 导出 64 字节 EKM，密码 = 6 位配对码 ‖ EKM；
3. 交换 SPAKE2 消息（`adb pair client` / `adb pair server`，名字含结尾 NUL）；
4. 派生 AES-128-GCM 密钥（HKDF-SHA256，info = `adb pairing_auth aes-128-gcm key`），nonce = 12 字节、前 8 字节为小端序号；
5. 互相发送 8196 字节 PeerInfo（`type` + 8192 数据），本机发的是自己的 524 字节 `android_pubkey`，设备把它写进 `adb_keys`；
6. 之后用同一个密钥连「IP 和端口」，走 TLS 通道（连接页的「TLS 通道」开关，默认开）。

## 编译（ipa.nohao.online）

站点要求上传的 zip 里含 `.xcodeproj` 或 `.xcworkspace`，本工程已内置 `WirelessADB.xcodeproj` 与共享 scheme：

1. 上传 `WirelessADB-iOS.zip`；
2. 工程目录填 `.`（zip 根目录就是工程目录）；
3. Scheme 填 `WirelessADB`；
4. Configuration 选 `Release`。

工程已设置 `CODE_SIGNING_ALLOWED = NO`，产出未签名 IPA，用全能签等工具自签安装。

> 想本地验证：`open WirelessADB.xcodeproj`，选真机直接 Run（Xcode 15+，iOS 16+）。工程文件由 `tools/make_project.py` 生成，改动源码后无需重新生成。

## EZ-60 使用步骤

1. 车机进入工程模式，打开 adb 网络调试（通常端口 5555），记下 IP；
2. App「连接」页填 IP、端口、shell 验证密码；
3. 首次连接车机会弹「允许 USB 调试」，勾选「一律允许」；
4. 连接成功后进「设置」打开 **EZ-60 模式**；
5. 「连接」页会显示安装限制状态 → 点「解除限制」（`setprop vecentek.model 1`）；
6. 「安装」页选 APK → 开始安装。

`setprop` 是运行时属性，车机重启后大概率复位，重连后点一次「解除限制」即可。

## 目录

```
Sources/App/       AppModel（状态机）、App 入口
Sources/Core/      ADB 协议、socket、握手、shell、sync、RSA 认证、安装流水线
Sources/Support/   日志脱敏、设置、Keychain
Sources/UI/        SwiftUI 四页签 + 终端
tools/             工程文件生成脚本
```
