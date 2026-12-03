# 新会话接力与本机发布实例

按主流程使用当前仓库和发布目录。此页把已验证的操作留在 Skill 内，回读旧会话或旧发布目录只是排查时的备选。

## 每次从哪些地方取真实值

| 输入 | 读取位置 |
| --- | --- |
| 本次提交与协议 | 本机 `git -C GLory-v1.0 fetch origin main` 后固定 `origin/main` 的完整 Git SHA。用 `scripts/multiplayer/NetworkConfig.gd` 的 `NETWORK_PROTOCOL_VERSION`，数值版本读 `data/balance/final_status.json`。 |
| 当前服务器 | SSH 查 `systemctl show glory-server -p MainPID -p ExecStart`，从生效命令提取 `--path`。同时确认 GCP 项目、账号进程工作目录、Supabase 项目和 /health。 |
| iOS 构建号 | ASC 的「构建版本上传」与 iOS 构建列表，以及本机 `build/ios-auto-work/build-number.json` 的 `last_build_number`。本机 ad-hoc 与 App Store 构建共用编号记录，失败构建也可能占号。 |
| Android 构建号 | 当前 `/beta/config.json`、Drive 文件与本机近期 APK 以 aapt2 核对 `versionCode`。 |
| 有效补丁 | 先用 Skill 的 `patch_admission.py inspect` 记录真实活跃补丁、部署 ID 和热修世代。更新服务后再查一次。 |
| 交付文件 | 以本次 `ipa-result.json`、`apk-result.json` 的绝对路径和 SHA-256 为准。 |
| 下载页面 | `/beta/config.json` 读取正在服务的版本。二维码图片固定指向 `/beta/`。 |

## 发布证据和接续顺序

在本次外层 `build/release-test-<上海日期时间>-<短提交>/` 留下 Git SHA、资源同步结果、服务器 bundle 的 `build.json` 与 manifest、账号 schema/健康、战斗服切换和公网探测。保存每端构建结果、精简清单、归档基线、补丁检查和实际包首启证据。保存 ASC 构建 UUID、两组的独立回读、外部邀请、Drive 文件 ID 与完成状态、Android 下载哈希和扫码页公开配置。文件名可延用上述步骤给出的名称。

新会话接续同一批发布时，先从本机结果与现场回读判断状态。若 IPA 在 ASC 已处理，继续分组。若测试组已显示「正在测试」，回读其公开邀请。若 Drive 已有同一文件，核对大小、文件 ID、所属目录与上传回执后继续。前置步骤仍完成时直接连接上一步证据。线上出现不同构建或不同 Git 提交时，先确认是哪一批发布，避免旧任务覆盖新发布。

## 2026-11-22 本机已完成的实例

- 源码为 `e5ba39af10d5d7304e2df74d77b8917be0624cdf`，协议 48。同步报告核对 4,270 个云端文件并下载了 194 个更新文件；两端构建各排除 232 个未引用资源。报告中的 `local_preserved` 以及构建 `selection_conflicts` 反映同路径资源的保留策略。
- 战斗服运行 `/home/nins17121/Glory/releases/p48-20261122-212934-e5ba39af`。等待战斗与账号连接数都归零后才切换，公网探测通过 DTLS、房间列表及 30 秒心跳。账号后端与新源码的 107 个运行文件一致，测试库 schema 通过，Apple provider 为启用。
- iOS `1.0.2 (118)` 在两个 TestFlight 组都回读为「正在测试」，构建 UUID 为 `c926a47b-9b68-414a-b5c6-b1edd6b8a5bd`，公开链接 `https://testflight.apple.com/join/W2p1ukJp`。Android `1.0.2 (76)` 的 Drive 文件 ID 为 `15pbUKD2pk-t1UGkkagmVNqc174jzI829`，公开直链为 `https://test-api.gogoglory.com/beta/downloads/Glory-1.0.2-76-android.apk`，共 740,129,570 字节。
- 该次的旧活跃补丁为 internal seq 4，两个新基线已登记并通过实包首启。两端启动读取测试 API 的协议配置，校验结果都为 `action: none`、`required_patch_seq: 0`。后续务必读现场值。
- 原 Drive 账号不足以容纳本次 APK。已登录的同项目备用账号 `bytegamein@gmail.com` 可写同一共享目录且有足够空间。Chrome 首次传输失败，用上传面板的原生重试按钮恢复，最后在原路径看到文件和完成回执。该次向用户申请过条件式连接器备用方案，实际通过桌面 Chrome 完成交付。未来调用按当次明确授权决定备用方式。
- 完成证据如仍保留可见于 `/Volumes/repository/github/GLory/build/release-test-20261122-212934-e5ba39af/`。实例中的构建号、会话索引、当前运行目录和补丁状态只用于识别历史发布。
