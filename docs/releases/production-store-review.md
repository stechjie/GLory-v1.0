# GLory 正式服与双商店提审手册

在 Mac 桌面应用选本机 `/Volumes/repository/github/GLory` 项目，调用 **「提审glory Apple 和 Google 正式包」**（`$glory-production-review`）。本轮交付包括更新正式服、构建签名 IPA 和 AAB、验收、更新商店资料、提交两端正式审核并保留补丁基线。App Store 选择手动发布，Google Play 开启自管式发布。获批后何时公开上架另行决定。[仓库中的正式提审 skill](../../.agents/skills/glory-production-review/SKILL.md)

以下相对路径以外层工作区为起点。Git 源码在 `GLory-v1.0/`。本机私密凭据索引为 `/Volumes/repository/github/GLory/auth.md`。遇到登录需求，先用已登录的 Mac Chrome 和索引内对应服务的条目，将凭据只填入官方入口。交接记录只写路径、角色和核验结果。

## 开始前一次办好账号和设备验证

在外层工作区运行本机预检，再实际打开两个商店后台、连接正式机和手机。把真正需要本人完成的验证集中在开始时。新构建才会触发的 Face ID 或支付确认，应在用户在线时优先跑到该步骤，或在本轮记录中明确待处理动作。

```bash
python3 GLory-v1.0/.agents/skills/glory-production-review/scripts/preflight.py --workspace "$PWD" --builders
```

