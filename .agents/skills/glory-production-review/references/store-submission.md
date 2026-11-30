# GLory 双商店正式送审

先完成 [账号与权限预检](access.md)。使用本轮状态文件记录候选源码、资源清单、版本、构建号、产物路径和 SHA-256。两端用已封存的候选与美术资源更新文字、截图、录像和审核说明，记录素材的版本、设备、语言及来源。若某端发现候选问题而重打包，重新核对该端受影响的验收和素材。项目根路径下的历史交付只供查找字段和核验步骤。

## Apple 正式 IPA 与 TestFlight

1. 在 Mac Chrome 打开 [GLory App Store Connect](https://appstoreconnect.apple.com/apps/6811578280/distribution) 和 [TestFlight](https://appstoreconnect.apple.com/apps/6811578280/testflight)，核对 App ID `6811578280`、Bundle ID `com.superforge.glory` 和团队 `D5ANXXK2R2`。读取正在处理的上传、现有构建以及 iOS 版本状态，选取平台当前接受的营销版本和未用构建号。旧版获批待开发者发布或正在审核时，先确认后台是否允许新候选继续。
2. 从本轮 `--result-file` 取 `app-store`／`prod` IPA。复核文件 SHA-256、ZIP、签名、包内 Bundle ID、版本、构建号、正式服配置、Apple 登录 entitlement 及基线。已登录的 Mac Transporter 选择这份精确 IPA，核对团队和版本号，执行交付，保存系统回执。使用 API 路径时，确认该应用的团队密钥权限、选定 Xcode 所提供的上传工具及本轮 IPA，再执行对应的官方上传方式。 [Apple 上传说明](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)
3. `release_testflight.sh --check` 可验证本机配置的团队 API 密钥、应用、组和上传工具。脚本目前会重打包且构建调用缺少正式服、候选路径和补丁配置参数，正式送审沿用本轮已经核验的 IPA 与前述上传入口。`TestFlight Internal Only` 构建不能关联 App Store 版本，交付时使用本轮 App Store 分发包。
4. 上传后等 Apple 处理完成，按实际依赖回答出口合规问题。在 TestFlight 选择内部组「GLory 内部验证」（历史组 ID `90dd8f53-b157-49c4-b899-8da72091b76a`），为本轮构建填写测试说明。若组里已自动出现该构建，核对后直接继续。独立回读组内构建，并在 iPhone 的 TestFlight 安装该版本，打开游戏核对实际构建号。按 [真机验收](device-qa.md) 验证正式服务器、可玩流程、当次功能、Apple 登录和沙盒交易到账并归档。 [Apple 内部测试说明](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/)

## App Store 资料与正式提交

| App Store Connect 位置 | 本轮填写与核对 |
| --- | --- |
| App 信息 | 按后台现有语种核对名称、副标题、类别、年龄分级及版权。历史语种为 `zh-Hans`、`en-US`、`en-GB`、`ms`、`id`。 |
| iOS 版本 | 选择本轮已处理的构建。逐语言更新此版本新增内容、描述、关键词、宣传文字，以及适用的支持和营销网址。以候选的实际变更编写，涉及 iPhone Duo、登录和 SDK 适配时逐项核对实际能力。 |
| 截图和 App 预览 | 按后台设备槽与当前 Apple 规格上传。核对必填 iPhone/iPad 设备槽和 Duo 外屏、内屏独立槽。检查相应语言、画面完整及预览处理结果。App 预览在版本的商店素材栏管理，审核附件在审核信息栏管理。 |
| App 隐私 | 从当前源码、登录 SDK、聊天、支付和数据流核对披露及数据用途。核对实际姓名、电子邮件、关联方式和追踪声明，更新隐私政策与删除账号入口。 |
| App Review 信息 | 给审核员英文操作路径，包括语言选择、游客进入、教学及正式房间、当次变化、Apple 登录和找回、内购入口及账号删除。只有核实游客能使用所有必要审核功能时才填无需登录。否则沿用已授权的专用审核账号，经安全来源填写并验证；核对现有审核联系人。 |
| 内购、合规与版本发布 | 核对生效的协议、出口合规和当前钻石商品。现有已审批商品和产品定价按本次变更范围处理。选择手动发布并回读设置。 |

历史帮助页为 [支持](https://test-api.gogoglory.com/beta/support.html)、[英文隐私政策](https://test-api.gogoglory.com/beta/privacy-en.html)、[中文隐私政策](https://test-api.gogoglory.com/beta/privacy.html) 和 [删除账号](https://test-api.gogoglory.com/beta/delete-account.html)，营销站点为 [英文](https://www.gogoglory.com/) 和 [中文](https://www.gogoglory.com/zh/)。本轮验证页面可公开访问、内容和语言正确。这些页面的托管地址与客户端正式 API 各有独立用途。核对后台的营销网址和隐私选择网址。 [Apple 版本字段](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information) [截图规格](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/) [App 预览规格](https://developer.apple.com/help/app-store-connect/reference/app-information/app-preview-specifications/)

点「添加以供审核」后，打开本次草稿提审详情，检查版本号、构建号和选中的附加项目。提交本次草稿并刷新 App Review，保存本次提交 ID、详情链接和「等待审核」或后续状态。关联构建、保存版本和「准备提交」各自有独立状态。旧版审核中或获批待发布时，保留现有提交，只有后台允许且范围明确时用其提供的草稿编辑方式继续。执行提审后应保留手动发布。 [Apple 提交步骤及角色](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app)

若预检已授权换掉同营销版本的旧待发布构建，先让新 IPA 完成处理、内测与资料准备。用 Apple 官方「取消此次发布」撤销该旧审批，解除旧构建关联并保存，再刷新版本页选择本轮构建。先单独保存新构建关联。随后逐语言保存文案，并在切换语言或重新加载后核对文字真的生效。图片或视频上传会触发页面刷新，重新读取当前语言、设备槽、上传处理结果和构建关联后继续。 [Apple 移除提交说明](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/remove-a-submission-from-review/)

历史范本见项目外层 `delivery/ios-app-store-20261129-143/` 中的 `listing/`、`listing.json`、`review-notes-en.txt`、`media-manifest.json`、`testflight-readback.json`、`submission-receipt.json`。143 有独立 TestFlight 与等待审核回执，沙盒到账来自另一个构建。

## Google Play 正式 AAB 与商店资料

1. 在 Mac Chrome 打开 [GLory 发布概览](https://play.google.com/console/developers/4656005049701295228/app/4972887235377036284/publishing)；Chrome 如有多个会话，切到有权访问编号 `4656005049701295228` 的开发者帐号，核对应用编号 `4972887235377036284` 和包名 `com.glory.game.google`。核对正式轨道和其他轨道/应用包目录的版本使用情况，选择未使用且满足升级规则的 `versionCode`。现有 `release_google_play.sh --next-code` 具备所需凭证时可查号，其发布路径只支持 `internal`。
2. 从本轮 `--result-file` 获取已签 AAB，独立检查 SHA-256、上传证书、应用包名、SDK、架构、正式服配置、补丁基线及当前 Play 技术要求。真机优先用同一 AAB 通过 bundletool 为该设备生成的分包，守住存档并回读设备版本。设备条件不足且任务允许跳过 Android 真机时，登记未验证项目并继续软件包与资料核对。 [真机验收](device-qa.md)
3. 在「测试和发布 → 正式版」内编辑本次对应的草稿或创建发布版本，选择本轮精确 AAB，等待处理并回读版本代码。填写真实发布说明。历史发布语种为 `zh-CN`、`en-US`、`id`、`ms-MY`，以当前后台设置为准。检查错误和警告，必要时提供该包对应的映射文件与原生调试符号，保存草稿。
4. 在「拓展用户群 → 商品详情 → 主要商品详情」检查当前名称、简短和完整描述、手机截图及其他改动设备槽，按实际语言更新。记录默认图的继承范围，保存新截图后逐语言回读。核对 App access 的审核访问说明，按实际代码和数据流复核 Data safety、隐私政策、删除账号链接、内容分级及当次有关声明。已有专用审查账号只从访问文件读取对应凭据，后台若已有可用访问方式及说明，按本次功能范围验证和更新。
5. 新截图与录像以本轮候选为准并归档。Play 商店视频使用有项目授权的 YouTube 单条视频网址。没有可用网址时保留本地录制，记录当前商店是否仍显示旧视频及实际提交范围。需要更新商店视频时，在前置环节一并验证频道和权限。 [Play 素材规格与视频](https://support.google.com/googleplay/android-developer/answer/9866151?hl=en)

## Google Play 正式提交

1. 打开「发布概览」，确认自管式发布已开启。逐项比对「尚未提交送审的更改」与本轮候选和素材范围。已有获批待上架、无关草稿或旧审核项目时保留它们。若平台提供暂存或排除选项，用来限定此次不包含的变更；无法拆分或会覆盖其他审核时暂停该侧，保存证据。
2. 点「提交这批更改以供审核」，确认列表和数量，再以「审核中」及[应用提交活动记录](https://play.google.com/console/developers/4656005049701295228/app/4972887235377036284/publishing/submission-activity)回读本次版本、实际项目、提交 ID 和时间。自管式发布继续开启。后续「可发布」是获批待手动操作的状态。
3. 现有 Android Publisher 凭据可用时，执行只读 `GET https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.glory.game.google/tracks/production/releases` 交叉核验 `activeArtifacts[].versionCode` 与 `releaseLifecycleState`。用 `IN_REVIEW`、`APPROVED_NOT_PUBLISHED`、`PUBLISHED` 分别记录审核中、获批待发布及已发布的实际状态。只读接口返回权限错误时记下证据并用控制台活动详情核对；测试轨道、旧 edit 和仅接收 AAB 无法证明正式提审。 [Google 自管式发布](https://support.google.com/googleplay/android-developer/answer/9859654?hl=en) [Google 发布状态 API](https://developers.google.com/android-publisher/api-ref/rest/v3/applications.tracks.releases/list)

历史范本见项目外层 `delivery/google-play-review-20261129-85/` 中的 `release-notes-console.txt`、`review-access-en.txt`、`verified-85-media-manifest.json`、`play-production-lifecycle-readonly.json`、`submission-receipt.json`。当时 85 的审核回执包含正式 AAB 与新截图，67 属于独立的获批待发布项目。

## 回执和恢复

每端记录商店和应用标识、目标环境或轨道、营销版本、构建号或版本代码、候选 Git 提交、上传文件及 SHA-256、上传回执、实际送审项目及语种、本次商店提交 ID、提交时间和时区、实际状态、详情链接、手动或自管式发布设置、真机和素材证据路径。凭据、令牌、审核帐号密码和完整交易证明留在原有私有来源。

页面卡住、工具超时或回执不明时，先重开对应应用详情，按版本关联和提交活动匹配本轮产物。目标已出现就从已证实的状态恢复。商店明确拒绝且确认本轮未提交时，纠正可恢复问题后只重做失败步骤。仍无法判断时记录「提交结果待核实」，保存原有交易和商店证据，继续独立工作，防止重复上传或送审。最终以这次 App Review 和 Google Play 的实际商店回执确认完成。
