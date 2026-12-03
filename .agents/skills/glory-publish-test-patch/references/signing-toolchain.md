# 本机打包工具与签名材料

以下路径均位于发布用 Mac。两条仓库入口负责构建、读取签名配置和验包。新会话命中本机同一份配置即可使用现有身份。

| 用途 | 位置与核验信息 |
| --- | --- |
| 源码 | `/Volumes/repository/github/GLory/GLory-v1.0`，上游 `git@github.com:stechjie/GLory-v1.0.git` 的 `main` |
| 资源 | `./tools/sync_res.sh` 使用本机 `.glory-tools/venv` 并下载到 `res/assets`。源 Drive 文件夹 ID 由 `tools/glory_sync.py` 的 `FOLDER_ID` 维护。当前正本 ID 是 `19WnebPCTVXxxjY6pfJjsrAVyVJ0P9mXl`。普通资源同步无需账号密码。 |
| Godot | `/Volumes/repository/github/GLory/glory-ios-dev/tools/godot/Godot.app/Contents/MacOS/Godot`，核对项目声明、实际版本和 DTLS 构建。两端入口都接受 `--godot` 和 `--templates`。 |
| iOS 工具链 | 本机 Xcode 与 iPhoneOS SDK，通过 `xcrun` 查实际版本。模板优先看 `build/ios-audio-templates/<Godot版本>` 和 `~/Library/Application Support/Godot/export_templates/<Godot版本>`，以构建预检找到并验证的 `ios.zip` 为准。 |
| App Store 签名 | Team ID `D5ANXXK2R2`，Bundle ID `com.superforge.glory`，Xcode scheme `GloryIOS`。描述文件 `ios-signing-20260913/ios_distribution/20261114-apple-signin/Glory_AppStore_2026.mobileprovision`，从工作区根解析。预检用 macOS `security cms` 解码并核对 Team、App Store 类型、Apple Sign In、有效期与分发证书。 |
| iOS 私钥 | 本机 `~/Library/Keychains/glory-ios-D5ANXXK2R2.keychain-db`，预期匹配的 iPhone Distribution 身份为 `KOH CHEE HUI (D5ANXXK2R2)`。构建入口直接从 `~/Library/Application Support/Glory-iOS/signing/keychain-password` 读取解锁信息。证书具体 SHA-1 以描述文件与钥匙串交集为准。 |
| Android 工具链 | JDK 17，已用 `/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home`；Android SDK 曾使用 `/opt/homebrew/share/android-commandlinetools`，从入口预检确认 SDK 和 Build Tools。SDK 需有 `aapt2`、`apksigner`、`zipalign`。Godot Android 模板在 `~/Library/Application Support/Godot/export_templates/<Godot版本>`。 |
| APK 发布签名 | `build/aab/.signing/glory-release.keystore` 从工作区根解析。入口按 `tools/glory_aab_build.py` 的 `signing_password()` 优先读取已配置的 `GLORY_KEYSTORE_PASSWORD`，否则从本机钥匙串的账户 `GLory` / 服务 `com.glory.android.release` 取密码。可用的 `GLORY_KEY_PASSWORD` 由入口继承。 |
| GUI | 已安装的桌面插件 `computer-use@openai-bundled`，工具 `mcp__node_repl.js`，模块 `@oai/sky`。Chrome `com.google.Chrome`，Transporter `com.apple.TransporterApp`。上传使用桌面 GUI。 |

测试构建必须按主流程显式传 `--server-environment test`、本次营销版本、构建号和独立 patch config。两个入口都用精简 Release，iOS 上传 TestFlight 用 `--method app-store`。预检通过后，若签名失败，先区分描述文件解析、证书配对、钥匙串解锁、APK keystore 密码和实际签名失败。使用原构建入口管理密钥。此前已确认有效的发布身份应继续使用。机密文件留在本机受保护路径，由工具在需要时读取。应用登录、代码签名和 SSH 使用各自独立的授权来源。
