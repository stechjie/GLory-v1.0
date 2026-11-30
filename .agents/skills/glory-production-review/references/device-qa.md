# 真机验收与商店素材

## 在用户离开前验证两台手机

- 按 [账号、签名和权限](access.md) 核对本轮使用的商店与沙盒账号，先复用可用会话。让 iPhone 和 Android 接到本机 USB，实际打开 TestFlight、读取 Android ADB 状态、检查屏幕采集。保持手机连接、Mac 唤醒、Chrome 会话可用。提前完成当前已经出现的解锁、信任、开发者模式、USB 调试授权、App 安装或登录验证。记录准确的设备型号和已完成项目。
- iPhone 使用本机 iPhone Use 插件。首次进入先调用 `pua_setup(action="status")`，按插件指引复用健康服务或恢复已有连接，取得 `pua_ready(recover=true, screenshot=false)` 的 `ready=true` 证明。Runner 图标和电脑识别到 USB 只能说明对应环节就绪。核对 TestFlight 可以打开，测试人员能看到 **GLory 内部验证**。如缺插件，从可用插件源安装并复用现有 iPhone 配置。
- Android 用 `adb devices -l` 检查指定 USB 设备为 `device`，有多台时核对型号并用 `adb -s <serial>` 固定目标。上次使用 vivo V2527A。按授权验证 ADB 截屏和前台控制，处理设备上真正出现的 USB 授权或安装提示。设备有其他任务运行时，先留存任务与进度，按用户授权暂停，验收后恢复同一任务及原有显示设置。
- iPhone Use 遇到需本人输入的密码、验证码、Face ID 或锁屏时，按插件流程暂停并交回本人输入。预检只能完成已出现的提示。StoreKit 或 Apple 登录在新包运行后才出现的系统确认，若必须无人值守完成，应在用户在线时优先准备已处理完成的候选包，打开对应流程并实际过关。否则记录该项依赖的具体动作，继续完成其余独立工作。
- 调用本技能且本轮预检通过后，按用户授权执行并记录 iOS 内部验收。先获得当前候选的实际验收证据，再正式提审。若本轮另要求外部 TestFlight，按项目约定在当前候选内部验收通过后处理。

## iOS 正式候选验收

1. 使用正式签名 IPA 的 SHA-256、源码提交、资源清单摘要、营销版本、Build Number 和补丁基线锁定候选。上传并等 App Store Connect 完成处理，同一 Build Number 加入内部组。使用真机 TestFlight 覆盖安装，回读设备实际安装版本并启动，确认正式服账号、战斗、语音与补丁配置。保留设备原有数据与钱包，单独使用授权测试身份测试登录和账号生命周期。
2. 冷启动进大厅。走一遍游客首次进入或已有游客恢复、新手教学与当前核心玩法。经真实正式服创建、进入、退出自定义房间。有战斗改动时实际开战、结算并回到大厅。检查本轮改动页面，尤其宠物商城、棋盘外观、新闻/活动、七日奖励横滑与文案。iPhone Duo 有适配改动时检查外屏、内屏和折展过程，确认按钮、布局与已有会话仍可用。记录每项是在物理设备还是原生模拟器上完成。
3. 如本轮改了 Apple 登录，验证系统授权、游戏服务端接收、重开后账号恢复，按本轮范围再测绑定、切换及删除。每项分别记录。删号使用专用测试账号，先核对授权和账号身份。自动撤销需要正确团队的独立 Sign in with Apple 密钥。原生登录与手动撤销提示各有自己的验收结果。
4. 用正式候选 TestFlight 的 **StoreKit Sandbox**，确认环境和商品后，在授权测试账号上走一笔测试购买。先记录购买前余额、档位、价格及首充规则，再记录 App 显示的订单状态、正式服钱包增量和重进商城后的余额。可访问正式运营后台时独立核对同一订单与钱包账本。交易处于未知状态时查实际订单和钱包，避免发起第二笔。只做本轮授权的沙盒交易。
5. 本人确认暂时无法完成时，按入口的既有授权保留商品读取结果并记当前交易未实测。只有当前支付代码、商品、正式钱包路由和相关配置相同或已逐项核对兼容时，才引用先前到账交易，注明采集版本。对本轮明确必须实测的新增支付路径，等实际交易验收完成后再提交 iOS。
6. 历史样例可读 `build/release-prod-20261129-142ba37a/iphone-143-acceptance.json` 和 `delivery/ios-app-store-20261129-143/testflight-readback.json`。143 在 iPhone 17 正式服通过游客、房间创建和退出、教学和商城检查，看见既有 1,000 钻与三个价格档位。实际 Sandbox 交易为 141，订单在游戏中显示已入账，余额 0 → 1,000 并在重进商城后保留，运营账本当时未独立核对。143 未完成新的交易、Apple 身份认证或账号删除。对应交易证明在 `delivery/ios-app-store-20261129/iphone17-141-acceptance.json`。

