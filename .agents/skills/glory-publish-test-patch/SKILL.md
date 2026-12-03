---
name: glory-publish-test-patch
description: 更新glory测试patch。用户说「更新glory测试patch」「打测试patch并发布」「更新客户端资源和github然后打测试patch」「提交到主干和Drive并发布测试patch」时使用。一次调用完成 GLory 测试客户端资源同步、必要的测试账号及战斗服部署、双端累计 patch 构建、Firebase 上传、internal 激活、端到端核验与发布证据；不触碰正式服。
---

# 更新glory测试patch

这是测试补丁的单一入口。保留原调用名 `$glory-publish-test-patch`，显示名「更新glory测试patch」。除非用户明确要求只检查、只构建或只发布某项，按下列顺序执行完整流程；已完成且证据仍有效的阶段直接续用。只发生服务器变化则只部署服务器；客户端无变化不重复发补丁。原生不兼容才改走新整包。不要将测试 patch 发到正式渠道。

## 强制环境隔离门禁（2026-12-03 Seq 7 事故）

Seq 7 虽发布到 internal，但自定义导出漏掉 configure_server_environment，实际 AccountConfig/NetworkConfig/NetTLSCert 指向正式服，导致测试账号不可见。测试库仍在；Seq 8 修复。**internal、boot.json、测试域名发布 API 均不能证明游戏运行时是测试环境。**

每次在隔离 stage 应用主干和资源后，导入前调用 tools/workspace/patch_environment.py 的 configure_stage（export_patch.py 已自动调用），依据不可变基包 boot 和 channel 核对测试环境，恢复经校验的同基线测试 DTLS 证书，不修改仓库默认配置。自定义导出或缓存续跑同样不得跳过。每个平台用匹配 Godot 加载真实 base.zip + 最终累计 patch ZIP，执行实际编译的 AccountConfig.backend_url()、NetworkConfig.server_host()、NetTLSCert.PEM 哈希、端口及协议。要求 https://test-api.gogoglory.com、test-battle.gogoglory.com:8080、测试证书固定 pin（代码与测试服务器实时核对）。协议须与实际测试战斗服一致。探针为无 autoload、无账号请求的独立工程，严禁访问正式账号或自动注册。证据绑定 base/patch SHA256，publish_test_patch.py 每次重新运行此探针，任一失败不得上传、激活、回滚至 Seq 7 或绕过门禁。旧 nightly 不得发布；仅走本 Skill 动态基线和守卫。正式渠道仅只读检查。发布后核对测试数据库项目、真实更新接口、CDN 字节及实际真机登录；不能把账号丢失误判为数据库删除。

## 0. 本机、权限与硬边界

- Mac 本机工作区 `/Volumes/repository/github/GLory`，Git 根 `GLory-v1.0`；先读两层 AGENTS.md。优先本地 Codex 的「在此电脑上」或已授权 DeskLink Mac。脚本、缓存、签名包和凭据在该 Mac，不在云容器。
- 测试 GCP 项目 `project-60c72d94-b558-4e4f-992`，测试 VM `glory-server-3`，IP `34.124.141.90`，SSH `nins17121@34.124.141.90`。每次核对 VM 元数据项目 ID、服务域名、数据库项目；正式服务器 IP 35.247.132.13 严禁写入。测试 API `https://test-api.gogoglory.com`、战斗 `test-battle.gogoglory.com:8080`、语音 `wss://test-voice.gogoglory.com`，Supabase `glory-dev` / `tzkysvnpjmgzfbvazugi`。测试 API health 的 environment 可能显示 prod，不能单凭这个字段判断归属。
- 优先使用已有 SSH、Mac Keychain 的 `com.glory.patch-uploader` / `automated-upload`、测试 VM 的 Firebase Hosting 服务账号（后端 `app.patch_service.metadata_token()`），无需反复用 Chrome 登录。Keychain 只交给固定测试 API，VM 服务账号只通过现有 Hosting API 使用；不打印、不复制到 Git、不保留长期 token。
- 必须用 GUI 时，打开 Chrome 现有 Google 会话，点击 Google/Firebase/GCP 网页右上角头像，切到「日东」测试账号。以 [access.md](references/access.md) 所记 `bytegamesg2025@gmail.com`、本机 `auth.md` 对应条目和页面实际邮箱三方核对；不要误选正式账号或反复新增账号。若邮箱显示不同，以本机实际测试项目成员权限和 auth.md 为准，不能凭旧会话拼写猜测。GCP 实例列表明确带测试 project；Firebase 进入 `https://console.firebase.google.com/project/glory-patches/hosting/sites`，站点为 `glory-patches.web.app`，不是测试 VM 的 GCP 项目 ID。只在确有需要时走 GUI；密码、MFA、通行密钥等按系统要求，只有本人验证无法自动完成时才请用户接管。详见 [环境与鉴权](references/access.md)。
- 测试补丁用 `internal`，正式为 `production`。Firebase Hosting 共享站点，绝不覆盖未知路径、删历史文件、换主机名、改账单计划或停用版本门禁。通过既有受限测试 API 发布，禁止直接改 SQLite 代替发布。
- 创建/续接 `build/release-test-patch-<日期时间>-<commit>`，每一步写入非敏感 JSON / 日志、目标 commit、资源摘要、两端 base_id、部署指纹、release_id、状态、验证结果。以相同 run 目录续跑。并发发布先检查锁、现网 active 和草稿，禁止重复上传或覆盖别人刚发布的版本。

