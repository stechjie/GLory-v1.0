# GLory 测试与正式客户端补丁发布

从外层 `/Volumes/repository/github/GLory` 工作区运行命令。测试和正式分别使用 `$glory-publish-test-patch` 与 `$glory-publish-production-patch`。整包发布、客户端补丁和服务器 Hotfix 有各自通道。

## 选择基线和本轮内容

1. 从对应分发渠道读取**目标人群当下可安装**的每端版本与构建号。iOS 使用 App Store / TestFlight 所选构建号，Android 使用 Production 轨道或测试站签名 APK 的 versionCode。同一个显示版本可以对应多份构建。记录分发证据和实际覆盖人群。本地清单供定位归档，时间戳、最大的目录数字、某个旧默认指针均不足以证明可安装。
2. 在项目 `build` 下新建本轮目录，保存不含凭据的证据。为两端分别调用以下只读工具。相同版本存在多个归档时，用可验证的制品摘要或实际分发记录消除歧义。Apple/Play 服务处理或重签了包时，使用其构建标识对应本机上传回执及原始 IPA/AAB 摘要，不能用商店安装字节的摘要冒充原始上传件。若精确归档缺失，先从该次构建记录、签名制品和保留的相应精简 ZIP 恢复并复验。无法还原时说明哪一端缺少哪些输入。

```sh
# env_name 为 test 或 production。其余变量分别取自本次实际分发记录。
run=$(mktemp -d "$PWD/build/patch-release-${env_name}.XXXXXXXX")
python3 ./tools/glory_patch_release_base.py --environment "$env_name" --platform ios \
  --version "$ios_version" --build "$ios_build" > "$run/ios-base.json"
python3 ./tools/glory_patch_release_base.py --environment "$env_name" --platform android \
  --version "$android_version" --build "$android_build" > "$run/android-base.json"
```

3. 固定本轮修复涉及的提交、未提交差异和实际美术资源摘要。仅调用技能且没有列修复时，先检查本轮会话、发布记录、当前客户端和资源相对已发布内容的变化，能明确归属则继续。若多组未发布改动会改变玩家收到的内容，保留已完成的预检并只问需要决定的范围。已有的累计修复也要保留。将目标完整资源与当前 active 的实际修复逐项对照，避免用一份基于裸整包的单点修复抹掉以前的修复。
4. 在上传前并在激活前重读分发记录，核对版本/构建、API、channel 和 base_id。基线已更替就对新包重新评估、重新导出。保存初始 active 发布 ID、seq、两端制品与可下载地址，以及 catalogue 的 deployment_id、revision、hotfix_epoch 和有效热修目标。使用 `GET /admin/api/patches` 的已认证只读会话，或在正确测试/正式项目上通过已授权只读检查获取对应资料。公共 `/v1/patches/check` 只反映所查询客户端，不能用它推断商店上架、全站零热修或没有别的平台。

## 构建和本地验收

对每个解析结果使用该归档的说明与导出方式。

- **归档有完整 patch-stage。** 独立克隆项目和引擎，把本轮源码或资源修改应用在副本内。新素材同时包含所依赖的导入元数据、动态加载声明和美术正本。所有引擎生成状态留在克隆目录。下面的 `base` 取解析结果的目录，`preset` 取该平台实际值，如 `iOS Xcode` 或 `Android`。
- **Android 正式归档有专属 pointer。** 取解析结果中的 `pointer` 绝对路径，以 `./tools/build_android_production_patch.sh --pointer "$pointer" --check` 核对。实际构建的 wrapper 默认会读取所选工作区整棵 `GLory-v1.0` 与 `res`。构建前核对这些输入都属于目标，或用 `GLORY_WORKSPACE` 选择带有本轮源码和资源的独立工作区。实际导出如会向归档引擎旁写入编辑器状态，按 wrapper 对 stage 的准备和验证逻辑，使用克隆引擎调用同一 `export_patch.py`。
- **归档只有关键配置快照。** 先检查同一构建原 stage 是否仍在，逐项对照 build_info、boot、原生清单、预设、资源和基线，并克隆。若已被后续构建复用，从该版冻结源码和资产恢复，复用包构建器的 stage_project、环境替换、对应导出预设与启动器步骤。保留该整包身份，用引擎副本先做无改动导出，验证导出器报告零语义差异或逐项与已签名包相符，再对一份干净副本应用本轮修复。原生输入或不可变工程设置发生改变就转全量包。