## Android 正式候选验收

1. 锁定正式签名 AAB 与 SHA-256、源码、资源、应用包名、版本名和 versionCode。用已验证的 Google Play 测试路径安装该 AAB 对应版本，或用官方 bundletool 读取目标设备规格、从这份 AAB 生成设备分包并安装。安装前核对签名兼容性。Play App Signing 证书可能与上传证书不同，bundletool 默认也可能用调试签名。证书不匹配时选择正确的测试分发路径或另一台授权 QA 设备，保护已安装应用及存档。
2. 安装后用 `adb -s <serial> shell dumpsys package com.glory.game.google` 读取版本、安装路径与分包，提取安装分包并用 apksigner 校验证书并记录对应 AAB。冷启动确认正式接口可用，走游客、近期新增界面、正式服自定义房间、实战、结算及回大厅。按改动范围覆盖指定多语言与手势。Google 登录、Play Billing 和七日奖励领取若未执行，逐项写明。
3. 本轮缺少可用真机且用户允许 Android 先提审时，继续完成签名和成包核验、目标环境及审核资料核验。可从实际运行同候选的原生 Android 模拟器采集新版画面，注明来源。依旧缺少可用真实新版素材时，完成其余步骤并按本轮素材要求记录缺项。恢复暂停的设备任务。历史 `delivery/google-play-review-20261129-85/android-device-validation.json` 记录了 85 正式 AAB 分包、vivo 九轮正式服对局结算、真机新图与任务恢复。

## 重新采集两端上架素材

- 首选当前候选在真机的真实界面。Android 可用 `adb -s <serial> exec-out screencap -p` 和设备 `screenrecord` 取原文件。iPhone 使用 Apple USB 屏幕采集或系统截屏、录屏导出原文件。原生模拟器可补不同 iPhone、iPad 和 Duo 槽位，用同源码和同资源的模拟器应用，通过 `xcrun simctl io <device> screenshot <file>` 保存实际渲染。观察用的缩略图只用于操作定位。
- 根据本轮真实改动设计取景顺序，录制核心玩法、结算、新美术与改版界面，覆盖商店实际要求的语言。去除系统弹窗、账户名、通知、测试浮层和泄露私人信息的画面，保留原始画面比例。可裁掉录像头尾并转码。关闭临时调试界面，使用一般玩家可见的实际游戏内容。公开素材、私有验收截图和未递交的原片分开保存。
- 填写商店前按 [商店提审](store-submission.md) 核对实际语言、设备槽位和官方当期规格。历史 Apple 143 示例含 iPhone 17 物理片段，预览 1920×886、30fps、16.704 秒。历史模拟器截图为 iPhone 2868×1320、13 英寸 iPad 2752×2064、Duo 外屏 2034×1398 与内屏 2853×2007。iPhone 17 原生图 2622×1206。Duo 适配分开检查两块屏幕和折展布局。实际要求以本轮商店槽位及官方规范为准。
- 历史 85 的 Play 手机素材是同版真机的六张 1920×1080 RGB PNG，并保存对局和商城两段本地录像。审核素材格式和可发布的 Play 预览链接如有要求，按本轮上架选项处理。对已经改变的内容、用户明确要求重录的场景和当前候选关键界面重新拍摄。以往两端素材目录只作流程样例。
- 检查图片的尺寸、格式、颜色通道和文件大小。用 `ffprobe` 等核对预览视频的编码、尺寸、帧率、时长和匹配的海报帧，并观看导出文件。上传后在实际商店槽位及预览状态回读版本、语言、顺序与处理状态。
- 在本轮交付目录保留每张图与每段录像的素材清单，记录平台、候选版本、实际采集 Build、源码提交和资源摘要、真实设备或模拟器、语言、对应槽、取景内容、来源及导出 SHA-256。保留当前版本的真机验收回执，包括已通过和未验证项目、付款交易证据及实际依赖。历史素材清单可读 `delivery/ios-app-store-20261129-143/media-manifest.json` 和 `delivery/google-play-review-20261129-85/verified-85-media-manifest.json`。

[Apple 截图规格](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/) · [Apple App Preview 规格](https://developer.apple.com/help/app-store-connect/reference/app-information/app-preview-specifications/) · [Play 商店预览素材要求](https://support.google.com/googleplay/android-developer/answer/9866151)