| 对象 | 怎么确认已可用 |
| --- | --- |
| Apple | Chrome 打开 GLory 分发和 TestFlight，核对团队 `KOH CHEE HUI / D5ANXXK2R2`、App ID `6811578280`、Bundle ID `com.superforge.glory`，账号能选择构建、管理应用资料并提交审核。核对协议、既有审核或待发布项目。Transporter 能交付到该团队。遇双重认证由本人在官方页面完成。[App Store Connect](https://appstoreconnect.apple.com/apps/6811578280/distribution) · [TestFlight](https://appstoreconnect.apple.com/apps/6811578280/testflight) |
| Google Play | 核对开发者 `4656005049701295228`、应用 `4972887235377036284` 和包名 `com.glory.game.google`，确认具备正式轨发布和商店资料编辑权限。先检查自管式发布、未送审更改和遗留草稿。[Play 发布概览](https://play.google.com/console/developers/4656005049701295228/app/4972887235377036284/publishing) |
| 正式服 | Chrome 网页 SSH 或已登录的 Google Cloud CLI 连到项目 `project-60d2cb8c-3b40-4f95-a67`、区域 `asia-southeast1-a`、实例 `glory-prod-1`。从实例元数据回读身份，验证非交互 `sudo` 和一次无敏感内容的文件传输，核对两端哈希。遇 Google 安全码或设备确认在此时完成。[正式实例](https://console.cloud.google.com/compute/instances?project=project-60d2cb8c-3b40-4f95-a67) |
| 代码、美术、签名 | 确认 Git 上游和正式 Drive 素材可读。iOS 用有效 Apple Distribution 身份及含 Apple 登录权限的 App Store 描述文件，核对应用、团队、有效期和钥匙串解锁。Android 用受限的 `build/aab/.signing/glory-release.keystore` 签出，和 Play「应用完整性」的上传证书比对。[正式美术目录](https://drive.google.com/drive/folders/1ksYudI6xNjNemvWaBOw50zKLIWcAYXqu) |
| iPhone、Android、测试身份 | iPhone 通过 USB 连接并解锁，iPhone Use 实际就绪，TestFlight 能看到「GLory 内部验证」组。Android 在 `adb devices -l` 中为已授权的目标设备，可截屏、安装。预先确认 Apple 登录测试身份、StoreKit Sandbox，以及需核账时的正式运营后台权限。只在用户允许时暂停占用 Android 的任务，完成后恢复。 |

## Apple 登录撤销密钥

玩家删除已绑定 Apple 的账号时，正式账号服务使用 Sign in with Apple 私钥签发短期凭据，向 Apple 换取并撤销该玩家的授权。iOS 安装包签名、Transporter 上传和 StoreKit 验单分别使用各自的材料。[Apple 账号删除与授权撤销说明](https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple)

| 要查什么 | 固定位置或核验值 |
| --- | --- |
| 本机受限原件 | `~/Library/Application Support/Glory-iOS/signin-with-apple/production/AuthKey_G5C5A5WQ7B.p8`。目录属当前用户，权限 `0700`，文件 `0600`。企业微信缓存仅是最初接收位置。 |
| 加密恢复副本 | 外置盘加密副本位于 `/Volumes/repository/GLory-release-recovery/apple-signin/production/AuthKey_G5C5A5WQ7B.p8.enc`，解密凭据由 Mac 用户的登录钥匙串保管。2026-11-30 从外置盘完成临时恢复，逐字节比对与本机原件一致，公钥指纹匹配，临时恢复件已清除。换机前按技能中的恢复指引准备登录钥匙串中的解密凭据。[密钥保管、验证和恢复](../../.agents/skills/glory-production-review/references/apple-revocation.md) |
| 身份 | Team ID `D5ANXXK2R2`，Key ID `G5C5A5WQ7B`，Bundle ID `com.superforge.glory`。公钥 SPKI DER 的 SHA-256 为 `0f2a9be98585a7ee07e024a4997b24224984839b1048abd8579b5f9ae851dd04`。 |
| 线上配置 | `glory-backend` 读取 `/opt/glory/apple_signin_key.p8`，属主与权限 `root:glory 0440`。三项配置为 `GLORY_APPLE_SIGNIN_TEAM_ID`、`GLORY_APPLE_SIGNIN_KEY_ID`、`GLORY_APPLE_SIGNIN_KEY_FILE`，依次对应上面的 Team ID、Key ID 与线上路径。 |
| 凭据索引 | 查本机 `auth.md` 的「正式服 Sign in with Apple 删号授权撤销」条目。预检的 `ios.apple_signin_revocation_key` 检查 Mac 文件归属、权限和公钥指纹。恢复或轮换后先核对指纹及 Apple 认证，同时更新该条目、skill 和本手册。 |

正式服已有配置时，直接用 skill 的 `scripts/verify_production_apple.py` 经已授权的正式 SSH 送入实例的 `sudo -n /opt/glory/venv/bin/python -I -B -`。它按正在运行的账号进程核验团队、应用、文件权限和签名，以运行账号向 Apple 做应用认证。保存 `ok`、`apple_client_authenticated`、HTTP 状态与服务健康结果。确需补配置时，检查无人在线并备份原配置，经已验证通道安装，只重启账号服务，再从独立进程复查。私钥仅存于受限的保管、恢复和运行位置，仓库、客户端、日志及商店附件只持有必要的公开信息。

2026-11-30 部署回执记录了正式服务用这把密钥向 Apple 两次认证成功（HTTP 200）、账号服务重启、战斗进程持续运行，以及公网健康和商店数值版本复查通过。回执在外层 `build/prod-server-20261130-apple-signin/production-deployment-receipt.json`。真实删号另用已获准删除且绑定 Apple 的专用 QA 账号，核对 `deleted=true` 和 `apple_revocation_required=false`。iOS 143 已具备删号时获取授权码的流程，本次只更新正式账号服务，沿用送审构建及其补丁基线。此次真实删号尚未实测。

## 固定输入、部署和打包

1. **建立本轮记录。** 读取已有 `build/production-review/<本轮>/run.json` 以恢复进度，新任务新建目录。保留本地改动，从刚获取的目标提交建立隔离 worktree。外层运行 `./tools/sync_res.sh --dry-run` 核对正式素材，再同步并冻结 `res/assets` 清单与哈希。记录代码 SHA、资源指纹和两个商店实际可用的版本及构建号。两端各分配一个唯一 `base_id`，渠道选 `production`。
2. **准备服务和回滚。** 从冻结源码用 `GLory-v1.0/tools/make_server_bundle.py` 打战斗服包，留存协议、数值版本、部署清单和逐文件哈希。评估现役包与候选包兼容性，运行账号服务回归，按变更准备备份、迁移及恢复。对照实例、正式 Supabase `jiqctertgtxoabvyhbid`、运行进程和工作目录。暂存候选后复核哈希，切换前再次核对大厅、战斗和最近玩家活动。确认空闲后切换本轮需要更新的服务。若失败恢复原版并重新验证。
3. **从公网复查。** 读取 `https://api.gogoglory.com/health` 确认为 `prod`，核对 `/v1/shop` 的数值版本。通过正式 DTLS 与 `battle.gogoglory.com:8080` 建联并验证房间、心跳和断连，按变更核对 `wss://voice.gogoglory.com`、各端补丁检查和支付回调。留存实际服务版本与测试结果。
4. **从同一份输入构建双端。** iOS 用 `./tools/build_ipa.sh --method app-store --server-environment prod`，Google Play 用 `./tools/build_aab.sh --server-environment prod`。分别传入本轮版本、构建号、独立的 `--patch-config` 和 `--result-file`。隔离构建时 iOS 显式指定代码与素材路径。Android 的 `GLORY_WORKSPACE` 指向同时包含冻结 `GLory-v1.0/` 与 `res/` 的本轮目录。检查精确成品的 SHA-256、签名、包名、SDK、正式端点、DTLS 指纹、精简补丁基线，另查 iOS 的 Apple 登录 entitlement 和设备适配。 [构建约定](../../tools/workspace/SLIM_BUILD.md)

## 真机验收和当轮商店资料

| 平台 | 操作与证据 |
| --- | --- |
| iOS | 用 Transporter 交付核验过的 App Store IPA，处理完后把同一构建加入内部组。在 iPhone 的 TestFlight 安装、打开并回读构建号。验收游客/Apple 登录、重开后身份与存档、教学、大厅、正式房间、对局结算和本轮变化。用 TestFlight 的 StoreKit Sandbox 购买，核对商品、购买前余额、服务端入账及重进后的余额。有条件再以同笔订单核对正式账本。交易不明先查单。如引用旧构建的交易，写明构建号与本轮未测项目。 |
| Android | 从对应 Play 测试路径或同一 AAB 为目标设备生成的分包安装，核对设备实际 `versionCode`、签名及环境，保护原存档。验收启动、登录、正式房间、核心玩法与本轮改动，按范围检查 Play Billing。设备不可用且本轮已允许跳过 Android 真机时，照常完成包和资料核验，在回执列出缺少的实测项。 |
| 素材 | 从本轮适用版本重录玩家实际所见的玩法、新美术和主要界面，制作各语种截图和预览。记录来源构建、设备或模拟器、语言、商店槽位与文件哈希。iPhone Duo 有适配变更时，实测或标明模拟器验证的内外屏与折展表现，并按后台实际槽位准备素材。Play 如使用商店视频，核对项目有权使用的视频链接。上传后回读每种语言的图片顺序和视频处理状态。 |

两家商店的版本说明写实际新增或修复的内容。按现行 SDK 和数据流检查隐私、账号删除入口、应用内购、分级及审核访问说明。审核员应能走完游客或授权测试账号登录、核心玩法、商城和删号入口。需要的专用审核凭据只填在商店私有审核表单。支持、隐私与删除账号链接逐项打开验证。

## 正式送审、回执与补丁基线

1. **Apple。** 在对应 iOS 版本选中同一内部验收构建，核对各语言资料、合规项和手动发布。把版本加入审核后，在 App Review 页面正式提交。重开后台确认该次提交时间、版本、Build、提交标识和「等待审核」或已进入审核的状态。涉及替换旧获批版本时先核对影响和本轮授权。[Apple 正式提审](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app/) · [Apple 手动发布](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/select-an-app-store-version-release-option/)
2. **Google Play。** 在 Production 正式轨创建或编辑本轮草稿，上传同一签名 AAB，核对版本代码、发行说明、应用访问和 Data safety。去发布概览确认自管式发布已开启，核对本轮更改列表后「提交以供审核」。从提交活动重新确认本次版本代码、时间、提交标识、材料和实际状态。与本轮无关的更改另存。若本轮还涉及价格或正在分阶段推出的版本，逐项确认何时对玩家生效。[提交活动](https://play.google.com/console/developers/4656005049701295228/app/4972887235377036284/publishing/submission-activity) · [Google 自管式发布](https://support.google.com/googleplay/android-developer/answer/9859654?hl=zh-Hans)
3. **保存交付记录。** `run.json` 对两端各自记录成包、上传处理、设备验收、支付、资料、正式送审及后续状态，关联对应文件和哈希。可参考 `delivery/ios-app-store-20261129-143/submission-receipt.json`、`delivery/google-play-review-20261129-85/submission-receipt.json`。中断后从商店和现网的实际状态续做，先核实此前上传、购买或切换结果。
4. **冻结真实送审的基线。** 按审核回执回找每个已签制品，逐文件核对精简 `base.zip`、`base.export.json` 与包内资源。两端分别存入 `build/patch-baselines/<base_id>/`，保留签名包、构建回执、导出配置和引擎。保留可恢复的共用代码、原始资源及其哈希。后续打正式 patch 时按各端目标玩家实际可安装版本选基线。测试服使用对应测试包自己的基线和 internal 渠道。