```sh
mkdir -p "$run/$platform"
cp -cR "$base/patch-stage" "$run/$platform/stage"
cp -cR "$base/engine" "$run/$platform/engine"
# 把累计修复应用到本次 stage 后，在外层工作区执行
python3 ./tools/export_patch.py --stage "$run/$platform/stage" \
  --godot "$run/$platform/engine/Godot.app/Contents/MacOS/Godot" \
  --preset "$preset" --platform "$platform" --config "$base/patch-config.json" \
  --base "$base/base.zip" --output "$run/$platform/export"
```

通用导出器发现与原始整包完全相同时会以退出码 1 和精确消息 `Export failed: No changed resources; there is no patch to publish` 结束，此时没有平台 ZIP。正式 Android wrapper 会记录 `status=no_changes`。先将该结果与当前 active 的实际内容比较，判定是否已经是目标状态。其余导出错误须单独处理。有差异时核对导出器的 `<platform>.zip`、配套 `<platform>.json`、精简报告、变更清单、字节数和 SHA-256。输出中的 `current.zip` 是本轮完整资源比较档。用相应整包资源按“基包 → 本端累计补丁”顺序加载，验证修复点和依赖。两端都没有相对于当前已发布内容的变化时，记录“无需发布”并结束。只有一端有变更时，另一端可复用**已确认与本轮目标内容完全相同且 base_id 一致**的既有累计 ZIP。没有可用制品时，先核对协议能否保持另一端正常启动。不可用时报告实际影响，不借用其他基线的 ZIP 或造空包。