## 1. 同步 GitHub 与 Drive，冻结发布输入

1. 检查 Git 状态、未提交修改、上游及并发任务；fetch origin main，能安全快进才 merge --ff-only；有其他任务改动用 detached worktree 固定经过核验的目标提交。用户明确要求提交时，只提交本轮相关代码/资源，保留其他改动，禁止 reset/force push。核对远端 main 与发布 commit。
2. Drive 正本入口为 [glory/assets](https://drive.google.com/drive/folders/1ksYudI6xNjNemvWaBOw50zKLIWcAYXqu)。先识别本机本轮原创、远端新增、旧缓存和冲突；需要上传的正本按对应子目录逐项更新（包括依赖 .import），使用现有 Drive 权限与项目同步策略，回读云端文件/哈希。不要用本地旧资源覆盖 Drive 或把生成缓存、代码、包体塞进资源目录。现有 `./tools/sync_res.sh` 仅下载，不代表反向提交。无待上传文件时明确记为无需上传。
3. 在外层运行 `./tools/sync_res.sh --workers 12`，保存此次 `.glory-sync/last-run.json`，要求 status=success、errors=[]；如需上传先完成冲突核对和上传，再进行一次同步。固定有效 assets 清单/摘要，两个平台共用同一快照，记录新增、更新、冲突与取舍。同步完核对 LAN Caddy 正本是否与最新资源一致，按现有 `tools/glory_lan.py`/AGENTS 流程刷新清单（不把旧缓存再传回 Drive）。
4. 取目标源码的 NETWORK_PROTOCOL_VERSION 与 data/balance/final_status.json 中 balance_version，以及商城配置及版本计算的相关源文件；对照运行中的服务器和当前已发布补丁，明确客户端、账号后端、战斗服哪项真正变化。不要用“今天没提交”代替比较。

## 2. 测试服务器比较、必要更新与验收（先服务端准备，再发布客户端）

完整命令、备份、迁移、部署、回滚、探针见 [同步、测试服部署与构建](references/build-deploy.md) 的第 1–2 节。所需部署脚本已随本 Skill 保存于 scripts/。取值必须来自本轮固定工作树。

- SSH 优先使用现有 key：`ssh -o BatchMode=yes -o ConnectTimeout=7 -o StrictHostKeyChecking=yes nins17121@34.124.141.90`。用 VM metadata 核对 project-id、hostname、实际运行进程；需要时使用已授权 GCP 网页 SSH。不能因为一次 GUI 登录失败就停止构建。
- 读取 `systemctl show glory-server glory-backend -p MainPID -p ExecStart -p WorkingDirectory -p ActiveState`；战斗服生效路径通常取 `/etc/systemd/system/glory-server.service.d/99-glory-current.conf`，候选 `/home/nins17121/Glory/releases/`；账号服务 `/opt/glory/repo/backend`，源码部署目录 `/opt/glory/src`，venv `/opt/glory/venv`。用 scripts/verify_backend.py 从目标源码生成哈希清单，再在测试 VM `sudo -n /opt/glory/venv/bin/python verify_backend.py --verify ...`。对比战斗实际运行文件、配置、协议、数值、商城版本、账号 schema 和依赖；不能只看目录名或健康。
- 账号服务确有改动：检查 deploy/README.md、deploy/update.sh、database 新迁移及 schema_check.verify()；在正确测试数据库备份并执行必要的迁移。固定候选、核对 rsync 路径及依赖；保留旧代码/配置/单元恢复点。现有 update.sh 支持 `--after-pull`，在核验好的部署源使用，避免拉入后续提交或覆盖用户改动。部署后核验 PID、运行文件、内外网 health、schema、Apple 登录配置、相关业务只读接口及错误日志。
- 战斗服确有改动：用目标源码的 `tools/make_server_bundle.py --source <固定源> --out-dir <本轮目录>/server --godot <匹配引擎>` 生成 ZIP 和 build evidence；本机执行 `python3 scripts/promote_battle.py --check-only --archive <zip> --evidence <build.json> --commit <sha>`；上传候选和脚本到测试 VM 本轮目录后执行 `sudo -n python3 promote_battle.py --archive <zip> --evidence <build.json> --commit <sha> --expected-live-path <核验过的旧路径>`。该脚本检查在线、环境、文件及启动，保存回滚。在线对局不要硬重启；先准备候选、检测空闲再切换，真实阻塞明确记录，不发布与旧服务器不兼容的 patch。
- 部署后检查 glory-server / glory-backend / caddy / livekit，内外网 health、实际 DTLS pin、外网房间列表与稳定心跳，语音配置及服务器日志。必要时运行 live_server_readonly_probe.tscn，按引用文档传入测试域名解析 IP、UDP/DTLS、协议和隔离用户目录。核对商城/数值服务端实际版本等于候选客户端目标。无需更新则记录运行文件匹配证据而非重启。
- 若协议/数值/接口变化使现有客户端不可用，先完成双端候选构建和门禁，准备回滚并协调测试服切换与 patch 激活，尽量缩短不兼容窗口；服务器更新失败不得强推不兼容客户端。记录部署后新的 deployment_id/revision/hotfix_epoch，发布前重新读取，不能沿用部署前 revision。

## 3. 查真实分发基线（每次动态取值）

- 从 `https://test-api.gogoglory.com/beta/config.json` 读取 iOS、Android ready/version/build/link；App Store Connect TestFlight 实际目标群组中正在测试的版本为准，Android APK 公网文件用签名、manifest、SHA-256 核对。现行基线查询绝不能按本地最大文件编号猜测。
- 两端分别执行 `python3 ./tools/glory_patch_release_base.py --environment test --platform <ios|android> --version <版本> --build <构建号>`，保存输出至 run 目录；必要时带 independently verified `--package-sha256` 或 `--base-id`。读 `build/patch-baselines/current-test-review-parity.json`，仅用于定位。确保签名制品、base.zip、base.export.json、base_id、原生清单、engine、export preset、boot.json、源和资源归档匹配。
- 2026-12-03 的历史实测为 iOS 1.0.2(144) / `glory-ios-20261129-test-tf144`，Android 1.0.2(86) / `glory-android-20261129-test-apk86`；不是未来的默认参数。
- 当前 active 的修复均需保留。读真实 catalogue、核对支持的客户端、Windows/Steam 是否共享 internal、已内置的 patch_seq 和有效热修。一个 channel/platform 仅支持一个 base_id。若存在不兼容目标，先安排兼容全量包/分发，不得盲目强更。

## 4. 构建双端累计 patch（杜绝 116MB 冷导入回归）

详见 [仓库共同发布规范](../../../docs/releases/client-patch-publishing.md)（若全局 Skill 路径不同，固定使用 /Volumes/repository/github/GLory/GLory-v1.0/docs/releases/client-patch-publishing.md）与 [构建排障与实例](references/patch-build.md)。

- 必须相对各自原始签名整包的 base.zip 构建累计补丁，不是相对上一个 patch。优先克隆该基线完整 patch-stage 与匹配引擎（APFS cp -cR），保留 .godot 导入缓存与原始 UID，再在隔离副本应用目标源码、资源差异，包括既有补丁。Android 如只有 source-snapshot，先从该次 APK 构建的实际 stage 复核恢复缓存；无法证明一致先做无改动重导出和语义核验。不能把另一个平台或另一个基线的缓存当作已验证。
- 用原始引擎、同平台 preset、debug/release、原生输入和原始 patcher；保留环境替换、build_info、项目设置、原生清单与 launcher。不要修改基线本身。若 launcher font UID 漂移，按原始源 .import 恢复 UID（仅在字体源和导入参数一致时），检查打包的描述符及字体字节与 base 一致；不要把导出 ZIP 中含 NUL 的 remap 直接写成源 .import。全局类缓存只允许项目工具认定的语义等价；其他不可变文件变化、删除、native/SDK/启动器改变必须走新整包。
- 导出命令：`python3 ./tools/export_patch.py --stage <隔离stage> --godot <克隆engine>/Godot.app/Contents/MacOS/Godot --preset <Android|iOS Xcode> --platform <android|ios> --config <base>/patch-config.json --base <base>/base.zip --output <run>/<platform>/export`；输出目录必须不存在。使用项目 .glory-tools/venv/bin/python（若需要）。
- 导入、模型材质/动作、依赖扫描精简、导出诊断、ZIP/manifest、SHA-256、大小、base_id 和原生输入都要通过。检查 diff 的类别和最大文件。Godot 的 .godot/imported、.godot/exported 是运行时资源，不得简单过滤；若大量未改模型/场景重导入、体积显著异常（例如较上次 >2 倍）先检查 UID、原始缓存、资源是否真正变化，再决定是否重建；真实较大的资源改动可在证据支持下发布。不以人为删文件减小包。
- 本地用基包→累计 ZIP 挂载，验证登录/商城数值版本/目标改动及依赖，必要时真机；两端均无变化时检查 active 已含本轮内容，不重复发布。新旧 ZIP 不同不自动代表语义变化。原生不兼容改走 [整包 fallback](references/build-deploy.md) 和 [分发](references/distribution.md)、[二维码](references/qr.md)，完成新基线登记、双端分发后再验证版本。
- 2026-12-03 116.26 MB 冷导入异常，经保留基线缓存重建，Android 12,558,075 B/163 文件，iOS 12,555,247 B/155 文件，两端均通过 88 模型/411 表面/377 纹理检查。将这项作为回归线索，不把历史大小当硬限制。

## 5. 上传前共享 Hosting 与目录安全检查

- 调用 `python3 <skill>/scripts/patch_preflight.py`，从测试 VM 已有后端服务账号读取 Hosting live release + 分页文件清单，按测试 catalogue 逐项对照并检查历史 blob 文件存在。保存结果。必须确保测试上传器的整个 inventory 保留所有 live /patches/ 文件，且无未知自定义路径/配置。Firebase 系统生成的 /__/firebase/init.js 和 init.json 单独记录。否则停止覆盖整站，先建立统一保留清单/协调共享发布器；不要先上传后修复。
- 读取当前正式 API 已分发基线的公开 patch check 作为只读对照；只查不改。记录测试 active、revision、deployment_id、hotfix_epoch、全部有效热修目标及必要兼容修复。发布会使同一部署中所有有效 Hotfix 失效，必须确认其必要行为已并入候选。
- 检查自动上传 token 是否可用；不要把 token 输出到命令、屏幕、记录或 Git。运行脚本内使用 `glory_patch_nightly.token_from_keychain()`，仅请求固定测试 API。当前账户权限足够时直接继续，不要求再次登录。若 VM metadata 权限失效，才按第 0 节切换 Chrome 的测试 Google 账号进行已有权限核验。

## 6. 按测试 API 建草稿、上传、激活（单一 release）

优先执行本 Skill 自带的 `scripts/publish_test_patch.py`（使用外层 .glory-tools/venv/bin/python，Python 3.11+）。先不带 --apply 预检：

~~~bash
skill=/Volumes/repository/github/GLory/GLory-v1.0/.agents/skills/glory-publish-test-patch
/Volumes/repository/github/GLory/.glory-tools/venv/bin/python "$skill/scripts/publish_test_patch.py" --run-dir "$run" --android "$android_zip" --ios "$ios_zip" --commit "$source_sha"
~~~

若显示 already_published，直接完成公网和设备验收；不创建新 release。若 ready_for_review，核对先前步骤、实际 TestFlight 群组、服务器版本和返回的 current_active/revision；用同一命令追加 `--apply --expected-active <current_active> --expected-revision <revision>` 执行双端上传与激活。脚本每次重新解析 beta 版本和签名基线，核对 ZIP、基线 inventory、共享 Hosting、已保存草稿和并发状态。存在有效热修或不确定草稿时，转下面的审计恢复步骤，不强行覆盖。激活后仍必须完成第 7 节。该助手脚本不自行修改源码、部署服务器或判断业务兼容性；那些由本 Skill 前序步骤执行。

遵守 [共同发布规范](../../../docs/releases/client-patch-publishing.md) 的完整接口与恢复要求。先确认公开 beta 与现行基线未变化；上传和发布中保持单写者，保存 release_id 到 run/release-id.txt，重试先 GET 状态。调用项目 `tools/workspace/glory_patch_nightly.py` 中的 `api`、`token_from_keychain` 等函数；不要调用旧 nightly 默认整包基线。

1. POST `/admin/api/patches/automation/drafts` JSON `{"channel":"internal","title":"GLory 测试资源补丁 <日期> · <commit>","platforms":["android","ios"]}`。
2. PUT `/admin/api/patches/automation/<release_id>/artifacts/android?base_id=<android实际ID>`，Content-Type application/zip，原始 ZIP；确认 complete、Firebase 回读、size/SHA 与本地一致，再上传 iOS 同一路径对应平台及实际 base_id。服务端负责 Firebase 上传完整保留清单及公网字节校验，每次会回读历史文件，不能把耗时当失败重复上传。实际上传站 `https://glory-patches.web.app/patches/<sha256>/<platform>.zip`。
3. GET `/admin/api/patches/automation/<release_id>`：核对 draft、两端 artifact、base_id、size、sha、URL。刷新 preflight 与 active、部署身份、热修、分发记录；确认没有并发或基线变化，使用此刻 revision。
4. POST `/admin/api/patches/automation/<release_id>/publish` JSON `{"expected_revision":<当前值>}`。再 GET 同一草稿，要求 status=published、active=true、internal、目标 seq。出现 409/超时先重读状态，不重建草稿，不强制写数据库。只要已激活就转验收。
5. 只有用户要求全量包或 patch 不兼容时才发 APK 到测试包 Drive/官网，TestFlight IPA 到实际目标组；普通 patch 不需要重新上传整包、不修改 beta 二维码。

## 7. 公网、服务端、客户端与发布证据

- 每端执行 `python3 ./tools/glory_verify_published_patch.py --environment test --platform <platform> --patch <实际zip> --seq <实际seq>`：初次 action=download、精确 base_id/sha/size/URL、公网下载完整 SHA-256，已安装同 seq 时 action=none/无 artifact；保留两份输出。如果 Mac 到 Firebase 直连缓慢，用测试 VM 通过 HTTPS 完整回读并同样核验两个 installed_seq，明确记录验证位置，不把服务器回读当真机。
- 再次执行共享清单预检，核对旧文件均在、新文件新增、测试 active 和发布前后正式 API 对照不变。检查账号/战斗/语音 health、进程、协议/数值和商城版本一致。实际 Android、iOS 启动下载→挂载→重启免重复下载→进入商城/测试目标；能连真机就验，不能就明确未验证。不要声称 API 验证等于真机。
- 若回归，先核对 active 仍为本次 ID、前一个版本对当前服务器兼容，再按已有 MFA 管理接口及当前 revision 回滚；不兼容则以验证过的向前修复或服务器恢复点处理。旧热修不会自动恢复。严禁通过关闭门禁绕过。
- 输出：目标 Git commit、Drive 下载/上传/冲突、测试账号/战斗服是否更新及版本、两端基线与大小、release_id、seq、上传/回读/激活/免重复下载、历史路径保留、正式服隔离、真机验证范围、未完成项和恢复点。证据放 run 目录。完成后用户只需重启测试客户端；若已是最新明确说无需更新。
- 此次 Skill 只做 GLory。禁止使用 DR2mobile 的 R2/Firebase/Drive 三源流程或正式服务器配置替代。