按实际分发方式审核最终 ZIP 的内容和行为。Apple 2.5.2 约束下载后引入或改变功能的代码，TestFlight 同样需要考虑。Google Play 对自行更新、外部可执行代码和解释器有具体要求。检查 GDScript 字节码、场景内嵌脚本及数据触发的行为。引擎、SDK、原生库、启动器、基础文件删除等不兼容变更走全量包。审核用户与普通玩家使用相同的更新规则。[Apple 审核准则](https://developer.apple.com/app-store/review/guidelines/#software-requirements) · [Google Play 设备与网络政策](https://support.google.com/googleplay/android-developer/answer/9888379?hl=en)

## 上传激活与恢复

1. **核对玩家覆盖和当前分发站。** 当前服务每个渠道同时只有一份 active 发布，每个平台在该发布内只能指定一个 base_id。不同 base 或缺少该平台的用户可能收到 `store_update`。只在其确实可升级时将它作为预期结果。检查目标覆盖内的旧包、新整包已纳入的补丁序号，以及确实共享此渠道的其他平台（包括 Windows）。新包已登记只承接已经内置的旧 seq。发布会清除同一补丁服务部署中全部有效 Hotfix，检查各渠道的客户端、账号和战斗热修。先保存原意并确认必要行为已由目标内容/服务承接。
2. 两端历史 boot 都可能固定 `glory-patches.web.app`。上传草稿时，后端的 `patch_service.py` 会立刻根据**该实例自己的整个 catalogue** 重新发布 Firebase Hosting 文件集，再保存新制品。若多个实例共享 Hosting，上传前读取该站 live 版本和文件列表（分页读取），核对下一份发布清单覆盖其他环境仍需保留的 URL/内容、配置及历史回滚文件，并协调同站写入。作为依据记录当前 live 版本和待保留路径。独立站点、已有统一保留清单/发布器，或核实当前目标实例的清单已完整覆盖时可继续。确有缺失时先用现成的统一发布设施保留清单。若现场只有各自覆盖整站的旧上传器，保留本地成品并报告缺失的站点路径和所需修复。直接改客户端允许的 host、删旧文件或先上传再补救都会影响现有下载。上传后抽查先前两个环境仍需的 URL。[Firebase Hosting 版本文件清单](https://firebase.google.com/docs/reference/hosting/rest/v1beta1/sites.versions.files/list)
3. **按本环境建立和续接草稿。** 给发布起可识别的标题，绑定目标修复与本轮 ID。将返回的 release_id 立即存档。状态与路由以仓库 `backend/app/routes/patches.py` 和目标服务实际回读为准。测试专用自动接口与正式运营接口如下，基础 URL 由技能固定。所有 PUT 上传原始 ZIP 字节，Content-Type 为 `application/zip`。

| 操作 | 测试机凭据，internal 双端 | MFA 管理会话，指定渠道 |
|---|---|---|
| 建草稿，JSON 含 channel、title、platforms | POST `/admin/api/patches/automation/drafts` | POST `/admin/api/patches` |
| 查记录 | GET `/admin/api/patches/automation/{id}` | GET `/admin/api/patches`，按 ID 和 channel 定位 |
| 验证并登记 ZIP | PUT `/admin/api/patches/automation/{id}/artifacts/{platform}?base_id={该平台的ID}` | PUT `/admin/api/patches/{id}/artifacts/{platform}?base_id={该平台的ID}` |
| 激活，JSON 含 expected_revision | POST `/admin/api/patches/automation/{id}/publish` | POST `/admin/api/patches/{id}/publish` |

测试机 Bearer 凭据可用 `tools/glory_patch_nightly.py` 中的 `token_from_keychain()` 读取。仅复用凭据和适用的 HTTP 调用，该旧 nightly 的默认基线和共享 ID 不能用于本流程。正式运营在 `https://api.gogoglory.com/admin/`。若网页实际可选精确 channel，可用已认证界面。界面仅提供 `stable` 时走受支持的正式 API。独立 HTTPS 客户端用内存 CookieJar，正常调用同源 `POST /admin/api/login`（email、password）及 `POST /admin/api/login/code`（本人或现有正式 MFA 提供的 code），再 `GET /admin/api/me`。写请求加 `X-Glory-Admin: 1`。显式创建 `{"channel":"production","title":"本轮实际标题","platforms":["ios","android"]}`。只向相应环境的原域提交，禁用跨域重定向，不记录 Cookie、口令或验证码。使用现有权限以及 auth.md 中适用的条目。遇到强制本人验证才让用户处理。

4. **验证后激活。** 同一草稿保持单一写入者，跨会话用本轮 release_id 协调。替换草稿中的制品不会必然改变 catalogue revision，所以在最后一次刷新时也要重新核对每个 base_id、SHA-256、size 和 URL。逐端上传，读取同一草稿中每个平台的这四项与本地报告一致。从 CDN 下载并核对完整内容。重读当前 active、deployment_id、热修状态和分发范围，与预检一致再使用此刻的 revision。遇到 409、超时或连接中断，重新读草稿、上传任务和 active，复用正确且完整的制品。若已生效直接做验收。若其他发布已抢先切换，则重评目标和累计内容，避免覆盖他人发布。测试机的自动接口只支持 internal 双端前进发布。
5. **验证后交付。** 针对两端各跑以下命令。工具会按真实客户端请求校验首次下载、相同序号免下载和完整 CDN 字节。从实际包启动，尽可能验证安装补丁、再次启动和本轮问题。另抽查仍支持的旧包及升级入口。区分本地导出、草稿上传、已激活、公网可下载、实包功能验证。记录未能在设备上确认的部分。

```sh
python3 ./tools/glory_verify_published_patch.py --environment "$env_name" \
  --platform "$platform" --patch "$run/$platform/export/$platform.zip" --seq "$seq"
```

6. **异常恢复。** 公网或功能回归时先确认 active 仍是本次 ID。若此前已发布版本对当前人群和现用服务仍兼容，可用同一环境 MFA 运营接口按当前 revision 重新激活那个已发布 ID，并从已装新版序号与旧序号分别回读确认回退。回退到旧 release 不会自动恢复已失效的 Hotfix。没有可兼容的历史发布时，采用已验证的向前修复或该环境已有的恢复方案。记录实际局限，不以草稿、关闭版本门禁或手改数据库代替恢复。
